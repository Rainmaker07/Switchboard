import Foundation

/// Controls Tuya / Smart Life devices directly over the home network (no cloud quota, faster).
/// The cloud is only used once to learn each device's local key and data point numbers.
actor TuyaLocalHub {
    private struct Entry {
        var id: String
        var key: [UInt8]
        var dps: [String: Int]            // data point code -> number
        var ip: String?
        var version: TuyaLocalProtocol.Version?
    }

    private var entries: [String: Entry] = [:]
    private var gates: [String: DispatchSemaphore] = [:]
    private var broken: [String: Date] = [:]
    private let port: UInt16

    init(port: UInt16 = 6668) { self.port = port }

    /// Standard data point numbers of ordinary Tuya light bulbs, used if the cloud can't tell us.
    static let bulbDefaults: [String: Int] = [
        "switch_led": 20, "work_mode": 21, "bright_value_v2": 22, "temp_value_v2": 23, "colour_data_v2": 24,
        "bright_value": 22, "temp_value": 23,
    ]

    /// Learns about the devices from the cloud list. `dpMaps` are the cached code -> number maps.
    func register(_ devices: [TuyaDevice], dpMaps: [String: [String: Int]]) {
        for d in devices {
            guard let key = d.local_key, key.utf8.count == 16 else { continue }
            var map = dpMaps[d.id] ?? [:]
            if map.isEmpty, ["dj", "dd", "xdd", "fwd"].contains(d.category ?? "") { map = Self.bulbDefaults }
            var e = entries[d.id] ?? Entry(id: d.id, key: Array(key.utf8), dps: map, ip: nil, version: nil)
            e.key = Array(key.utf8)
            if !map.isEmpty { e.dps = map }
            entries[d.id] = e
        }
    }

    /// Test hook / manual override of where a device lives.
    func setAddress(_ id: String, ip: String, version: TuyaLocalProtocol.Version) {
        entries[id]?.ip = ip
        entries[id]?.version = version
    }

    func updateMap(_ id: String, _ map: [String: Int]) { entries[id]?.dps = map }

    func hasMap(_ id: String) -> Bool { !(entries[id]?.dps.isEmpty ?? true) }

    /// Listens for the devices' UDP broadcasts to learn their IP address and protocol version.
    func discover(seconds: TimeInterval = 6) async {
        let found = await Task.detached { TuyaDiscovery.listen(duration: seconds) }.value
        for (id, a) in found {
            guard entries[id] != nil, let v = TuyaLocalProtocol.Version(rawValue: a.version) else { continue }
            entries[id]?.ip = a.ip
            entries[id]?.version = v
        }
    }

    /// Number of devices that can currently be reached locally.
    var localCount: Int { entries.keys.filter { target($0) != nil }.count }

    private func target(_ id: String) -> TuyaLocalTarget? {
        guard let e = entries[id], let ip = e.ip, let v = e.version, !e.dps.isEmpty else { return nil }
        if let until = broken[id], until > Date() { return nil }
        return TuyaLocalTarget(id: id, ip: ip, key: e.key, version: v, port: port)
    }

    private func gate(_ id: String) -> DispatchSemaphore {
        if let g = gates[id] { return g }
        let g = DispatchSemaphore(value: 1)
        gates[id] = g
        return g
    }

    /// Runs blocking socket work off the cooperative pool, one conversation per device at a time.
    private func run<T: Sendable>(_ id: String, _ work: @escaping @Sendable () throws -> T) async throws -> T {
        let g = gate(id)
        return try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                g.wait()
                defer { g.signal() }
                do { cont.resume(returning: try work()) } catch { cont.resume(throwing: error) }
            }
        }
    }

    /// After a failure the device is skipped for a while so the cloud takes over.
    private func markBroken(_ id: String) { broken[id] = Date().addingTimeInterval(30) }

    struct Reading: Sendable { let code: String; let value: JSONValue }

    /// Reads the current state of every reachable device.
    func poll() async -> [String: [Reading]] {
        var result: [String: [Reading]] = [:]
        var jobs: [(String, TuyaLocalTarget, [String: Int])] = []
        for id in entries.keys {
            if let t = target(id), let map = entries[id]?.dps { jobs.append((id, t, map)) }
        }
        var failed: [String] = []
        await withTaskGroup(of: (String, [Reading]?).self) { group in
            for (id, t, map) in jobs {
                group.addTask { [self] in
                    do {
                        let dps = try await run(id) { try TuyaLocalSession.query(t) }
                        let byNumber = Dictionary(map.map { (String($0.value), $0.key) }, uniquingKeysWith: { a, _ in a })
                        return (id, dps.compactMap { n, v in byNumber[n].map { Reading(code: $0, value: v) } })
                    } catch {
                        return (id, nil)
                    }
                }
            }
            for await (id, readings) in group {
                if let readings { result[id] = readings } else { failed.append(id) }
            }
        }
        failed.forEach(markBroken)
        return result
    }

    private struct SendBox: @unchecked Sendable { let dps: [String: Any] }

    /// Sends commands locally. Returns false (and sends nothing) if the device can't be reached
    /// locally or a command has no known data point, so the caller can fall back to the cloud.
    func send(_ id: String, _ commands: [TuyaCommand]) async -> Bool {
        guard let t = target(id), let map = entries[id]?.dps else { return false }
        var dps: [String: Any] = [:]
        for c in commands {
            guard let n = map[c.code] else { return false }
            switch c.value {
            case .bool(let b): dps[String(n)] = b
            case .int(let i): dps[String(n)] = i
            case .string(let s): dps[String(n)] = s
            case .hsv(let h, let s, let v):
                let obj: [String: Int] = ["h": h, "s": s, "v": v]
                guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else { return false }
                dps[String(n)] = String(decoding: d, as: UTF8.self)  // colour_data_v2 is a JSON string locally
            }
        }
        let box = SendBox(dps: dps)
        do {
            try await run(id) { try TuyaLocalSession.control(t, dps: box.dps) }
            return true
        } catch {
            markBroken(id)
            return false
        }
    }
}
