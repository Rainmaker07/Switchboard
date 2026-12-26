import Foundation

/// A Tuya air conditioner (category `kt`) or similar heating / cooling device.
struct ClimateDevice: Identifiable, Equatable {
    struct Codes: Equatable {
        var power: String
        var mode: String?
        var target: String
        var current: String?
        var fan: String?
        /// The AC's own off timer, such as "countdown_set", and its choices ("cancel", "1h", "2h", ...).
        var countdown: String?
        var countdownOptions: [String] = []
    }

    var id: String { "tuya:\(deviceID)" }
    var deviceID: String
    var name: String
    var online: Bool
    var isOn: Bool
    var mode: String?
    var modes: [String]
    var target: Double
    var current: Double?
    var minTemp: Double
    var maxTemp: Double
    var step: Double
    var scale: Int
    var fan: String?
    var fans: [String]
    var codes: Codes
}

/// What a device says it supports (from Tuya's `specifications` call).
struct TuyaSpec: Codable, Equatable {
    var modes: [String]?
    var fans: [String]?
    var targetMin: Double?
    var targetMax: Double?
    var targetStep: Double?
    var targetScale: Int?
    var currentScale: Int?
    var countdownOptions: [String]?
    var fanSpeeds: ClosedRange<Int>?
    var fanOptions: [String]?
}

struct TuyaSpecResponse: Decodable {
    struct Fn: Decodable { let code: String; let values: JSONValue? }
    let functions: [Fn]?
    let status: [Fn]?
}

extension TuyaSpec {
    init(_ r: TuyaSpecResponse) {
        self.init()
        let all = (r.functions ?? []) + (r.status ?? [])
        func values(_ code: String) -> [String: JSONValue]? {
            guard let v = all.first(where: { $0.code == code })?.values else { return nil }
            switch v {
            case .object(let o): return o
            case .string(let s):
                return (try? JSONDecoder().decode([String: JSONValue].self, from: Data(s.utf8)))
            default: return nil
            }
        }
        func range(_ code: String) -> [String]? {
            guard case .array(let a)? = values(code)?["range"] else { return nil }
            let list = a.compactMap(\.stringValue)
            return list.isEmpty ? nil : list
        }
        modes = range("mode")
        fans = range("fan_speed_enum") ?? range("windspeed")
        if let t = values("temp_set") {
            targetMin = t["min"]?.intValue.map(Double.init)
            targetMax = t["max"]?.intValue.map(Double.init)
            targetStep = t["step"]?.intValue.map(Double.init)
            targetScale = t["scale"]?.intValue
        }
        currentScale = values("temp_current")?["scale"]?.intValue
        countdownOptions = range("countdown_set") ?? range("countdown")
        fanOptions = range("fan_speed") ?? range("fan_speed_enum")
        if let f = values("fan_speed") ?? values("fan_speed_percent"),
           let low = f["min"]?.intValue, let high = f["max"]?.intValue, low < high { fanSpeeds = low...high }
    }
}

extension TuyaDevice {
    private var climatePowerCode: String? {
        let s = values
        return ["switch", "power"].first { s[$0]?.boolValue != nil }
    }

    /// Air conditioners report a `temp_set` target temperature and an on/off switch.
    var isClimate: Bool { values["temp_set"]?.intValue != nil && climatePowerCode != nil }

