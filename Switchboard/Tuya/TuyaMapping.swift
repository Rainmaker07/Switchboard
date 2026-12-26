import SwiftUI
import UIKit

/// Converts Tuya devices into the app's light model and builds Tuya commands.
extension TuyaDevice {
    var values: [String: JSONValue] {
        Dictionary((status ?? []).map { ($0.code, $0.value) }, uniquingKeysWith: { a, _ in a })
    }

    /// The data point that switches the light: `switch_led`, or `light` on ceiling fan lights.
    private var lightPowerCode: String? {
        let codes = (status ?? []).filter { $0.value.boolValue != nil }.map(\.code)
        if codes.contains("switch_led") { return "switch_led" }
        if codes.contains("light") { return "light" }
        return nil
    }

    /// Air conditioners often have a display light; that doesn't make them a lamp.
    var isLight: Bool { lightPowerCode != nil && category != "kt" && !isClimate }

    func toLight() -> Light {
        let s = values

        let power = lightPowerCode ?? "switch_led"
        // Old-style `bright_value` / `temp_value` are 25...255 / 0...255 on bulbs, but 10...1000 / 0...1000
        // on ceiling fan lights; a current value above 255 also proves the larger scale.
        let wide = category == "fsd"
        let bCode = s["bright_value_v2"] != nil ? "bright_value_v2" : (s["bright_value"] != nil ? "bright_value" : nil)
        let bRange = bCode == "bright_value" && !wide && (s["bright_value"]?.intValue ?? 0) <= 255 ? 25...255 : 10...1000
        let tCode = s["temp_value_v2"] != nil ? "temp_value_v2" : (s["temp_value"] != nil ? "temp_value" : nil)
        let tRange = tCode == "temp_value" && !wide && (s["temp_value"]?.intValue ?? 0) <= 255 ? 0...255 : 0...1000
        let hasColor = s["colour_data_v2"] != nil
        let mode = s["work_mode"]?.stringValue
        let isWhite = mode == "white" || (mode == nil && !hasColor)

        let info = TuyaInfo(deviceID: id, brightnessCode: bCode, brightnessRange: bRange,
                            temperatureCode: tCode, temperatureRange: tRange, hasColor: hasColor,
                            powerCode: power, hasWorkMode: s["work_mode"] != nil,
                            countdownCode: s["countdown"]?.intValue != nil ? "countdown" : nil)

        var brightness = 100.0
        if hasColor, !isWhite, let hsv = s["colour_data_v2"]?.hsv {
            brightness = min(max(Double(hsv.v) / 10, 1), 100)
        } else if let bCode, let raw = s[bCode]?.intValue {
            brightness = TuyaMapping.percent(raw, in: bRange)
        }

        var xy: XY?
        if hasColor {
            if let hsv = s["colour_data_v2"]?.hsv {
                let ui = UIColor(hue: CGFloat(hsv.h) / 360, saturation: CGFloat(hsv.s) / 1000, brightness: 1, alpha: 1)
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                ui.getRed(&r, green: &g, blue: &b, alpha: &a)
                xy = ColorMath.rgbToXY(r: Double(r), g: Double(g), b: Double(b))
            } else {
                xy = XY(x: 0.3127, y: 0.3290)
            }
        }

        var mirek: Int?
        if let tCode, let raw = s[tCode]?.intValue {
            let f = Double(raw - tRange.lowerBound) / Double(tRange.upperBound - tRange.lowerBound)
            mirek = Int((500 - min(max(f, 0), 1) * 347).rounded())  // Tuya 0 = warm, max = cold
        }

        return Light(id: "tuya:\(id)", name: name, isOn: s[power]?.boolValue ?? false,
                        brightness: brightness, xy: xy, mirek: mirek, isWhiteMode: isWhite,
                        source: .tuya, tuya: info, online: online ?? true,
                        dimmable: bCode != nil || hasColor)
    }

    // Plugs and switches ----------------------------------------------------

    /// The on/off data points of a plug, power strip or wall switch ("switch_1", "switch_2", ...).
    private var switchCodes: [String] {
        guard ["cz", "pc", "kg", "tdq", "dlq"].contains(category ?? ""), !isLight, !isClimate else { return [] }
        let codes = (status ?? []).filter { $0.value.boolValue != nil }.map(\.code)
        let numbered = codes.filter { $0.hasPrefix("switch_") && Int($0.dropFirst(7)) != nil }.sorted()
        return numbered.isEmpty ? codes.filter { $0 == "switch" } : numbered
    }

