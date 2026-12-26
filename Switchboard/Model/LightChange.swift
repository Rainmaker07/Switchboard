import SwiftUI

/// One thing to change about a light, and how each brand wants to be told.
enum LightChange: Equatable {
    case power(Bool)
    /// 1...100. Also switches the light on, as do color and temperature.
    case brightness(Double)
    case color(XY)
    /// In mirek.
    case temperature(Int)

    func apply(to light: inout Light) {
        switch self {
        case .power(let on):
            light.isOn = on
        case .brightness(let value):
            light.isOn = true
            if light.dimmable { light.brightness = min(max(value, 1), 100) }
        case .color(let xy):
            guard light.supportsColor else { return }
            light.isOn = true
            light.xy = xy
            light.isWhiteMode = false
        case .temperature(let mirek):
            guard light.supportsTemperature else { return }
            light.isOn = true
            light.mirek = min(max(mirek, light.mirekRange.lowerBound), light.mirekRange.upperBound)
            light.isWhiteMode = true
        }
    }

    /// `light` is the light with this change already applied.
    func hueBody(_ light: Light) -> [String: Any] {
        switch self {
        case .power(let on): return ["on": ["on": on]]
        case .brightness:
            return light.dimmable ? ["on": ["on": true], "dimming": ["brightness": light.brightness]] : ["on": ["on": true]]
        case .color(let xy):
            return light.supportsColor ? ["on": ["on": true], "color": ["xy": ["x": xy.x, "y": xy.y]]] : [:]
        case .temperature:
            return light.mirek.map { ["on": ["on": true], "color_temperature": ["mirek": $0]] } ?? [:]
        }
    }

    func tuyaCommands(_ light: Light) -> [TuyaCommand] {
        switch self {
        case .power(let on): return TuyaCommands.power(light, on: on)
        case .brightness:
            return light.dimmable ? TuyaCommands.brightness(light, percent: light.brightness) : TuyaCommands.power(light, on: true)
        case .color(let xy):
            return light.supportsColor ? TuyaCommands.color(light, color: ColorMath.xyToColor(x: xy.x, y: xy.y)) : []
        case .temperature: return light.mirek.map { TuyaCommands.temperature(light, mirek: $0) } ?? []
        }
    }

    func switchBotCommands(_ light: Light) -> [SwitchBotCommand] {
        switch self {
        case .power(let on): return [SwitchBotCommand(on ? "turnOn" : "turnOff")]
        case .brightness:
            return light.dimmable ? [SwitchBotCommand("setBrightness", "\(Int(light.brightness.rounded()))")] : [SwitchBotCommand("turnOn")]
        case .color(let xy):
            guard light.supportsColor else { return [] }
            let c = ColorMath.xyToRGB(x: xy.x, y: xy.y)
            let parts = [c.r, c.g, c.b].map { String(Int(($0 * 255).rounded())) }
            return [SwitchBotCommand("setColor", parts.joined(separator: ":"))]
        case .temperature:
            return light.mirek.map { [SwitchBotCommand("setColorTemperature", "\(min(max(1_000_000 / $0, 2700), 6500))")] } ?? []
        }
    }

    /// Joins two Hue requests for one light. The newer one wins, and a light shows either a color or a white.
    static func merge(_ old: [String: Any], _ new: [String: Any]) -> [String: Any] {
        var result = old
        if new["color"] != nil { result["color_temperature"] = nil }
        if new["color_temperature"] != nil { result["color"] = nil }
        return result.merging(new) { _, b in b }
    }

    /// Joins two lists of Tuya commands for one device. The newer value of a data point wins.
    static func merge(_ old: [TuyaCommand], _ new: [TuyaCommand]) -> [TuyaCommand] {
        let codes = Set(new.map(\.code))
        return old.filter { !codes.contains($0.code) } + new
    }

    /// Brightness of a light when its room goes from `old` to `new` on average. The lamps keep their
    /// differences: dimming scales them down together, brightening closes the gap to full.
    static func scaled(_ value: Double, from old: Double, to new: Double) -> Double {
        let result = new <= old ? value * new / max(old, 1) : value + (100 - value) * (new - old) / max(100 - old, 1)
        return min(max(result, 1), 100)
    }
}
