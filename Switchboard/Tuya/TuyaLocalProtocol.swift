import Foundation
import CryptoKit
import CommonCrypto

/// Pure packet framing and crypto for Tuya's local LAN protocol (versions 3.3 and 3.4).
/// No sockets in here, so everything is unit-testable.
enum TuyaLocalProtocol {
    enum Version: String, Sendable {
        case v33 = "3.3"
        case v34 = "3.4"
    }

    enum Cmd {
        static let sessKeyStart: UInt32 = 3
        static let sessKeyResp: UInt32 = 4
        static let sessKeyFinish: UInt32 = 5
        static let control: UInt32 = 7
        static let status: UInt32 = 8
        static let dpQuery: UInt32 = 10
        static let controlNew: UInt32 = 13
        static let dpQueryNew: UInt32 = 16
    }

    enum Failure: LocalizedError {
        case malformed(String)
        case badChecksum
        case crypto
        case device(String)
        /// The device only answers the alternate status request (Tuya's "device22" kind).
        case needsAlternateQuery

        var errorDescription: String? {
            switch self {
            case .malformed(let m): return "Local Tuya packet invalid: \(m)"
            case .badChecksum: return "Local Tuya packet failed its checksum."
            case .crypto: return "Local Tuya packet could not be decrypted (wrong local key?)."
            case .device(let m): return "Device refused the local command: \(m)"
            case .needsAlternateQuery: return "The device needs a different status request."
            }
        }
    }

    static let prefix: UInt32 = 0x000055AA
    static let suffix: UInt32 = 0x0000AA55

    struct Frame {
        var seq: UInt32
        var cmd: UInt32
        var retcode: UInt32?
        /// Still encrypted, without return code, checksum or suffix.
        var payload: [UInt8]
    }

    // MARK: Byte helpers

    static func be32(_ v: UInt32) -> [UInt8] {
        [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]
    }

    static func readBE32(_ b: [UInt8], _ at: Int) -> UInt32 {
        (UInt32(b[at]) << 24) | (UInt32(b[at + 1]) << 16) | (UInt32(b[at + 2]) << 8) | UInt32(b[at + 3])
    }

    static func xor(_ a: [UInt8], _ b: [UInt8]) -> [UInt8] {
        zip(a, b).map { $0 ^ $1 }
    }

