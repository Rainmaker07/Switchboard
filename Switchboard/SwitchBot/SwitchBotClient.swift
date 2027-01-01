import Foundation
import CryptoKit

/// A SwitchBot device that measures temperature.
struct Thermometer: Codable, Equatable, Identifiable, Sendable {
    /// The cloud's device id, which for Bluetooth devices is the MAC address without colons.
    let id: String
    var name: String
    var type: String

    /// Where the list and the last values are kept, for the app and its widgets.
    static let listKey = "switchBotThermometers"
    static let statusesKey = "switchBotStatuses"

    var typeName: String {
        switch type {
        case "Meter": return "Meter"
        case "MeterPlus": return "Meter Plus"
        case "WoIOSensor": return "Indoor/Outdoor Meter"
        case "MeterPro": return "Meter Pro"
        case "MeterPro(CO2)": return "Meter Pro CO2"
        default: return type
        }
    }

    /// Hubs report a temperature but keep no history that can be downloaded.
    var storesHistory: Bool { !type.hasPrefix("Hub") }
    var measuresCO2: Bool { type.contains("CO2") }

    static func isThermometer(type: String) -> Bool {
        type.contains("Meter") && !type.contains("Plug") || type == "WoIOSensor" || type == "Hub 2" || type == "Hub 3"
    }
}

/// The latest values the SwitchBot cloud has for a thermometer.
struct SensorStatus: Codable, Equatable, Sendable {
    var temperature: Double?
    var humidity: Double?
    var battery: Int?
    var co2: Int?
    var lightLevel: Int?
    var version: String?
    var date = Date()
}

enum SwitchBotError: LocalizedError {
    case api(String)

    var errorDescription: String? {
        switch self {
        case .api(let message): return "SwitchBot: \(message)"
        }
    }
}

/// SwitchBot Cloud API v1.1. It only reports current values; history comes from Bluetooth.
struct SwitchBotClient: Sendable, Equatable {
    let token: String
    let secret: String

    /// The account connected in this app, if any.
    static var saved: SwitchBotClient? {
        guard let token = Keychain.get(HomeStore.switchBotTokenAccount),
              let secret = Keychain.get(HomeStore.switchBotSecretAccount) else { return nil }
        return SwitchBotClient(token: token, secret: secret)
    }

    static func signature(token: String, secret: String, timestamp: String, nonce: String) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data((token + timestamp + nonce).utf8),
                                                  using: SymmetricKey(data: Data(secret.utf8)))
        return Data(mac).base64EncodedString()
    }

    private struct Envelope<Body: Decodable>: Decodable {
        let statusCode: Int
        let message: String?
        let body: Body?
    }

    private func call<Body: Decodable>(_ path: String, body: Data? = nil, as: Body.Type) async throws -> Body {
        guard let url = URL(string: "https://api.switch-bot.com/v1.1/\(path)") else { throw SwitchBotError.api("Bad device id.") }
        var request = URLRequest(url: url, timeoutInterval: 15)
        let t = String(Int(Date().timeIntervalSince1970 * 1000))
        let nonce = UUID().uuidString
        request.setValue(token, forHTTPHeaderField: "Authorization")
        request.setValue(t, forHTTPHeaderField: "t")
        request.setValue(nonce, forHTTPHeaderField: "nonce")
        request.setValue(Self.signature(token: token, secret: secret, timestamp: t, nonce: nonce), forHTTPHeaderField: "sign")
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json; charset=utf8", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw SwitchBotError.api("The token or secret key was not accepted (or the daily limit of 10,000 requests is used up).") }
        guard status == 200 else { throw SwitchBotError.api("The server answered with error \(status).") }
        let envelope = try JSONDecoder().decode(Envelope<Body>.self, from: data)
        guard envelope.statusCode == 100, let body = envelope.body else {
            throw SwitchBotError.api(envelope.message ?? "Request failed (\(envelope.statusCode)).")
        }
        return body
    }

    /// Everything in the account, including the infrared remotes taught to a hub.
    func devices() async throws -> [SwitchBotDevice] {
        try await call("devices", as: SwitchBotDevice.List.self).all
    }

    func values(_ id: String) async throws -> [String: JSONValue] {
        try await call("devices/\(id)/status", as: [String: JSONValue].self)
    }

    func send(_ id: String, _ command: SwitchBotCommand) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["command": command.name, "parameter": command.parameter, "commandType": "command"])
        _ = try await call("devices/\(id)/commands", body: body, as: JSONValue.self)
    }

    /// Numbers are sometimes sent as text, and versions as either.
    struct StatusBody: Decodable {
        let status: SensorStatus

        private struct Key: CodingKey {
            var stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            func text(_ name: String) -> String? {
                let key = Key(stringValue: name)
                if let s = try? c.decode(String.self, forKey: key) { return s }
                if let i = try? c.decode(Int.self, forKey: key) { return String(i) }
                return (try? c.decode(Double.self, forKey: key)).map { String($0) }
            }
            func number(_ name: String) -> Double? { text(name).flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil } }
            func integer(_ name: String) -> Int? { number(name).flatMap { Int(exactly: $0.rounded()) } }
            status = SensorStatus(temperature: number("temperature"), humidity: number("humidity"),
                                  battery: integer("battery"), co2: integer("CO2"),
                                  lightLevel: integer("lightLevel"), version: text("version"))
        }
    }

    func status(_ id: String) async throws -> SensorStatus {
        try await call("devices/\(id)/status", as: StatusBody.self).status
    }
}
