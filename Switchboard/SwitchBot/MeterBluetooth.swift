import Foundation
@preconcurrency import CoreBluetooth

/// A thermometer seen over Bluetooth that could not be matched automatically.
struct NearbyMeter: Identifiable, Equatable {
    let id: UUID
    var name: String
    var signal: Int
}

/// Downloads the history a thermometer keeps, over Bluetooth.
@MainActor
final class MeterBluetooth: NSObject {
    enum Failure: LocalizedError {
        case off, denied, notFound, connection, noReply, noHistory

        var errorDescription: String? {
            switch self {
            case .off: return "Turn Bluetooth on, then try again."
            case .denied: return "Allow Bluetooth for this app in Settings, then try again."
            case .notFound: return "Couldn't find this thermometer nearby. Stand close to it, or pick it from the list below."
            case .connection: return "The Bluetooth connection failed. Close the SwitchBot app and try again."
            case .noReply: return "The thermometer stopped answering."
            case .noHistory: return "The thermometer didn't hand over any history. This model may not be supported yet; use the CSV import instead."
            }
        }
    }

    private static let service = CBUUID(string: "cba20d00-224d-11e6-9fb8-0002a5d5c51b")
    private static let writeID = CBUUID(string: "cba20002-224d-11e6-9fb8-0002a5d5c51b")
    private static let notifyID = CBUUID(string: "cba20003-224d-11e6-9fb8-0002a5d5c51b")

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var writer: CBCharacteristic?
    private var seen: [UUID: (peripheral: CBPeripheral, meter: NearbyMeter)] = [:]
    private var wantedID = ""
    private var match: CBPeripheral?

    private var waiting: CheckedContinuation<[UInt8], Error>?
    private var ticket = 0

    var nearby: [NearbyMeter] { seen.values.map(\.meter).sorted { $0.signal > $1.signal } }

    /// Waits for the delegate to call `finish`, giving up after `seconds`.
    private func wait(_ seconds: Double, _ failure: Failure, _ start: () -> Void) async throws -> [UInt8] {
        ticket += 1
        let mine = ticket
        return try await withCheckedThrowingContinuation { continuation in
            waiting = continuation
            Task {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                if mine == ticket { finish(.failure(failure)) }
            }
            start()
        }
    }

    private func finish(_ result: Result<[UInt8], Error>) {
        let continuation = waiting
        waiting = nil
        continuation?.resume(with: result)
    }

