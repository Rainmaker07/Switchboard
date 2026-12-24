import XCTest
import Darwin
@testable import Switchboard

private typealias P = TuyaLocalProtocol

final class TuyaLocalProtocolTests: XCTestCase {
    private let key = Array("0123456789abcdef".utf8)

    func testCRC32CheckValue() {
        XCTAssertEqual(P.crc32(Array("123456789".utf8)), 0xCBF43926)
    }

    func testAESKnownAnswer() throws {
        // NIST SP 800-38A F.1.1 (ECB-AES128, first block)
        let k: [UInt8] = [0x2b, 0x7e, 0x15, 0x16, 0x28, 0xae, 0xd2, 0xa6, 0xab, 0xf7, 0x15, 0x88, 0x09, 0xcf, 0x4f, 0x3c]
        let plain: [UInt8] = [0x6b, 0xc1, 0xbe, 0xe2, 0x2e, 0x40, 0x9f, 0x96, 0xe9, 0x3d, 0x7e, 0x11, 0x73, 0x93, 0x17, 0x2a]
        let expected: [UInt8] = [0x3a, 0xd7, 0x7b, 0xb4, 0x0d, 0x7a, 0x36, 0x60, 0xa8, 0x9e, 0xca, 0xf3, 0x24, 0x66, 0xef, 0x97]
        XCTAssertEqual(try P.encrypt(plain, key: k, pad: false), expected)
        XCTAssertEqual(try P.decrypt(expected, key: k, pad: false), plain)
    }

    func testPaddedRoundTrip() throws {
        let data = Array("hello tuya".utf8)
        let enc = try P.encrypt(data, key: key)
        XCTAssertEqual(enc.count, 16)
        XCTAssertEqual(try P.decrypt(enc, key: key), data)
    }

    func testFrameRoundTripV33() throws {
        let payload = try P.encrypt(Array("{}".utf8), key: key)
        let frame = P.encode(.v33, seq: 7, cmd: P.Cmd.dpQuery, payload: payload, hmacKey: key)
        XCTAssertEqual(Array(frame.prefix(4)), [0, 0, 0x55, 0xAA])
        XCTAssertEqual(Array(frame.suffix(4)), [0, 0, 0xAA, 0x55])
        let back = try P.decode(.v33, frame, hmacKey: key, expectReturnCode: false)
        XCTAssertEqual(back.seq, 7)
        XCTAssertEqual(back.cmd, P.Cmd.dpQuery)
        XCTAssertEqual(back.payload, payload)
        var bad = frame
        bad[20] ^= 1
        XCTAssertThrowsError(try P.decode(.v33, bad, hmacKey: key, expectReturnCode: false))
    }

    func testFrameRoundTripV34() throws {
        let frame = P.encode(.v34, seq: 1, cmd: P.Cmd.controlNew, payload: [1, 2, 3, 4, 5], hmacKey: key)
        let back = try P.decode(.v34, frame, hmacKey: key, expectReturnCode: false)
        XCTAssertEqual(back.payload, [1, 2, 3, 4, 5])
        XCTAssertThrowsError(try P.decode(.v34, frame, hmacKey: Array("fedcba9876543210".utf8), expectReturnCode: false))
    }

    func testReturnCodeIsSplitOff() throws {
        let frame = P.encode(.v33, seq: 1, cmd: 7, payload: P.be32(0) + [9, 9], hmacKey: key)
        let back = try P.decode(.v33, frame, hmacKey: key)
        XCTAssertEqual(back.retcode, 0)
        XCTAssertEqual(back.payload, [9, 9])
    }

    func testSessionKeyIsXorEncrypted() throws {
        let a = (0..<16).map { UInt8($0) }
        let b = (0..<16).map { UInt8(255 - $0) }
        let k = try P.sessionKey(localKey: key, localNonce: a, remoteNonce: b)
        XCTAssertEqual(k, try P.encrypt(P.xor(a, b), key: key, pad: false))
        XCTAssertEqual(k.count, 16)
    }
}

// MARK: - A pretend Tuya device on the loopback interface

/// Speaks the device side of the 3.3 / 3.4 protocol so the whole local conversation can be tested.
private final class FakeTuyaDevice: @unchecked Sendable {
    let key: [UInt8]
    let version: P.Version
    let port: UInt16
    private let listener: Int32
    private let lock = NSLock()
    private var _dps: [String: Any] = ["20": true, "22": 500, "21": "white"]
    private var _received: [[String: Any]] = []
    private var _connections = 0
    private var running = true
    /// Behaves like a "device22": rejects the normal status query.
    private let alternateOnly: Bool
    var connections: Int { lock.lock(); defer { lock.unlock() }; return _connections }