    // MARK: Checksums

    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1 }
        }
        return ~crc
    }

    static func hmac(key: [UInt8], _ data: [UInt8]) -> [UInt8] {
        Array(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
    }

    // MARK: AES-128-ECB

    static func aes(_ op: Int, key: [UInt8], _ data: [UInt8], pad: Bool) -> [UInt8]? {
        guard key.count == 16 else { return nil }
        var out = [UInt8](repeating: 0, count: data.count + kCCBlockSizeAES128)
        var moved = 0
        let capacity = out.count
        let options = CCOptions(kCCOptionECBMode) | (pad ? CCOptions(kCCOptionPKCS7Padding) : 0)
        let status = CCCrypt(CCOperation(op), CCAlgorithm(kCCAlgorithmAES), options,
                             key, key.count, nil, data, data.count, &out, capacity, &moved)
        guard status == kCCSuccess else { return nil }
        return Array(out.prefix(moved))
    }

    static func encrypt(_ data: [UInt8], key: [UInt8], pad: Bool = true) throws -> [UInt8] {
        guard let r = aes(kCCEncrypt, key: key, data, pad: pad) else { throw Failure.crypto }
        return r
    }

    static func decrypt(_ data: [UInt8], key: [UInt8], pad: Bool = true) throws -> [UInt8] {
        guard !data.isEmpty, let r = aes(kCCDecrypt, key: key, data, pad: pad) else { throw Failure.crypto }
        return r
    }

    // MARK: Framing

    /// `payload` must already be encrypted. 3.3 frames end with a CRC32, 3.4 frames with an
    /// HMAC-SHA256 made with `hmacKey` (the local key, or the session key once negotiated).
    static func encode(_ version: Version, seq: UInt32, cmd: UInt32, payload: [UInt8], hmacKey: [UInt8]) -> [UInt8] {
        let tail = version == .v34 ? 32 : 4
        var out = be32(prefix) + be32(seq) + be32(cmd) + be32(UInt32(payload.count + tail + 4)) + payload
        out += version == .v34 ? hmac(key: hmacKey, out) : be32(crc32(out))
        out += be32(suffix)
        return out
    }

    /// Total length of the frame starting with this 16-byte header, or nil if the header is invalid.
    static func frameLength(header: [UInt8]) -> Int? {
        guard header.count >= 16, readBE32(header, 0) == prefix else { return nil }
        let len = Int(readBE32(header, 12))
        guard len >= 8, len <= 8192 else { return nil }
        return 16 + len
    }

    /// `expectReturnCode`: frames sent by a device start with a 4-byte return code.
    static func decode(_ version: Version, _ data: [UInt8], hmacKey: [UInt8], expectReturnCode: Bool = true) throws -> Frame {
        guard let total = frameLength(header: data), data.count >= total else { throw Failure.malformed("length") }
        let tail = version == .v34 ? 32 : 4
        let tailStart = total - 4 - tail
        guard tailStart >= 16, readBE32(data, total - 4) == suffix else { throw Failure.malformed("suffix") }
        let signed = Array(data[0..<tailStart])
        if version == .v34 {
            guard hmac(key: hmacKey, signed) == Array(data[tailStart..<(total - 4)]) else { throw Failure.badChecksum }
        } else {
            guard crc32(signed) == readBE32(data, tailStart) else { throw Failure.badChecksum }
        }
        var region = Array(data[16..<tailStart])
        var ret: UInt32?
        if expectReturnCode, region.count >= 4, readBE32(region, 0) < 256 {
            ret = readBE32(region, 0)
            region.removeFirst(4)
        }
        return Frame(seq: readBE32(data, 4), cmd: readBE32(data, 8), retcode: ret, payload: region)
    }

    // MARK: Payloads

    /// "3.x" followed by 12 zero bytes.
    static func versionHeader(_ v: Version) -> [UInt8] { Array(v.rawValue.utf8) + [UInt8](repeating: 0, count: 12) }

    static func json(_ object: Any) -> [UInt8] {
        Array((try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data())
    }

    static func timestamp() -> String { String(Int(Date().timeIntervalSince1970)) }

    /// Encrypted request payload for a status query.
    static func queryPayload(_ v: Version, deviceID: String, key: [UInt8]) throws -> (cmd: UInt32, payload: [UInt8]) {
        let body = json(["gwId": deviceID, "devId": deviceID, "uid": deviceID, "t": timestamp()])
        return (v == .v34 ? Cmd.dpQueryNew : Cmd.dpQuery, try encrypt(body, key: key))
    }

    /// Encrypted request payload that sets data points (`dps` keys are data point numbers as strings).
    static func controlPayload(_ v: Version, deviceID: String, dps: [String: Any], key: [UInt8]) throws -> (cmd: UInt32, payload: [UInt8]) {
        switch v {
        case .v33:
            let body = json(["devId": deviceID, "uid": deviceID, "t": timestamp(), "dps": dps] as [String: Any])
            return (Cmd.control, versionHeader(v) + (try encrypt(body, key: key)))
        case .v34:
            let body = json(["protocol": 5, "t": Int(Date().timeIntervalSince1970), "data": ["dps": dps]] as [String: Any])
            return (Cmd.controlNew, try encrypt(versionHeader(v) + body, key: key))
        }
    }

    /// Decrypts a device reply and returns the data points it carries, if any.
    static func dps(from frame: Frame, _ v: Version, key: [UInt8]) throws -> [String: JSONValue]? {
        var bytes = frame.payload
        if isUnvalidReply(bytes, v, key: key) { throw Failure.needsAlternateQuery }
        if let ret = frame.retcode, ret != 0 { throw Failure.device("code \(ret)") }
        guard !bytes.isEmpty else { return nil }
        let header = Array(v.rawValue.utf8)
        if v == .v33, bytes.starts(with: header), bytes.count > 15 { bytes.removeFirst(15) }
        var plain: [UInt8]
        if bytes.count % 16 == 0, let decrypted = try? decrypt(bytes, key: key) {
            plain = decrypted
        } else if bytes.first == UInt8(ascii: "{") {
            plain = bytes  // some devices answer with plain JSON (usually an error message)
        } else {
            throw Failure.crypto
        }
        if v == .v34, plain.starts(with: header), plain.count > 15 { plain.removeFirst(15) }
        guard let obj = try? JSONSerialization.jsonObject(with: Data(plain)) as? [String: Any] else {
            throw Failure.device(String(decoding: plain, as: UTF8.self))
        }
        let dict = (obj["dps"] as? [String: Any]) ?? ((obj["data"] as? [String: Any])?["dps"] as? [String: Any])
        guard let dict, let data = try? JSONSerialization.data(withJSONObject: dict) else {
            if let err = obj["msg"] as? String ?? obj["error"] as? String { throw Failure.device(err) }
            return nil
        }
        return try? JSONDecoder().decode([String: JSONValue].self, from: data)
    }

    /// "json obj data unvalid" (sic), sent plain or encrypted by devices that want the alternate query.
    static func isUnvalidReply(_ payload: [UInt8], _ v: Version, key: [UInt8]) -> Bool {
        var bytes = payload
        if bytes.starts(with: Array(v.rawValue.utf8)), bytes.count > 15 { bytes.removeFirst(15) }
        let marker = "data unvalid"
        if String(decoding: bytes, as: UTF8.self).contains(marker) { return true }
        guard bytes.count % 16 == 0, let plain = try? decrypt(bytes, key: key) else { return false }
        return String(decoding: plain, as: UTF8.self).contains(marker)
    }

    /// Alternate status request: a "control" message that sets every wanted data point to null.
    static func alternateQueryPayload(_ v: Version, deviceID: String, dpIDs: [Int], key: [UInt8]) throws -> (cmd: UInt32, payload: [UInt8]) {
        var dps: [String: Any] = [:]
        for n in dpIDs { dps[String(n)] = NSNull() }
        let body = json(["devId": deviceID, "uid": deviceID, "t": timestamp(), "dps": dps] as [String: Any])
        return (Cmd.controlNew, versionHeader(v) + (try encrypt(body, key: key)))
    }

    // MARK: 3.4 session key

    /// Session key = AES-ECB(localKey, localNonce XOR remoteNonce), no padding.
    static func sessionKey(localKey: [UInt8], localNonce: [UInt8], remoteNonce: [UInt8]) throws -> [UInt8] {
        try encrypt(xor(localNonce, remoteNonce), key: localKey, pad: false)
    }
}
