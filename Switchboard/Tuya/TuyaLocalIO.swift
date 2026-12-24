import Foundation
import Darwin

/// Blocking BSD-socket helpers for the Tuya LAN protocol. Always call from a background thread.
enum TuyaSocketError: LocalizedError {
    case connect(String)
    case timeout
    case closed

    var errorDescription: String? {
        switch self {
        case .connect(let m): return "Could not reach the device on your network (\(m))."
        case .timeout: return "The device did not answer on your network."
        case .closed: return "The device closed the connection."
        }
    }
}

private func ipv4Address(_ host: String, _ port: UInt16) -> sockaddr_in? {
    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = port.bigEndian
    guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else { return nil }
    return addr
}

/// Starts a non-blocking connect. Returns the socket, or nil if it failed at once.
private func startConnect(_ host: String, _ port: UInt16) -> Int32? {
    guard var addr = ipv4Address(host, port) else { return nil }
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    var one: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    let rc = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    if rc != 0 && errno != EINPROGRESS { Darwin.close(fd); return nil }
    return fd
}

private func connectError(_ fd: Int32) -> Int32 {
    var err: Int32 = 0
    var len = socklen_t(MemoryLayout<Int32>.size)
    getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
    return err
}

final class TCPConnection {
    private var fd: Int32 = -1

    init(host: String, port: UInt16, timeout: TimeInterval) throws {
        guard let s = startConnect(host, port) else { throw TuyaSocketError.connect("unreachable") }
        fd = s
        var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        if poll(&p, 1, Int32(timeout * 1000)) <= 0 { close(); throw TuyaSocketError.timeout }
        let err = connectError(fd)
        if err != 0 { close(); throw TuyaSocketError.connect(String(cString: strerror(err))) }
    }

    deinit { close() }

    func close() {
        if fd >= 0 { Darwin.close(fd); fd = -1 }
    }

    /// Throws away anything the device pushed since the last request; false if it hung up.
    func drain() -> Bool {
        var buf = [UInt8](repeating: 0, count: 1024)
        while fd >= 0 {
            let n = Darwin.recv(fd, &buf, 1024, 0)  // the socket is non-blocking
            if n > 0 { continue }
            if n < 0 && errno == EINTR { continue }
            return n < 0 && errno == EAGAIN
        }
        return false
    }

    func send(_ bytes: [UInt8]) throws {
        var sent = 0
        while sent < bytes.count {
            var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard poll(&p, 1, 3000) > 0 else { throw TuyaSocketError.timeout }
            let n = bytes.withUnsafeBytes { Darwin.send(fd, $0.baseAddress! + sent, bytes.count - sent, 0) }
            if n < 0 {
                if errno == EAGAIN || errno == EINTR { continue }
                throw TuyaSocketError.closed
            }
            sent += n
        }
    }

    func receive(_ count: Int, timeout: TimeInterval) throws -> [UInt8] {
        var out = [UInt8]()
        let deadline = Date().addingTimeInterval(timeout)
        while out.count < count {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { throw TuyaSocketError.timeout }
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let r = poll(&p, 1, Int32(max(remaining * 1000, 1)))
            if r < 0, errno == EINTR { continue }
            guard r > 0 else { throw TuyaSocketError.timeout }
            var buf = [UInt8](repeating: 0, count: count - out.count)
            let size = buf.count
            let n = Darwin.recv(fd, &buf, size, 0)
            if n < 0 {
                if errno == EAGAIN || errno == EINTR { continue }
                throw TuyaSocketError.closed
            }
            if n == 0 { throw TuyaSocketError.closed }
            out += buf.prefix(n)
        }
        return out
    }

    /// Reads one complete Tuya frame (header + body).
    func receiveFrame(timeout: TimeInterval) throws -> [UInt8] {
        let deadline = Date().addingTimeInterval(timeout)
        let header = try receive(16, timeout: timeout)
        guard let total = TuyaLocalProtocol.frameLength(header: header) else {
            throw TuyaLocalProtocol.Failure.malformed("header")
        }
        return header + (try receive(total - 16, timeout: max(deadline.timeIntervalSinceNow, 0.2)))
    }
}

