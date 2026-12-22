import SwiftUI
import Observation

/// SwitchBot thermometers: current values from the cloud, history from Bluetooth, CSV files and
/// the values seen while the app is open. History is kept on the phone.
@Observable
@MainActor
final class SensorStore {
    struct Download: Equatable {
        var deviceID: String
        var done = 0
        var total = 0
        var fraction: Double { total > 0 ? Double(done) / Double(total) : 0 }
    }

    private(set) var thermometers: [Thermometer] = []
    private(set) var statuses: [String: SensorStatus] = [:]
    private(set) var histories: [String: History] = [:]
    private(set) var connected = false
    private(set) var isDemo = false
    var error: String?
    private(set) var download: Download?
    private(set) var downloadMessage: String?
    private(set) var nearby: [NearbyMeter] = []

    private var client: SwitchBotClient?
    @ObservationIgnored private var bluetooth: MeterBluetooth?
    @ObservationIgnored private var downloadTask: Task<Void, Never>?
    @ObservationIgnored private var lastRefresh = Date.distantPast
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private let folder: URL

    private static let tokenAccount = "switchBotToken"
    private static let secretAccount = "switchBotSecret"
    private static let listKey = "switchBotThermometers"
    private static let syncedKey = "switchBotSynced"
    private static let peripheralKey = "switchBotPeripherals"
    /// The cloud allows 10,000 requests a day; every 5 minutes is far below that.
    private static let interval: TimeInterval = 300

    init(demo: Bool = false, folder: URL? = nil) {
        self.folder = folder ?? URL.applicationSupportDirectory.appending(path: "thermometers")
        if demo { useDemo() }
    }

    static func make() -> SensorStore {
        if CommandLine.arguments.contains("-demo") { return SensorStore(demo: true) }
        let store = SensorStore()
        store.restore()
        return store
    }

    private func restore() {
        guard let token = Keychain.get(Self.tokenAccount), let secret = Keychain.get(Self.secretAccount) else { return }
        client = SwitchBotClient(token: token, secret: secret)
        connected = true
        if let data = UserDefaults.standard.data(forKey: Self.listKey),
           let list = try? JSONDecoder().decode([Thermometer].self, from: data) {
            thermometers = list
        }
        loadHistories()
    }

    func useDemo() {
        guard !isDemo, !connected else { return }
        isDemo = true
        thermometers = DemoData.thermometers
        statuses = DemoData.statuses
        histories = DemoData.histories(now: Date())
    }

    func leaveDemo() {
        guard isDemo else { return }
        isDemo = false
        thermometers = []
        statuses = [:]
        histories = [:]
    }

    func connect(token: String, secret: String) async throws {
        let client = SwitchBotClient(token: token, secret: secret)
        let list = try await client.thermometers()
        leaveDemo()
        self.client = client
        Keychain.set(token, for: Self.tokenAccount)
        Keychain.set(secret, for: Self.secretAccount)
        connected = true
        error = nil
        setList(list)
        loadHistories()
        lastRefresh = .distantPast
        await refresh()
        start()
    }

    /// Forgets the account. The downloaded history stays on the phone.
    func disconnect() {
        cancelDownload()
        stop()
        client = nil
        connected = false
        thermometers = []
        statuses = [:]
        histories = [:]
        error = nil
        Keychain.delete(Self.tokenAccount)
        Keychain.delete(Self.secretAccount)
        UserDefaults.standard.removeObject(forKey: Self.listKey)
    }

