import SwiftUI
import UIKit

/// Converts Tuya devices into the app's light model and builds Tuya commands.
extension TuyaDevice {
    var isLight: Bool { (status ?? []).contains { $0.code == "switch_led" } }

    func toLight() -> HueLight {
        let s = Dictionary((status ?? []).map { ($0.code, $0.value) }, uniquingKeysWith: { a, _ in a })

        let bCode = s["bright_value_v2"] != nil ? "bright_value_v2" : (s["bright_value"] != nil ? "bright_value" : nil)
        let bRange = bCode == "bright_value" ? 25...255 : 10...1000
        let tCode = s["temp_value_v2"] != nil ? "temp_value_v2" : (s["temp_value"] != nil ? "temp_value" : nil)
        let tRange = tCode == "temp_value" ? 0...255 : 0...1000
        let hasColor = s["colour_data_v2"] != nil
        let mode = s["work_mode"]?.stringValue
        let isWhite = mode == "white" || (mode == nil && !hasColor)

        let info = TuyaInfo(deviceID: id, brightnessCode: bCode, brightnessRange: bRange,
                            temperatureCode: tCode, temperatureRange: tRange, hasColor: hasColor)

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

        return HueLight(id: "tuya:\(id)", name: name, isOn: s["switch_led"]?.boolValue ?? false,
                        brightness: brightness, xy: xy, mirek: mirek, isWhiteMode: isWhite,
                        source: .tuya, tuya: info)
    }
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
    static func power(_ on: Bool) -> [TuyaCommand] {
        [TuyaCommand(code: "switch_led", value: .bool(on))]
    }

    static func brightness(_ light: HueLight, percent: Double) -> [TuyaCommand] {
        guard let info = light.tuya else { return [] }
        if info.hasColor, !light.isWhiteMode {
            let hs = ColorMath.hueSat(of: light.color)
            return [TuyaCommand(code: "switch_led", value: .bool(true)),
                    TuyaCommand(code: "colour_data_v2", value: .hsv(h: Int((hs.hue * 360).rounded()) % 360,
                                                                    s: Int((hs.sat * 1000).rounded()),
                                                                    v: max(10, Int((percent * 10).rounded()))))]
        }
        guard let code = info.brightnessCode else { return [] }
        return [TuyaCommand(code: "switch_led", value: .bool(true)),
                TuyaCommand(code: code, value: .int(TuyaMapping.raw(percent, in: info.brightnessRange)))]
    }

    static func color(_ light: HueLight, color: Color) -> [TuyaCommand] {
        let hs = ColorMath.hueSat(of: color)
        return [TuyaCommand(code: "switch_led", value: .bool(true)),
                TuyaCommand(code: "work_mode", value: .string("colour")),
                TuyaCommand(code: "colour_data_v2", value: .hsv(h: Int((hs.hue * 360).rounded()) % 360,
                                                                s: Int((hs.sat * 1000).rounded()),
                                                                v: max(10, Int((light.brightness * 10).rounded()))))]
    }

    static func temperature(_ light: HueLight, mirek: Int) -> [TuyaCommand] {
        guard let info = light.tuya, let code = info.temperatureCode else { return [] }
        let f = (500 - Double(min(max(mirek, 153), 500))) / 347
        let raw = info.temperatureRange.lowerBound + Int((f * Double(info.temperatureRange.upperBound - info.temperatureRange.lowerBound)).rounded())
        return [TuyaCommand(code: "switch_led", value: .bool(true)),
                TuyaCommand(code: "work_mode", value: .string("white")),
                TuyaCommand(code: code, value: .int(raw))]
    }
}