// MARK: - A conversation with one device

/// What the app needs to talk to one device on the LAN.
struct TuyaLocalTarget: Sendable, Equatable {
    let id: String
    let ip: String
    let key: [UInt8]
    let version: TuyaLocalProtocol.Version
    var port: UInt16 = 6668
    /// Data point numbers, only needed for devices that use the alternate status request.
    var dpIDs: [Int] = []
}

/// One connection to a device, kept open between requests. Not thread-safe: use it from one serial queue.
final class TuyaLocalLink {
    typealias P = TuyaLocalProtocol

    let target: TuyaLocalTarget
    private let replyTimeout: TimeInterval
    private var conn: TCPConnection?
    private var sessionKey: [UInt8] = []
    private var seq: UInt32 = 0
    private var alternateQuery = false

    init(_ target: TuyaLocalTarget, replyTimeout: TimeInterval = 4) {
        self.target = target
        self.replyTimeout = replyTimeout
    }

    func close() {
        conn?.close()
        conn = nil
    }

    /// Opens a connection and, for 3.4, negotiates the session key.
    private func open() throws -> TCPConnection {
        let c = try TCPConnection(host: target.ip, port: target.port, timeout: 2.5)
        seq = 0
        sessionKey = target.key
        guard target.version == .v34 else { return c }
        let key = target.key
        let localNonce = (0..<16).map { _ in UInt8.random(in: 0...255) }
        seq += 1
        try c.send(P.encode(.v34, seq: seq, cmd: P.Cmd.sessKeyStart, payload: P.encrypt(localNonce, key: key), hmacKey: key))
        let reply = try P.decode(.v34, try c.receiveFrame(timeout: replyTimeout), hmacKey: key)
        guard reply.cmd == P.Cmd.sessKeyResp else { throw P.Failure.malformed("handshake") }
        let plain = try P.decrypt(reply.payload, key: key)
        guard plain.count >= 48 else { throw P.Failure.malformed("handshake length") }
        let remoteNonce = Array(plain[0..<16])
        guard Array(plain[16..<48]) == P.hmac(key: key, localNonce) else { throw P.Failure.crypto }
        seq += 1
        try c.send(P.encode(.v34, seq: seq, cmd: P.Cmd.sessKeyFinish,
                            payload: P.encrypt(P.hmac(key: key, remoteNonce), key: key), hmacKey: key))
        sessionKey = try P.sessionKey(localKey: key, localNonce: localNonce, remoteNonce: remoteNonce)
        return c
    }

    /// Runs `body` on the open connection. A connection the device has quietly dropped is reopened once.
    private func withConnection<T>(_ body: (TCPConnection) throws -> T) throws -> T {
        var reused = false
        if let c = conn {
            if c.drain() { reused = true } else { close() }
        }
        do {
            let c = try conn ?? open()
            conn = c
            return try body(c)
        } catch {
            close()
            guard reused, Self.isConnectionFault(error) else { throw error }
            let c = try open()
            conn = c
            do { return try body(c) } catch { close(); throw error }
        }
    }

    /// Faults that a fresh connection can cure, as opposed to the device saying no.
    private static func isConnectionFault(_ error: Error) -> Bool {
        switch error {
        case is TuyaSocketError, P.Failure.malformed, P.Failure.badChecksum, P.Failure.crypto: return true
        default: return false
        }
    }

    private func request(_ c: TCPConnection, cmd: UInt32, payload: [UInt8]) throws {
        seq += 1
        try c.send(P.encode(target.version, seq: seq, cmd: cmd, payload: payload, hmacKey: sessionKey))
    }

    /// Reads frames until an accepted one arrives (devices also push unsolicited status frames).
    private func awaitReply(_ c: TCPConnection, accept: (P.Frame) -> Bool) throws -> P.Frame {
        let deadline = Date().addingTimeInterval(replyTimeout)
        while true {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { throw TuyaSocketError.timeout }
            let frame = try P.decode(target.version, try c.receiveFrame(timeout: left), hmacKey: sessionKey)
            if accept(frame) { return frame }
        }
    }

