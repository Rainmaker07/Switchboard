import Foundation
import CryptoKit

/// Tuya cloud data centers. Pick the one your Tuya / Smart Life account lives in.
enum TuyaRegion: String, CaseIterable, Identifiable {
    case us = "Americas (West)"
    case usEast = "Americas (East)"
    case eu = "Europe (Central)"
    case euWest = "Europe (West)"
    case india = "India"
    case china = "China"

    var id: String { rawValue }

    var host: String {
        switch self {
        case .us: return "https://openapi.tuyaus.com"
        case .usEast: return "https://openapi-ueaz.tuyaus.com"
        case .eu: return "https://openapi.tuyaeu.com"
        case .euWest: return "https://openapi-weaz.tuyaeu.com"
        case .india: return "https://openapi.tuyain.com"
        case .china: return "https://openapi.tuyacn.com"
        }
    }
}

struct TuyaConfig: Equatable {
    var accessID: String
    var accessSecret: String
    var region: TuyaRegion
    /// The UID of the linked Smart Life / Tuya Smart app account (shown in the Tuya IoT console).
    var uid: String
}

enum TuyaError: LocalizedError {
    case api(code: Int?, message: String)
    case badResponse

    /// Tuya's own fix for error 28841107.
    static let suspendedDataCenterHelp = """
    How to fix it on iot.tuya.com:
    1. Open your cloud project and tap Edit.
    2. Remove ALL data centers and save.
    3. Tap Edit again, add your data center back and save.
    4. Try again here.
    Still failing? Check that the IoT Core trial has not expired.
    """

    var errorDescription: String? {
        switch self {
        case .api(let code, let message):
            let base = "Tuya: \(message)" + (code.map { " (\($0))" } ?? "")
            guard code == 28841107 else { return base }
            return base + "\n\n" + TuyaError.suspendedDataCenterHelp
        case .badResponse: return "Tuya returned an unexpected response."
        }
    }
}

// MARK: - JSON helpers