    func toClimate(spec: TuyaSpec?) -> ClimateDevice? {
        let s = values
        guard let powerCode = climatePowerCode, let rawTarget = s["temp_set"]?.intValue else { return nil }
        // Without the specification, a reading above any sensible temperature means tenths of a degree.
        let scale = spec?.targetScale ?? (rawTarget > 95 ? 1 : 0)
        let divisor = pow(10.0, Double(scale))
        let fanCode = s["fan_speed_enum"] != nil ? "fan_speed_enum" : (s["windspeed"] != nil ? "windspeed" : nil)
        let mode = s["mode"]?.stringValue
        let fan = fanCode.flatMap { s[$0] }.flatMap { $0.stringValue ?? $0.intValue.map(String.init) }
        var modes = spec?.modes ?? ["auto", "cold", "hot", "wet", "wind"]
        if let mode, !modes.contains(mode) { modes.append(mode) }
        var fans = spec?.fans ?? ["low", "mid", "high", "auto"]
        if let fan, !fans.contains(fan) { fans.append(fan) }
        let current = s["temp_current"]?.intValue.map { Double($0) / pow(10.0, Double(spec?.currentScale ?? ($0 > 95 ? 1 : 0))) }
        return ClimateDevice(
            deviceID: id, name: name, online: online ?? true,
            isOn: s[powerCode]?.boolValue ?? false,
            mode: mode, modes: modes,
            target: Double(rawTarget) / divisor, current: current,
            minTemp: spec?.targetMin.map { $0 / divisor } ?? 16, maxTemp: spec?.targetMax.map { $0 / divisor } ?? 32,
            step: max(spec?.targetStep.map { $0 / divisor } ?? 1, 0.5),
            scale: scale,
            fan: fan, fans: fans,
            codes: .init(power: powerCode, mode: s["mode"] != nil ? "mode" : nil, target: "temp_set",
                         current: s["temp_current"] != nil ? "temp_current" : nil, fan: fanCode,
                         countdown: ["countdown_set", "countdown"].first { s[$0] != nil },
                         countdownOptions: spec?.countdownOptions ?? []))
    }
}

enum ClimateCommands {
    static func power(_ d: ClimateDevice, on: Bool) -> [TuyaCommand] {
        [TuyaCommand(code: d.codes.power, value: .bool(on))]
    }

    static func target(_ d: ClimateDevice, temp: Double) -> [TuyaCommand] {
        [TuyaCommand(code: d.codes.target, value: .int(Int((temp * pow(10.0, Double(d.scale))).rounded())))]
    }

    static func mode(_ d: ClimateDevice, mode: String) -> [TuyaCommand] {
        guard let code = d.codes.mode else { return [] }
        return [TuyaCommand(code: code, value: .string(mode))]
    }

    static func fan(_ d: ClimateDevice, speed: String) -> [TuyaCommand] {
        guard let code = d.codes.fan else { return [] }
        return [TuyaCommand(code: code, value: .string(speed))]
    }

    /// Sets the AC's own off timer, or nothing if it has none that can do this.
    static func countdown(_ d: ClimateDevice, seconds: Int) -> [TuyaCommand] {
        guard let code = d.codes.countdown else { return [] }
        if d.codes.countdownOptions.isEmpty { return [] }
        if seconds == 0 {
            let cancel = d.codes.countdownOptions.first { ["cancel", "off", "0", "0h"].contains($0.lowercased()) }
            return cancel.map { [TuyaCommand(code: code, value: .string($0))] } ?? []
        }
        guard seconds % 3600 == 0 else { return [] }
        let hours = seconds / 3600
        let choice = d.codes.countdownOptions.first { ["\(hours)", "\(hours)h", "\(hours)hour"].contains($0.lowercased()) }
        return choice.map { [TuyaCommand(code: code, value: .string($0))] } ?? []
    }
}

/// Friendly names for Tuya's raw mode and fan-speed values.
enum ClimateLabels {
    static func mode(_ raw: String) -> String {
        switch raw.lowercased() {
        case "cold", "cool": return "Cool"
        case "hot", "heat": return "Heat"
        case "wet", "dehumidify", "dry": return "Dry"
        case "wind", "fan": return "Fan"
        case "auto": return "Auto"
        case "eco": return "Eco"
        default: return raw.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    static func fan(_ raw: String) -> String {
        switch raw.lowercased() {
        case "low": return "Low"
        case "mid": return "Medium"
        case "high": return "High"
        case "auto": return "Auto"
        case "strong", "turbo": return "Turbo"
        default: return raw.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}