    /// Current data points, keyed by data point number.
    func query() throws -> [String: JSONValue] {
        do {
            return try withConnection { try performQuery($0) }
        } catch P.Failure.needsAlternateQuery where !alternateQuery && !target.dpIDs.isEmpty {
            alternateQuery = true
            return try withConnection { try performQuery($0) }
        }
    }

    private func performQuery(_ c: TCPConnection) throws -> [String: JSONValue] {
        let alternate = alternateQuery
        let (cmd, payload) = try alternate
            ? P.alternateQueryPayload(target.version, deviceID: target.id, dpIDs: target.dpIDs, key: sessionKey)
            : P.queryPayload(target.version, deviceID: target.id, key: sessionKey)
        try request(c, cmd: cmd, payload: payload)
        // The alternate request is answered by an empty acknowledgement followed by a status frame.
        let frame = try awaitReply(c) { f in
            alternate ? (f.cmd == P.Cmd.status || (f.cmd == cmd && !f.payload.isEmpty)) : f.cmd == cmd
        }
        guard let dps = try P.dps(from: frame, target.version, key: sessionKey) else { throw P.Failure.device("empty status") }
        return dps
    }

    /// Sets data points (`dps` keys are data point numbers as strings).
    func control(_ dps: [String: Any]) throws {
        try withConnection { c in
            let (cmd, payload) = try P.controlPayload(target.version, deviceID: target.id, dps: dps, key: sessionKey)
            try request(c, cmd: cmd, payload: payload)
            let frame = try awaitReply(c) { $0.cmd == P.Cmd.control || $0.cmd == P.Cmd.controlNew }
            _ = try P.dps(from: frame, target.version, key: sessionKey)  // throws if the device reported an error
        }
    }
}

// MARK: - Finding devices

/// Finds Tuya devices by knocking on their port across the Wi-Fi subnet. (Listening for their
/// broadcasts would need a special entitlement from Apple.)
enum TuyaScanner {
    /// Every other address on the phone's Wi-Fi subnet (at most the surrounding 254).
    static func subnetHosts() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var next = list
        while let entry = next {
            let i = entry.pointee
            next = i.ifa_next
            guard String(cString: i.ifa_name) == "en0", let a = i.ifa_addr, let m = i.ifa_netmask,
                  a.pointee.sa_family == UInt8(AF_INET) else { continue }
            let ip = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let mask = m.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            return hosts(ip: ip, mask: mask)
        }
        return []
    }

    static func hosts(ip: UInt32, mask: UInt32) -> [String] {
        let m = max(mask, 0xFFFF_FF00)
        let base = ip & m
        let size = ~m
        guard size > 1 else { return [] }
        return (1..<size).map { base + $0 }.filter { $0 != ip }.map {
            "\($0 >> 24).\($0 >> 16 & 255).\($0 >> 8 & 255).\($0 & 255)"
        }
    }

    /// The hosts that accept a TCP connection on `port`.
    static func openHosts(_ hosts: [String], port: UInt16, timeout: TimeInterval = 0.8) -> [String] {
        var open: [String] = []
        var index = 0
        while index < hosts.count {
            let batch = hosts[index..<min(index + 64, hosts.count)]
            index += 64
            var pending: [(host: String, fd: Int32)] = batch.compactMap { h in startConnect(h, port).map { (host: h, fd: $0) } }
            let deadline = Date().addingTimeInterval(timeout)
            while !pending.isEmpty && deadline.timeIntervalSinceNow > 0 {
                var polls = pending.map { pollfd(fd: $0.fd, events: Int16(POLLOUT), revents: 0) }
                guard poll(&polls, nfds_t(polls.count), Int32(max(deadline.timeIntervalSinceNow * 1000, 1))) > 0 else { continue }
                var still: [(host: String, fd: Int32)] = []
                for (item, p) in zip(pending, polls) {
                    if p.revents == 0 { still.append(item); continue }
                    if connectError(item.fd) == 0 { open.append(item.host) }
                    Darwin.close(item.fd)
                }
                pending = still
            }
            pending.forEach { Darwin.close($0.fd) }
        }
        return open
    }
}