/// Any JSON value; Tuya data point values can be bool, number, string or object.
enum JSONValue: Codable, Equatable, Sendable {
    case bool(Bool), int(Int), double(Double), string(String)
    case object([String: JSONValue]), array([JSONValue]), null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int.self) { self = .int(v) }
        else if let v = try? c.decode(Double.self) { self = .double(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([String: JSONValue].self) { self = .object(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .null }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .bool(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }

    var boolValue: Bool? { if case .bool(let v) = self { return v }; return nil }
    var intValue: Int? {
        switch self {
        case .int(let v): return v
        case .double(let v): return Int(exactly: v.rounded())
        default: return nil
        }
    }
    var stringValue: String? { if case .string(let v) = self { return v }; return nil }

    static func hsv(hex: String) -> (h: Int, s: Int, v: Int)? {
        let c = Array(hex)
        guard c.count == 12, c.allSatisfy(\.isHexDigit),
              let h = Int(String(c[0..<4]), radix: 16), let s = Int(String(c[4..<8]), radix: 16),
              let v = Int(String(c[8..<12]), radix: 16) else { return nil }
        return (h, s, v)
    }

    /// Colour data points arrive as an object or JSON string (cloud), or as hex (home network).
    var hsv: (h: Int, s: Int, v: Int)? {
        if case .string(let s) = self, let parsed = Self.hsv(hex: s) { return parsed }
        var dict: [String: JSONValue]?
        if case .object(let o) = self { dict = o }
        if case .string(let s) = self,
           let data = s.data(using: .utf8),
           let parsed = try? JSONDecoder().decode([String: JSONValue].self, from: data) { dict = parsed }
        guard let d = dict, let h = d["h"]?.intValue, let s = d["s"]?.intValue, let v = d["v"]?.intValue else { return nil }
        return (h, s, v)
    }
}

struct TuyaDevice: Codable {
    struct Status: Codable { let code: String; var value: JSONValue }
    let id: String
    let name: String
    let category: String?
    var online: Bool?
    var status: [Status]?
    /// Key for talking to the device directly over the home network.
    var local_key: String?
    var ip: String?

    init(id: String, name: String, category: String? = nil, online: Bool? = nil, status: [Status]? = nil,
         local_key: String? = nil, ip: String? = nil) {
        self.id = id; self.name = name; self.category = category; self.online = online
        self.status = status; self.local_key = local_key; self.ip = ip
    }

    /// A copy whose data points are overwritten by `updates` (codes not mentioned keep their old value).
    func merging(_ updates: [(code: String, value: JSONValue)]) -> TuyaDevice {
        var copy = self
        var list = status ?? []
        for u in updates {
            if let i = list.firstIndex(where: { $0.code == u.code }) { list[i] = Status(code: u.code, value: u.value) }
            else { list.append(Status(code: u.code, value: u.value)) }
        }
        copy.status = list
        return copy
    }
}

enum TuyaValue: Sendable, Equatable {
    case bool(Bool)
    case int(Int)
    case string(String)
    case hsv(h: Int, s: Int, v: Int)
}

struct TuyaCommand: Sendable, Equatable {
    let code: String
    let value: TuyaValue
}

private struct TuyaResponse<T: Decodable>: Decodable {
    let success: Bool
    let result: T?
    let code: Int?
    let msg: String?
}

private struct TuyaToken: Decodable {
    let access_token: String
    let expire_time: Int
}

// MARK: - Client

/// Talks to the Tuya Cloud OpenAPI with the project's Access ID / Secret.
actor TuyaClient {
    let config: TuyaConfig
    private var token: (value: String, expires: Date)?

    init(config: TuyaConfig) {
        self.config = config
    }

    // Signing ---------------------------------------------------------------

    /// sign = HMAC-SHA256(clientID + accessToken + t + stringToSign, secret), upper-case hex,
    /// where stringToSign = METHOD \n SHA256(body) \n (signed headers, none) \n path?query.
    static func sign(clientID: String, accessToken: String, t: String, method: String,
                     body: Data?, pathAndQuery: String, secret: String) -> String {
        let bodyHash = SHA256.hash(data: body ?? Data()).map { String(format: "%02x", $0) }.joined()
        let stringToSign = [method, bodyHash, "", pathAndQuery].joined(separator: "\n")
        let message = clientID + accessToken + t + stringToSign
        let mac = HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: SymmetricKey(data: Data(secret.utf8)))
        return mac.map { String(format: "%02X", $0) }.joined()
    }

    private func accessToken() async throws -> String {
        if let token, token.expires > Date().addingTimeInterval(60) { return token.value }
        let r: TuyaToken = try await call("GET", "/v1.0/token?grant_type=1", authed: false)
        token = (r.access_token, Date().addingTimeInterval(TimeInterval(r.expire_time)))
        return r.access_token
    }

    private func call<T: Decodable>(_ method: String, _ pathAndQuery: String, body: Data? = nil, authed: Bool = true,
                                    retrying: Bool = false) async throws -> T {
        let t = String(Int(Date().timeIntervalSince1970 * 1000))
        let tok = authed ? try await accessToken() : ""
        guard let url = URL(string: config.region.host + pathAndQuery) else { throw TuyaError.badResponse }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = method
        req.httpBody = body
        req.setValue(config.accessID, forHTTPHeaderField: "client_id")
        req.setValue(Self.sign(clientID: config.accessID, accessToken: tok, t: t, method: method, body: body,
                               pathAndQuery: pathAndQuery, secret: config.accessSecret), forHTTPHeaderField: "sign")
        req.setValue("HMAC-SHA256", forHTTPHeaderField: "sign_method")
        req.setValue(t, forHTTPHeaderField: "t")
        if authed { req.setValue(tok, forHTTPHeaderField: "access_token") }
        if body != nil { req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, _) = try await URLSession.shared.data(for: req)
        let r = try JSONDecoder().decode(TuyaResponse<T>.self, from: data)
        guard r.success, let result = r.result else {
            if authed, !retrying, r.code == 1010 {  // the token is no longer valid: get a new one and try again
                token = nil
                return try await call(method, pathAndQuery, body: body, retrying: true)
            }
            throw TuyaError.api(code: r.code, message: r.msg ?? "Request failed")
        }
        return result
    }

    // Devices ---------------------------------------------------------------

    func devices() async throws -> [TuyaDevice] {
        try await call("GET", "/v1.0/users/\(config.uid)/devices")
    }

    /// Data point number of every code, needed to talk to the device locally.
    func dpMap(_ deviceID: String) async throws -> [String: Int] {
        struct Shadow: Decodable {
            struct P: Decodable { let code: String; let dp_id: Int }
            let properties: [P]
        }
        let r: Shadow = try await call("GET", "/v2.0/cloud/thing/\(deviceID)/shadow/properties")
        return Dictionary(r.properties.map { ($0.code, $0.dp_id) }, uniquingKeysWith: { a, _ in a })
    }

    func specification(_ deviceID: String) async throws -> TuyaSpec {
        let r: TuyaSpecResponse = try await call("GET", "/v1.0/devices/\(deviceID)/specifications")
        return TuyaSpec(r)
    }

    func send(_ deviceID: String, _ commands: [TuyaCommand]) async throws {
        do {
            let _: Bool = try await call("POST", "/v1.0/iot-03/devices/\(deviceID)/commands",
                                         body: Self.body(commands, hsvAsString: false))
        } catch TuyaError.api(let code, _) where code == 2008 && commands.contains(where: { if case .hsv = $0.value { return true }; return false }) {
            // Some devices want the colour value as a JSON string instead of an object.
            let _: Bool = try await call("POST", "/v1.0/iot-03/devices/\(deviceID)/commands",
                                         body: Self.body(commands, hsvAsString: true))
        }
    }

    static func body(_ commands: [TuyaCommand], hsvAsString: Bool) -> Data {
        let list: [[String: Any]] = commands.map { c in
            let value: Any
            switch c.value {
            case .bool(let b): value = b
            case .int(let i): value = i
            case .string(let s): value = s
            case .hsv(let h, let s, let v):
                let obj: [String: Int] = ["h": h, "s": s, "v": v]
                if hsvAsString, let d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) {
                    value = String(data: d, encoding: .utf8) ?? ""
                } else { value = obj }
            }
            return ["code": c.code, "value": value]
        }
        return (try? JSONSerialization.data(withJSONObject: ["commands": list], options: [.sortedKeys])) ?? Data()
    }
}