    var dps: [String: Any] { lock.lock(); defer { lock.unlock() }; return _dps }
    var received: [[String: Any]] { lock.lock(); defer { lock.unlock() }; return _received }

    init(version: P.Version, key: [UInt8], alternateOnly: Bool = false) {
        self.alternateOnly = alternateOnly
        self.version = version
        self.key = key
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        Darwin.listen(fd, 4)
        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        listener = fd
        port = UInt16(bigEndian: bound.sin_port)
        Thread.detachNewThread { [self] in acceptLoop() }
    }

    func stop() {
        running = false
        Darwin.close(listener)
    }

    private func acceptLoop() {
        while running {
            let fd = accept(listener, nil, nil)
            if fd < 0 { return }
            lock.lock(); _connections += 1; lock.unlock()
            Thread.detachNewThread { [self] in
                serve(fd)
                Darwin.close(fd)
            }
        }
    }

    private func readExact(_ fd: Int32, _ n: Int) -> [UInt8]? {
        var out = [UInt8]()
        while out.count < n {
            var buf = [UInt8](repeating: 0, count: n - out.count)
            let size = buf.count
            let r = recv(fd, &buf, size, 0)
            if r <= 0 { return nil }
            out += buf.prefix(r)
        }
        return out
    }

    private func readFrame(_ fd: Int32, _ hmacKey: [UInt8]) -> P.Frame? {
        guard let head = readExact(fd, 16), let total = P.frameLength(header: head),
              let rest = readExact(fd, total - 16) else { return nil }
        return try? P.decode(version, head + rest, hmacKey: hmacKey, expectReturnCode: false)
    }

    private func write(_ fd: Int32, _ bytes: [UInt8]) { _ = send(fd, bytes, bytes.count, 0) }

    private func serve(_ fd: Int32) {
        var sessionKey = key
        if version == .v34 {
            guard let start = readFrame(fd, key), start.cmd == P.Cmd.sessKeyStart,
                  let localNonce = try? P.decrypt(start.payload, key: key) else { return }
            let remoteNonce = (0..<16).map { UInt8($0 &* 7 &+ 1) }
            let body = P.be32(0) + ((try? P.encrypt(remoteNonce + P.hmac(key: key, localNonce), key: key)) ?? [])
            write(fd, P.encode(.v34, seq: 1, cmd: P.Cmd.sessKeyResp, payload: body, hmacKey: key))
            guard let fin = readFrame(fd, key), fin.cmd == P.Cmd.sessKeyFinish,
                  (try? P.decrypt(fin.payload, key: key)) == P.hmac(key: key, remoteNonce),
                  let sk = try? P.sessionKey(localKey: key, localNonce: localNonce, remoteNonce: remoteNonce) else { return }
            sessionKey = sk
        }
        while let req = readFrame(fd, sessionKey) {
            switch req.cmd {
            case P.Cmd.dpQuery where alternateOnly:
                write(fd, P.encode(version, seq: req.seq, cmd: req.cmd, payload: P.be32(1) + Array("json obj data unvalid".utf8), hmacKey: sessionKey))
            case P.Cmd.dpQuery, P.Cmd.dpQueryNew:
                guard (try? P.decrypt(req.payload, key: sessionKey)) != nil else { return }  // wrong key
                reply(fd, req.seq, req.cmd, sessionKey, P.json(["devId": "dev1", "dps": dps] as [String: Any]))
            case P.Cmd.control, P.Cmd.controlNew:
                var bytes = req.payload
                if version == .v33 { bytes.removeFirst(15) }
                guard var plain = try? P.decrypt(bytes, key: sessionKey) else { return }
                if version == .v34 { plain.removeFirst(15) }
                guard let obj = try? JSONSerialization.jsonObject(with: Data(plain)) as? [String: Any] else { return }
                let sent = (obj["dps"] as? [String: Any]) ?? ((obj["data"] as? [String: Any])?["dps"] as? [String: Any]) ?? [:]
                let isQuery = !sent.isEmpty && sent.values.allSatisfy { $0 is NSNull }
                if !isQuery {
                    lock.lock()
                    for (k, v) in sent { _dps[k] = v }
                    _received.append(sent)
                    lock.unlock()
                }
                // Devices acknowledge, and push an unsolicited status frame around it.
                let push = P.json(["dps": dps])
                let pushPayload: [UInt8] = P.be32(0) + ((try? P.encrypt(push, key: sessionKey)) ?? [])
                if !isQuery { write(fd, P.encode(version, seq: 99, cmd: P.Cmd.status, payload: pushPayload, hmacKey: sessionKey)) }
                write(fd, P.encode(version, seq: req.seq, cmd: req.cmd, payload: P.be32(0), hmacKey: sessionKey))
                if isQuery { write(fd, P.encode(version, seq: 100, cmd: P.Cmd.status, payload: pushPayload, hmacKey: sessionKey)) }
            default: return
            }
        }
    }