    private func powerOn() async throws {
        if central == nil { central = CBCentralManager(delegate: self, queue: .main) }
        var tries = 0
        while tries < 50 {
            // While iOS is still asking for permission, take all the time the user needs.
            if CBManager.authorization != .notDetermined { tries += 1 }
            switch central?.state {
            case .poweredOn: return
            case .unauthorized: throw Failure.denied
            case .poweredOff, .unsupported: throw Failure.off
            default: try await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        throw Failure.off
    }

    /// Connects to the thermometer the user picked or, failing that, the one used last time or found by scanning.
    private func connect(_ deviceID: String, picked: UUID?, known: UUID?) async throws -> CBPeripheral {
        if let picked, let p = seen[picked]?.peripheral { try await open(p, within: 12); return p }
        if let known, let p = central?.retrievePeripherals(withIdentifiers: [known]).first,
           (try? await open(p, within: 6)) != nil { return p }
        try Task.checkCancellation()
        let p = try await find(deviceID)
        try await open(p, within: 12)
        return p
    }

    private func open(_ p: CBPeripheral, within seconds: Double) async throws {
        peripheral = p
        p.delegate = self
        do {
            _ = try await wait(seconds, .connection) { central?.connect(p) }
            _ = try await wait(8, .connection) { p.discoverServices([Self.service]) }
        } catch {
            close(p)
            throw error
        }
    }

    private func close(_ p: CBPeripheral) {
        peripheral = nil
        writer = nil
        central?.cancelPeripheralConnection(p)
    }

    /// Looks for the MAC address the thermometer advertises.
    private func find(_ deviceID: String) async throws -> CBPeripheral {
        wantedID = deviceID
        match = nil
        seen = [:]
        central?.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        defer { central?.stopScan() }
        for _ in 0..<80 {
            if let match { return match }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw Failure.notFound
    }

    private func command(_ bytes: [UInt8]) async throws -> [UInt8] {
        guard let peripheral, let writer, peripheral.state == .connected else { throw Failure.connection }
        return try await wait(4, .noReply) {
            peripheral.writeValue(Data(bytes), for: writer, type: .withResponse)
        }
    }

    /// Reads everything newer than `synced` and hands it over in batches, oldest first.
    /// Returns the identifier of the thermometer so that it can be found faster next time.
    @discardableResult
    func download(deviceID: String, dialect: MeterProtocol.Dialect, picked: UUID?, known: UUID?, after synced: Int?,
                  batch: ([Sample], _ done: Int, _ total: Int) async -> Void) async throws -> UUID {
        try await powerOn()
        let found = try await connect(deviceID, picked: picked, known: known)
        defer { close(found) }

        var slots: [MeterProtocol.Slot] = []
        for number in MeterProtocol.parseSlotList(dialect, try await command(MeterProtocol.listSlots(dialect))) {
            let reply = try await command(MeterProtocol.slotInfo(dialect, number))
            if let slot = MeterProtocol.parseSlot(number, reply) { slots.append(slot) }
        }
        guard !slots.isEmpty else { throw Failure.noHistory }
        slots.sort { $0.newest < $1.newest }

        let pageSize = dialect == .co2 ? 4 : 6
        let total = slots.reduce(0) { $0 + $1.count - MeterProtocol.firstIndex(of: $1, after: synced) }
        var done = 0, received = 0
        var pending: [Sample] = []
        do {
            for var slot in slots where slot.count >= 2 {
                var index = MeterProtocol.firstIndex(of: slot, after: synced)
                var resyncs = 0
                while index < slot.count {
                    try Task.checkCancellation()
                    // Requests must be for an even number, so the last one may overlap the one before.
                    var count = min(pageSize, slot.count - index)
                    if count % 2 == 1 { count += 1; index = max(slot.count - count, 0) }
                    let reply = try await command(MeterProtocol.readRecords(dialect, slot, index: index, count: count))
                    if reply.first == 2, resyncs < 5 {
                        // A full memory drops its oldest records while we read, which shifts every number down.
                        resyncs += 1
                        let fresh = try await command(MeterProtocol.slotInfo(dialect, slot.number))
                        guard let updated = MeterProtocol.parseSlot(slot.number, fresh) else { throw Failure.noReply }
                        let added = (updated.newest - slot.newest) / slot.interval
                        index = max(index - (slot.count + added - updated.count), 0)
                        index -= index % 2
                        slot = updated
                        continue
                    }
                    let records = MeterProtocol.records(dialect, reply).prefix(count)
                    guard !records.isEmpty else { throw Failure.noReply }
                    for (offset, r) in records.enumerated() {
                        pending.append(Sample(time: slot.time(of: index + offset), temperature: r.temperature,
                                              humidity: r.humidity, co2: r.co2))
                    }
                    index += records.count
                    done = min(done + records.count, total)
                    received += records.count
                    if pending.count >= 1200 {
                        await batch(pending, done, total)
                        pending = []
                    } else if done % 120 < records.count {
                        await batch([], done, total)
                    }
                }
            }
        } catch {
            await batch(pending, done, total)  // keep what arrived before the interruption
            throw error
        }
        await batch(pending, done, total)
        if received == 0 && total > 0 { throw Failure.noHistory }
        return found.identifier
    }
}

// The central manager is created with the main queue, so these all arrive on the main actor.
extension MeterBluetooth: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {}

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let manufacturer = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        let serviceData = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data]
        let isSwitchBot = serviceData?[CBUUID(string: "FD3D")] != nil
            || manufacturer.map { $0.starts(with: [0x69, 0x09]) } == true
        let signal = RSSI.intValue
        MainActor.assumeIsolated {
            guard isSwitchBot else { return }
            if let manufacturer, MeterProtocol.matches(manufacturerData: manufacturer, deviceID: wantedID) {
                match = peripheral
            }
            let tail = manufacturer.flatMap { $0.count >= 8 ? $0[$0.startIndex + 6..<$0.startIndex + 8] : nil }
                .map { $0.map { String(format: "%02X", $0) }.joined(separator: ":") }
            seen[peripheral.identifier] = (peripheral, NearbyMeter(
                id: peripheral.identifier, name: "SwitchBot" + (tail.map { " …\($0)" } ?? ""), signal: signal))
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated { if peripheral === self.peripheral { finish(.success([])) } }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { if peripheral === self.peripheral { finish(.failure(Failure.connection)) } }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            if peripheral === self.peripheral { finish(.failure(Failure.connection)) }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard let service = peripheral.services?.first(where: { $0.uuid == Self.service }) else {
                return finish(.failure(Failure.connection))
            }
            peripheral.discoverCharacteristics([Self.writeID, Self.notifyID], for: service)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            writer = service.characteristics?.first { $0.uuid == Self.writeID }
            guard writer != nil, let notify = service.characteristics?.first(where: { $0.uuid == Self.notifyID }) else {
                return finish(.failure(Failure.connection))
            }
            peripheral.setNotifyValue(true, for: notify)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated { finish(error == nil ? .success([]) : .failure(Failure.connection)) }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let value = [UInt8](characteristic.value ?? Data())
        MainActor.assumeIsolated { finish(error == nil ? .success(value) : .failure(Failure.noReply)) }
    }
}
