import Foundation

/// Where a device was last found on the home network.
struct TuyaAddress: Codable, Equatable, Sendable {
    var ip: String
    var version: String
}

/// Runs one device's blocking socket work, one request at a time, over a connection that stays open.
private final class DeviceChannel: @unchecked Sendable {
    private let queue: DispatchQueue
    private var link: TuyaLocalLink?  // only touched on `queue`

    init(_ id: String) { queue = DispatchQueue(label: "tuya.\(id)", qos: .userInitiated) }

    func run<T: Sendable>(_ target: TuyaLocalTarget, _ work: @escaping @Sendable (TuyaLocalLink) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            queue.async {
                if self.link?.target != target {
                    self.link?.close()
                    self.link = TuyaLocalLink(target)
                }
                do { cont.resume(returning: try work(self.link!)) } catch { cont.resume(throwing: error) }
            }
        }
    }

    func close() {
        queue.async { self.link?.close(); self.link = nil }
    }
}

/// Controls Tuya / Smart Life devices directly over the home network (no cloud quota, faster).
/// The cloud is only needed to learn each device's local key and data point numbers.
actor TuyaLocalHub {
    private struct Entry {
        var key: [UInt8]
        var dps: [String: Int]            // data point code -> number
        var address: TuyaAddress?
    }

    private var entries: [String: Entry] = [:]
    private var channels: [String: DeviceChannel] = [:]
    private var broken: [String: Date] = [:]
    private let port: UInt16
    private let hosts: @Sendable () -> [String]

    init(port: UInt16 = 6668, hosts: @escaping @Sendable () -> [String] = { TuyaScanner.subnetHosts() }) {
        self.port = port
        self.hosts = hosts
    }

    /// Standard data point numbers of ordinary Tuya light bulbs, used if the cloud can't tell us.
    static let bulbDefaults: [String: Int] = [
        "switch_led": 20, "work_mode": 21, "bright_value_v2": 22, "temp_value_v2": 23, "colour_data_v2": 24,
        "bright_value": 22, "temp_value": 23,
    ]

    /// Learns about the devices. `dpMaps` are the cached code -> number maps, `addresses` where
    /// they were last found.
    func register(_ devices: [TuyaDevice], dpMaps: [String: [String: Int]], addresses: [String: TuyaAddress] = [:]) {
        for d in devices {
            guard let key = d.local_key, key.utf8.count == 16 else { continue }
            var map = dpMaps[d.id] ?? [:]
            if map.isEmpty, ["dj", "dd", "xdd", "fwd"].contains(d.category ?? "") {
                // Old and new names share a number, so keep the ones this device really uses.
                let used = Set((d.status ?? []).map(\.code))
                map = Self.bulbDefaults.filter { used.isEmpty ? !["bright_value", "temp_value"].contains($0.key) : used.contains($0.key) }
            }
            var e = entries[d.id] ?? Entry(key: Array(key.utf8), dps: map, address: addresses[d.id])
            e.key = Array(key.utf8)
            if !map.isEmpty { e.dps = map }
            entries[d.id] = e
        }
    }

    func setAddress(_ id: String, ip: String, version: TuyaLocalProtocol.Version) {
        entries[id]?.address = TuyaAddress(ip: ip, version: version.rawValue)
    }

    func addresses() -> [String: TuyaAddress] { entries.compactMapValues(\.address) }

    /// Number of devices that can currently be reached locally.
    var localCount: Int { entries.keys.filter { target($0) != nil }.count }

    private func target(_ id: String, evenIfBroken: Bool = false) -> TuyaLocalTarget? {
        guard let e = entries[id], let a = e.address, let v = TuyaLocalProtocol.Version(rawValue: a.version),
              !e.dps.isEmpty else { return nil }
        if !evenIfBroken, let until = broken[id], until > Date() { return nil }
        return TuyaLocalTarget(id: id, ip: a.ip, key: e.key, version: v, port: port, dpIDs: e.dps.values.sorted())
    }

    private func channel(_ id: String) -> DeviceChannel {
        if let c = channels[id] { return c }
        let c = DeviceChannel(id)
        channels[id] = c
        return c
    }

    /// Drops every open connection (used when the app goes to the background).
    func closeAll() { channels.values.forEach { $0.close() } }

    /// After a failure the device is skipped for a while so the cloud takes over.
    private func markBroken(_ id: String) { broken[id] = Date().addingTimeInterval(30) }

    /// Searches the subnet for devices that have no working address. A device is recognised because
    /// only its own local key can read its replies.
    func discover() async {
        let missing: [TuyaLocalTarget] = entries.compactMap { id, e in
            guard !e.dps.isEmpty, e.address == nil || broken[id] != nil else { return nil }
            return TuyaLocalTarget(id: id, ip: "", key: e.key, version: .v33, port: port, dpIDs: e.dps.values.sorted())
        }
        guard !missing.isEmpty else { return }
        let inUse = Set(entries.compactMap { id, e in broken[id] == nil ? e.address?.ip : nil })
        let search = self.hosts, searchPort = self.port
        let candidates = await Task.detached { TuyaScanner.openHosts(search(), port: searchPort) }.value.filter { !inUse.contains($0) }

        let results = await withTaskGroup(of: (String, TuyaAddress)?.self, returning: [(String, TuyaAddress)].self) { group in
            for ip in candidates {
                group.addTask {
                    await withCheckedContinuation { cont in
                        DispatchQueue.global(qos: .utility).async { cont.resume(returning: Self.identify(ip, among: missing)) }
                    }
                }
            }
            var found: [(String, TuyaAddress)] = []
            for await result in group { if let result { found.append(result) } }
            return found
        }
        for (id, address) in results {
            entries[id]?.address = address
            broken[id] = nil
        }
    }

    /// Tries each key and protocol version against one address (blocking).
    private static func identify(_ ip: String, among devices: [TuyaLocalTarget]) -> (String, TuyaAddress)? {
        for d in devices {
            for version in [TuyaLocalProtocol.Version.v33, .v34] {
                let t = TuyaLocalTarget(id: d.id, ip: ip, key: d.key, version: version, port: d.port, dpIDs: d.dpIDs)
                let link = TuyaLocalLink(t, replyTimeout: 2)
                defer { link.close() }
                if (try? link.query()) != nil { return (d.id, TuyaAddress(ip: ip, version: version.rawValue)) }
            }
        }
        return nil
    }

    struct Reading: Sendable { let code: String; let value: JSONValue }

    /// Reads the current state of every reachable device.
    func poll() async -> [String: [Reading]] {
        var result: [String: [Reading]] = [:]
        var jobs: [(TuyaLocalTarget, DeviceChannel, [String: Int])] = []
        for id in entries.keys {
            if let t = target(id), let map = entries[id]?.dps { jobs.append((t, channel(id), map)) }
        }
        var failed: [String] = []
        await withTaskGroup(of: (String, [Reading]?).self) { group in
            for (t, channel, map) in jobs {
                group.addTask {
                    do {
                        let dps = try await channel.run(t) { try $0.query() }
                        let byNumber = Dictionary(map.map { (String($0.value), $0.key) }, uniquingKeysWith: { a, _ in a })
                        return (t.id, dps.compactMap { n, v in byNumber[n].map { Reading(code: $0, value: v) } })
                    } catch {
                        return (t.id, nil)
                    }
                }
            }
            for await (id, readings) in group {
                if let readings { result[id] = readings } else { failed.append(id) }
            }
        }
        for id in result.keys { broken[id] = nil }
        failed.forEach(markBroken)
        return result
    }

    private struct SendBox: @unchecked Sendable { let dps: [String: Any] }

    /// Sends commands locally. Returns false (and sends nothing) if the device can't be reached
    /// locally or a command has no known data point, so the caller can fall back to the cloud.
    /// `evenIfBroken` also tries a device that failed moments ago, for when the cloud is no help either.
    func send(_ id: String, _ commands: [TuyaCommand], evenIfBroken: Bool = false) async -> Bool {
        guard let t = target(id, evenIfBroken: evenIfBroken), let map = entries[id]?.dps else { return false }
        var dps: [String: Any] = [:]
        for c in commands {
            guard let n = map[c.code] else { return false }
            switch c.value {
            case .bool(let b): dps[String(n)] = b
            case .int(let i): dps[String(n)] = i
            case .string(let s): dps[String(n)] = s
            case .hsv(let h, let s, let v):
                dps[String(n)] = String(format: "%04x%04x%04x", h, s, v)  // hex over the LAN, not JSON
            }
        }
        let box = SendBox(dps: dps)
        do {
            try await channel(id).run(t) { try $0.control(box.dps) }
            broken[id] = nil
            return true
        } catch {
            markBroken(id)
            return false
        }
    }
}