    private func reply(_ fd: Int32, _ seq: UInt32, _ cmd: UInt32, _ key: [UInt8], _ json: [UInt8]) {
        write(fd, P.encode(version, seq: seq, cmd: cmd, payload: P.be32(0) + ((try? P.encrypt(json, key: key)) ?? []), hmacKey: key))
    }
}

final class TuyaLocalHubTests: XCTestCase {
    private let keyString = "0123456789abcdef"
    private let map = ["switch_led": 20, "work_mode": 21, "bright_value_v2": 22]

    private func makeHub(for fake: FakeTuyaDevice) async -> TuyaLocalHub {
        let hub = TuyaLocalHub(port: fake.port)
        let device = TuyaDevice(id: "dev1", name: "Lamp", category: "dj", status: [], local_key: keyString)
        await hub.register([device], dpMaps: ["dev1": map])
        await hub.setAddress("dev1", ip: "127.0.0.1", version: fake.version)
        return hub
    }

    private func roundTrip(_ version: P.Version) async throws {
        let fake = FakeTuyaDevice(version: version, key: Array(keyString.utf8))
        defer { fake.stop() }
        let hub = await makeHub(for: fake)

        let readings = await hub.poll()
        let byCode = Dictionary((readings["dev1"] ?? []).map { ($0.code, $0.value) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(byCode["switch_led"]?.boolValue, true, "poll failed for \(version)")
        XCTAssertEqual(byCode["bright_value_v2"]?.intValue, 500)
        XCTAssertEqual(byCode["work_mode"]?.stringValue, "white")

        let ok = await hub.send("dev1", [TuyaCommand(code: "switch_led", value: .bool(false)),
                                         TuyaCommand(code: "bright_value_v2", value: .int(300))])
        XCTAssertTrue(ok, "send failed for \(version)")
        XCTAssertEqual(fake.received.last?["20"] as? Bool, false)
        XCTAssertEqual(fake.received.last?["22"] as? Int, 300)
        let count = await hub.localCount
        XCTAssertEqual(count, 1)
    }

    func testLocalConversationV33() async throws { try await roundTrip(.v33) }
    func testLocalConversationV34() async throws { try await roundTrip(.v34) }

    func testOneConnectionIsReused() async {
        let fake = FakeTuyaDevice(version: .v34, key: Array(keyString.utf8))
        defer { fake.stop() }
        let hub = await makeHub(for: fake)
        _ = await hub.poll()
        _ = await hub.send("dev1", [TuyaCommand(code: "switch_led", value: .bool(false))])
        let readings = await hub.poll()
        XCTAssertNotNil(readings["dev1"])
        XCTAssertEqual(fake.connections, 1)
    }

    func testColorTravelsAsHexOverTheLAN() async {
        let fake = FakeTuyaDevice(version: .v33, key: Array(keyString.utf8))
        defer { fake.stop() }
        let hub = TuyaLocalHub(port: fake.port)
        await hub.register([TuyaDevice(id: "dev1", name: "Lamp", category: "dj", local_key: keyString)],
                           dpMaps: ["dev1": ["colour_data_v2": 24]])
        await hub.setAddress("dev1", ip: "127.0.0.1", version: .v33)
        let ok = await hub.send("dev1", [TuyaCommand(code: "colour_data_v2", value: .hsv(h: 120, s: 1000, v: 500))])
        XCTAssertTrue(ok)
        XCTAssertEqual(fake.received.last?["24"] as? String, "007803e801f4")
        let hsv = JSONValue.string("007803e801f4").hsv
        XCTAssertEqual(hsv?.h, 120)
        XCTAssertEqual(hsv?.s, 1000)
        XCTAssertEqual(hsv?.v, 500)
    }

    func testAlternateStatusRequestIsUsedWhenNeeded() async {
        let fake = FakeTuyaDevice(version: .v33, key: Array(keyString.utf8), alternateOnly: true)
        defer { fake.stop() }
        let hub = await makeHub(for: fake)
        let readings = await hub.poll()
        XCTAssertFalse((readings["dev1"] ?? []).isEmpty)
        XCTAssertTrue(fake.received.isEmpty, "asking for status must not change anything")
    }

    func testScanFindsDeviceAndItsProtocolVersion() async {
        for version in [P.Version.v33, .v34] {
            let fake = FakeTuyaDevice(version: version, key: Array(keyString.utf8))
            defer { fake.stop() }
            let hub = TuyaLocalHub(port: fake.port, hosts: { ["127.0.0.1"] })
            await hub.register([TuyaDevice(id: "dev1", name: "Lamp", category: "dj", local_key: keyString)],
                               dpMaps: ["dev1": map])
            await hub.discover()
            let found = await hub.addresses()
            XCTAssertEqual(found["dev1"], TuyaAddress(ip: "127.0.0.1", version: version.rawValue))
        }
    }

    func testSubnetHosts() {
        let hosts = TuyaScanner.hosts(ip: 0xC0A8_0105, mask: 0xFFFF_FF00)
        XCTAssertEqual(hosts.count, 253)
        XCTAssertTrue(hosts.contains("192.168.1.254"))
        XCTAssertFalse(hosts.contains("192.168.1.5"))
        XCTAssertEqual(TuyaScanner.hosts(ip: 0x0A00_0105, mask: 0xFF00_0000).count, 253, "large networks are capped")
    }

    func testSendFallsBackWhenDeviceUnreachable() async {
        let hub = TuyaLocalHub(port: 1)  // nothing listens here
        await hub.register([TuyaDevice(id: "dev1", name: "Lamp", category: "dj", local_key: keyString)], dpMaps: ["dev1": map])
        await hub.setAddress("dev1", ip: "127.0.0.1", version: .v33)
        let ok = await hub.send("dev1", [TuyaCommand(code: "switch_led", value: .bool(true))])
        XCTAssertFalse(ok)
        let count = await hub.localCount
        XCTAssertEqual(count, 0, "a failing device is skipped for a while")
    }

    func testUnknownCodeIsNotSentLocally() async {
        let fake = FakeTuyaDevice(version: .v33, key: Array(keyString.utf8))
        defer { fake.stop() }
        let hub = await makeHub(for: fake)
        let ok = await hub.send("dev1", [TuyaCommand(code: "mystery", value: .int(1))])
        XCTAssertFalse(ok)
        XCTAssertTrue(fake.received.isEmpty)
    }

    func testDeviceThatRecoversIsNoLongerMissing() async {
        let fake = FakeTuyaDevice(version: .v33, key: Array(keyString.utf8))
        defer { fake.stop() }
        let hub = await makeHub(for: fake)
        await hub.setAddress("dev1", ip: "bad address", version: .v33)
        let command = [TuyaCommand(code: "switch_led", value: .bool(false))]
        let first = await hub.send("dev1", command)
        XCTAssertFalse(first)
        await hub.setAddress("dev1", ip: "127.0.0.1", version: .v33)
        let skipped = await hub.send("dev1", command)
        XCTAssertFalse(skipped, "a device that just failed is left alone for a while")
        let forced = await hub.send("dev1", command, evenIfBroken: true)
        XCTAssertTrue(forced)
        let count = await hub.localCount
        XCTAssertEqual(count, 1)
    }

    func testDevicesWithoutLocalKeyAreIgnored() async {
        let hub = TuyaLocalHub()
        await hub.register([TuyaDevice(id: "x", name: "No key", category: "dj")], dpMaps: [:])
        await hub.setAddress("x", ip: "127.0.0.1", version: .v33)
        let count = await hub.localCount
        XCTAssertEqual(count, 0)
    }
}

final class TuyaDeviceMergeTests: XCTestCase {
    func testDecodesLocalKeyAndMergesReadings() throws {
        let json = #"{"id":"a","name":"Lamp","category":"dj","local_key":"0123456789abcdef","ip":"1.2.3.4","status":[{"code":"switch_led","value":false},{"code":"bright_value_v2","value":100}]}"#
        let d = try JSONDecoder().decode(TuyaDevice.self, from: Data(json.utf8))
        XCTAssertEqual(d.local_key, "0123456789abcdef")
        let merged = d.merging([(code: "switch_led", value: .bool(true)), (code: "work_mode", value: .string("white"))])
        let byCode = Dictionary(uniqueKeysWithValues: (merged.status ?? []).map { ($0.code, $0.value) })
        XCTAssertEqual(byCode["switch_led"]?.boolValue, true)
        XCTAssertEqual(byCode["bright_value_v2"]?.intValue, 100)
        XCTAssertEqual(byCode["work_mode"]?.stringValue, "white")
    }
}
