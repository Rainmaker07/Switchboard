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

final class TCPConnection {
    private var fd: Int32 = -1

    init(host: String, port: UInt16, timeout: TimeInterval) throws {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else { throw TuyaSocketError.connect("bad address") }
        fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw TuyaSocketError.connect("no socket") }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        if rc != 0 {
            guard errno == EINPROGRESS else { let e = String(cString: strerror(errno)); close(); throw TuyaSocketError.connect(e) }
            var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let n = poll(&p, 1, Int32(timeout * 1000))
            if n <= 0 { close(); throw TuyaSocketError.timeout }
            var err: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
            if err != 0 { close(); throw TuyaSocketError.connect(String(cString: strerror(err))) }
        }
    }

    deinit { close() }

    func close() {
        if fd >= 0 { Darwin.close(fd); fd = -1 }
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

// MARK: - One conversation with one device

/// What the app needs to talk to one device on the LAN.
struct TuyaLocalTarget: Sendable {
    let id: String
    let ip: String
    let key: [UInt8]
    let version: TuyaLocalProtocol.Version
    var port: UInt16 = 6668
}

enum TuyaLocalSession {
    typealias P = TuyaLocalProtocol

    /// Opens a connection and, for 3.4, negotiates the session key. Returns the key to use afterwards.
    private static func open(_ t: TuyaLocalTarget, seq: inout UInt32) throws -> (TCPConnection, [UInt8]) {
        let conn = try TCPConnection(host: t.ip, port: t.port, timeout: 2.5)
        guard t.version == .v34 else { return (conn, t.key) }
        let localNonce = (0..<16).map { _ in UInt8.random(in: 0...255) }
        seq += 1
        try conn.send(P.encode(.v34, seq: seq, cmd: P.Cmd.sessKeyStart, payload: P.encrypt(localNonce, key: t.key), hmacKey: t.key))
        let reply = try P.decode(.v34, try conn.receiveFrame(timeout: 3), hmacKey: t.key)
        guard reply.cmd == P.Cmd.sessKeyResp else { throw P.Failure.malformed("handshake") }
        let plain = try P.decrypt(reply.payload, key: t.key)
        guard plain.count >= 48 else { throw P.Failure.malformed("handshake length") }
        let remoteNonce = Array(plain[0..<16])
        guard Array(plain[16..<48]) == P.hmac(key: t.key, localNonce) else { throw P.Failure.crypto }
        seq += 1
        try conn.send(P.encode(.v34, seq: seq, cmd: P.Cmd.sessKeyFinish,
                               payload: P.encrypt(P.hmac(key: t.key, remoteNonce), key: t.key), hmacKey: t.key))
        return (conn, try P.sessionKey(localKey: t.key, localNonce: localNonce, remoteNonce: remoteNonce))
    }

    /// Reads frames until one with an accepted command arrives (devices also push unsolicited status frames).
    private static func awaitReply(_ conn: TCPConnection, _ t: TuyaLocalTarget, key: [UInt8], cmds: Set<UInt32>) throws -> P.Frame {
        let deadline = Date().addingTimeInterval(4)
        while true {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { throw TuyaSocketError.timeout }
            let frame = try P.decode(t.version, try conn.receiveFrame(timeout: left), hmacKey: key)
            if cmds.contains(frame.cmd) { return frame }
        }
    }

    /// Current data points, keyed by data point number.
    static func query(_ t: TuyaLocalTarget) throws -> [String: JSONValue] {
        var seq: UInt32 = 0
        let (conn, key) = try open(t, seq: &seq)
        defer { conn.close() }
        let (cmd, payload) = try P.queryPayload(t.version, deviceID: t.id, key: key)
        seq += 1
        try conn.send(P.encode(t.version, seq: seq, cmd: cmd, payload: payload, hmacKey: key))
        let frame = try awaitReply(conn, t, key: key, cmds: [cmd])
        guard let dps = try P.dps(from: frame, t.version, key: key) else { throw P.Failure.device("empty status") }
        return dps
    }

    /// Sets data points (`dps` keys are data point numbers as strings).
    static func control(_ t: TuyaLocalTarget, dps: [String: Any]) throws {
        var seq: UInt32 = 0
        let (conn, key) = try open(t, seq: &seq)
        defer { conn.close() }
        let (cmd, payload) = try P.controlPayload(t.version, deviceID: t.id, dps: dps, key: key)
        seq += 1
        try conn.send(P.encode(t.version, seq: seq, cmd: cmd, payload: payload, hmacKey: key))
        let frame = try awaitReply(conn, t, key: key, cmds: [P.Cmd.control, P.Cmd.controlNew])
        _ = try P.dps(from: frame, t.version, key: key)  // throws if the device reported an error
    }
}

// MARK: - UDP discovery

enum TuyaDiscovery {
    /// Listens for Tuya device broadcasts for `duration` seconds and returns what it heard, keyed by device id.
    static func listen(duration: TimeInterval) -> [String: TuyaLocalProtocol.Announcement] {
        var sockets: [Int32] = []
        for port in [UInt16(6666), UInt16(6667)] {
            let fd = socket(AF_INET, SOCK_DGRAM, 0)
            guard fd >= 0 else { continue }
            var one: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &one, socklen_t(MemoryLayout<Int32>.size))
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            addr.sin_addr.s_addr = INADDR_ANY.bigEndian
            let rc = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            if rc == 0 { sockets.append(fd) } else { Darwin.close(fd) }
        }
        defer { sockets.forEach { Darwin.close($0) } }
        guard !sockets.isEmpty else { return [:] }

        var found: [String: TuyaLocalProtocol.Announcement] = [:]
        let deadline = Date().addingTimeInterval(duration)
        var buf = [UInt8](repeating: 0, count: 4096)
        while deadline.timeIntervalSinceNow > 0 {
            var polls = sockets.map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }
            let r = poll(&polls, nfds_t(polls.count), Int32(max(deadline.timeIntervalSinceNow * 1000, 1)))
            if r <= 0 { continue }
            for p in polls where p.revents & Int16(POLLIN) != 0 {
                let size = buf.count
                let n = recv(p.fd, &buf, size, 0)
                if n > 0, let a = TuyaLocalProtocol.parseAnnouncement(Array(buf.prefix(n))) { found[a.id] = a }
            }
        }
        return found
    }
}