    private func setList(_ list: [Thermometer]) {
        thermometers = list
        UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: Self.listKey)
    }

    // MARK: Current values

    func start() {
        guard connected, pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshIfDue()
                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    private func refreshIfDue() async {
        if Date().timeIntervalSince(lastRefresh) >= Self.interval { await refresh() }
    }

    func refresh() async {
        guard let client else { return }
        lastRefresh = Date()
        do {
            let list = try await client.thermometers()
            guard connected else { return }
            if list != thermometers {
                setList(list)
                loadHistories()
            }
            var failure: Error?
            for meter in list {
                do {
                    let status = try await client.status(meter.id)
                    guard connected else { return }
                    statuses[meter.id] = status
                    // Zero for everything means the cloud has nothing yet (no hub in range).
                    if let t = status.temperature, t != 0 || (status.humidity ?? 0) != 0 {
                        add([Sample(time: Int(status.date.timeIntervalSince1970), temperature: t,
                                    humidity: status.humidity, co2: status.co2)], to: meter.id)
                    }
                } catch { failure = error }
            }
            self.error = failure?.localizedDescription
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: History

    private func file(_ id: String) -> URL {
        folder.appending(path: id.filter { $0.isLetter || $0.isNumber } + ".history")
    }

    private func loadHistories() {
        for meter in thermometers where histories[meter.id] == nil {
            if let data = try? Data(contentsOf: file(meter.id)) { histories[meter.id] = History(data: data) }
        }
    }

    func add(_ samples: [Sample], to id: String) {
        guard !samples.isEmpty else { return }
        var history = histories[id] ?? History()
        history.merge(samples)
        histories[id] = history
        guard !isDemo else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? history.encoded().write(to: file(id), options: .atomic)
    }

    /// Adds the readings from a CSV file exported by the SwitchBot app.
    func importCSV(_ url: URL, into id: String) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let samples = try HistoryCSV.parse(String(contentsOf: url, encoding: .utf8))
            add(samples, to: id)
            downloadMessage = "Imported \(samples.count) readings."
        } catch {
            downloadMessage = error.localizedDescription
        }
    }

    // MARK: Bluetooth

    private func saved(_ key: String, _ id: String) -> String? {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: String])?[id]
    }

    private func save(_ value: String, _ key: String, _ id: String) {
        var all = (UserDefaults.standard.dictionary(forKey: key) as? [String: String]) ?? [:]
        all[id] = value
        UserDefaults.standard.set(all, forKey: key)
    }

    func clearDownloadMessage() {
        downloadMessage = nil
        nearby = []
    }

    func cancelDownload() {
        downloadTask?.cancel()
    }

    func downloadHistory(_ meter: Thermometer, picked: UUID? = nil) {
        guard download == nil, !isDemo else { return }
        download = Download(deviceID: meter.id)
        downloadMessage = nil
        nearby = []
        let bluetooth = self.bluetooth ?? MeterBluetooth()
        self.bluetooth = bluetooth
        let known = picked ?? saved(Self.peripheralKey, meter.id).flatMap(UUID.init(uuidString:))
        let synced = saved(Self.syncedKey, meter.id).flatMap { Int($0) }
        downloadTask = Task {
            var count = 0
            var newest = synced ?? 0
            do {
                let peripheral = try await bluetooth.download(
                    deviceID: meter.id, dialect: meter.measuresCO2 ? .co2 : .standard, picked: known, after: synced
                ) { samples, done, total in
                    count += samples.count
                    newest = max(newest, samples.last?.time ?? 0)
                    self.add(samples, to: meter.id)
                    // Saved as we go, so that an interrupted download carries on where it stopped.
                    if !samples.isEmpty { self.save(String(newest), Self.syncedKey, meter.id) }
                    self.download = Download(deviceID: meter.id, done: done, total: total)
                }
                save(peripheral.uuidString, Self.peripheralKey, meter.id)
                downloadMessage = count == 0 ? "Already up to date." : "Downloaded \(count) readings."
            } catch is CancellationError {
                downloadMessage = "Stopped. What arrived is saved."
            } catch {
                // The remembered thermometer may be wrong or gone, so search afresh next time.
                save("", Self.peripheralKey, meter.id)
                downloadMessage = error.localizedDescription
                nearby = bluetooth.nearby
            }
            download = nil
        }
    }
}
