import Foundation

/// A Smart Life fan, usually the motor of a ceiling fan (its lamp is a light of its own).
struct Fan: Identifiable, Equatable {
    var id: String { "fan:\(deviceID)" }
    var deviceID: String
    var name: String
    var online: Bool
    var isOn: Bool
    /// The device's own names or numbers for its speeds.
    var speeds: [String]
    var speed: String?
    /// "forward" (summer) or "reverse" (winter), if it can turn both ways.
    var direction: String?
    var powerCode: String
    var speedCode: String?
    /// Whether speeds are sent as numbers.
    var numeric: Bool

    var stateText: String { online ? (isOn ? (speed.map { "Speed \(Self.title($0))" } ?? "On") : "Off") : "Offline" }

    static func title(_ speed: String) -> String { Int(speed) == nil ? ClimateLabels.fan(speed) : speed }

    func command(speed: String) -> [TuyaCommand] {
        guard let speedCode else { return [] }
        let value: TuyaValue = numeric ? .int(Int(speed) ?? 1) : .string(speed)
        return [TuyaCommand(code: powerCode, value: .bool(true)), TuyaCommand(code: speedCode, value: value)]
    }
}

extension TuyaDevice {
    private var fanPowerCode: String? {
        let s = values
        let isPlainFan = ["fs", "fskg"].contains(category ?? "")  // on a fan light "switch" may be the lamp
        let candidates = ["fan_switch", "switch_fan"] + (isPlainFan ? ["switch", "switch_1"] : [])
        return candidates.first { s[$0]?.boolValue != nil }
    }

    var isFan: Bool { fanPowerCode != nil && !isClimate }

    func toFan(spec: TuyaSpec?) -> Fan? {
        guard isFan, let power = fanPowerCode else { return nil }
        let s = values
        let code = ["fan_speed", "fan_speed_enum", "fan_speed_percent"].first { s[$0] != nil }
        let raw = code.flatMap { s[$0] }
        let numeric = raw?.intValue != nil
        let speed = raw.flatMap { $0.intValue.map(String.init) ?? $0.stringValue }
        var speeds = spec?.fanOptions ?? []
        if numeric {
            let range = spec?.fanSpeeds ?? (code == "fan_speed_percent" || (raw?.intValue ?? 0) > 6 ? 1...100 : 1...6)
            let low = max(range.lowerBound, 1)
            let count = range.upperBound - low + 1
            // A percentage is offered in five steps.
            speeds = (count <= 12 ? Array(low...range.upperBound) : (1...5).map { range.upperBound * $0 / 5 }).map(String.init)
        } else if speeds.isEmpty, code != nil {
            speeds = ["low", "middle", "high"]
        }
        if let speed, !numeric, !speeds.contains(speed) { speeds.append(speed) }
        return Fan(deviceID: id, name: name, online: online ?? true, isOn: s[power]?.boolValue ?? false,
                   speeds: speeds, speed: speed, direction: s["fan_direction"]?.stringValue,
                   powerCode: power, speedCode: code, numeric: numeric)
    }
}