    var isPlug: Bool { !switchCodes.isEmpty }

    /// One switchable entry per socket. Wall switches count as lamps, because that is what they usually control.
    func toPlugs() -> [Light] {
        let s = values, codes = switchCodes
        return codes.map { code in
            let number = code.split(separator: "_").last.map(String.init) ?? "1"
            let countdown = code == "switch" ? "countdown" : "countdown_\(number)"
            let info = TuyaInfo(deviceID: id, brightnessRange: 10...1000, temperatureRange: 0...1000, hasColor: false,
                                powerCode: code, hasWorkMode: false,
                                countdownCode: s[countdown]?.intValue != nil ? countdown : nil)
            return Light(id: codes.count == 1 ? "tuya:\(id)" : "tuya:\(id):\(code)",
                         name: codes.count == 1 ? name : "\(name) \(number)",
                         isOn: s[code]?.boolValue ?? false, brightness: 100,
                         source: .tuya, tuya: info, online: online ?? true, dimmable: false,
                         kind: ["kg", "tdq"].contains(category ?? "") ? .lamp : .plug)
        }
    }

    /// Every light and socket of this device.
    var lights: [Light] { isLight ? [toLight()] : toPlugs() }
}

enum TuyaMapping {
    /// Raw data point value -> 1...100 percent.
    static func percent(_ raw: Int, in range: ClosedRange<Int>) -> Double {
        let f = Double(raw - range.lowerBound) / Double(range.upperBound - range.lowerBound)
        return min(max(f, 0), 1) * 99 + 1
    }

    /// 1...100 percent -> raw data point value.
    static func raw(_ percent: Double, in range: ClosedRange<Int>) -> Int {
        let f = (min(max(percent, 1), 100) - 1) / 99
        return range.lowerBound + Int((f * Double(range.upperBound - range.lowerBound)).rounded())
    }
}

enum TuyaCommands {
    static func power(_ light: Light, on: Bool) -> [TuyaCommand] {
        [TuyaCommand(code: light.tuya?.powerCode ?? "switch_led", value: .bool(on))]
    }

    private static func powerOn(_ light: Light) -> TuyaCommand {
        TuyaCommand(code: light.tuya?.powerCode ?? "switch_led", value: .bool(true))
    }

    private static func mode(_ light: Light, _ name: String) -> [TuyaCommand] {
        (light.tuya?.hasWorkMode ?? true) ? [TuyaCommand(code: "work_mode", value: .string(name))] : []
    }

    static func brightness(_ light: Light, percent: Double) -> [TuyaCommand] {
        guard let info = light.tuya else { return [] }
        if info.hasColor, !light.isWhiteMode {
            let hs = ColorMath.hueSat(of: light.color)
            return [powerOn(light),
                    TuyaCommand(code: "colour_data_v2", value: .hsv(h: Int((hs.hue * 360).rounded()) % 360,
                                                                    s: Int((hs.sat * 1000).rounded()),
                                                                    v: max(10, Int((percent * 10).rounded()))))]
        }
        guard let code = info.brightnessCode else { return [] }
        return [powerOn(light),
                TuyaCommand(code: code, value: .int(TuyaMapping.raw(percent, in: info.brightnessRange)))]
    }

    static func color(_ light: Light, color: Color) -> [TuyaCommand] {
        let hs = ColorMath.hueSat(of: color)
        return [powerOn(light)] + mode(light, "colour") +
            [TuyaCommand(code: "colour_data_v2", value: .hsv(h: Int((hs.hue * 360).rounded()) % 360,
                                                             s: Int((hs.sat * 1000).rounded()),
                                                             v: max(10, Int((light.brightness * 10).rounded()))))]
    }

    static func temperature(_ light: Light, mirek: Int) -> [TuyaCommand] {
        guard let info = light.tuya, let code = info.temperatureCode else { return [] }
        let f = (500 - Double(min(max(mirek, 153), 500))) / 347
        let raw = info.temperatureRange.lowerBound + Int((f * Double(info.temperatureRange.upperBound - info.temperatureRange.lowerBound)).rounded())
        return [powerOn(light)] + mode(light, "white") + [TuyaCommand(code: code, value: .int(raw))]
    }
}
