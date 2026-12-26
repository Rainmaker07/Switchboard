import SwiftUI
import UIKit

/// Conversions between Hue's CIE xy / mirek values and SwiftUI colors.
enum ColorMath {
    private static func gammaExpand(_ v: Double) -> Double {
        v > 0.04045 ? pow((v + 0.055) / 1.055, 2.4) : v / 12.92
    }

    private static func gammaCompress(_ v: Double) -> Double {
        v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
    }

    static func rgbToXY(r: Double, g: Double, b: Double) -> XY {
        let lr = gammaExpand(r), lg = gammaExpand(g), lb = gammaExpand(b)
        let X = lr * 0.664511 + lg * 0.154324 + lb * 0.162028
        let Y = lr * 0.283881 + lg * 0.668433 + lb * 0.047685
        let Z = lr * 0.000088 + lg * 0.072310 + lb * 0.986039
        let sum = X + Y + Z
        guard sum > 0 else { return XY(x: 0.3127, y: 0.3290) }
        return XY(x: X / sum, y: Y / sum)
    }

    static func xyToRGB(x: Double, y: Double) -> (r: Double, g: Double, b: Double) {
        let yy = max(y, 0.0001)
        let Y = 1.0
        let X = (Y / yy) * x
        let Z = (Y / yy) * (1 - x - yy)
        var r = X * 1.656492 - Y * 0.354851 - Z * 0.255038
        var g = -X * 0.707196 + Y * 1.655397 + Z * 0.036152
        var b = X * 0.051713 - Y * 0.121364 + Z * 1.011530
        r = max(r, 0); g = max(g, 0); b = max(b, 0)
        let m = max(r, max(g, b))
        if m > 1 { r /= m; g /= m; b /= m }
        return (min(gammaCompress(r), 1), min(gammaCompress(g), 1), min(gammaCompress(b), 1))
    }

    static func xyToColor(x: Double, y: Double) -> Color {
        let c = xyToRGB(x: x, y: y)
        return Color(red: c.r, green: c.g, blue: c.b)
    }

    static func xy(for color: Color) -> XY {
        let ui = UIColor(color)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        return rgbToXY(r: Double(r), g: Double(g), b: Double(b))
    }

    /// Approximate display color for a color temperature in mirek (153 cold … 500 warm).
    static func mirekToColor(_ mirek: Int) -> Color {
        let kelvin = min(max(1_000_000.0 / Double(max(mirek, 1)), 1500), 9000)
        let t = kelvin / 100
        let r: Double
        let g: Double
        if t <= 66 {
            r = 255
            g = 99.4708025861 * log(t) - 161.1195681661
        } else {
            r = 329.698727446 * pow(t - 60, -0.1332047592)
            g = 288.1221695283 * pow(t - 60, -0.0755148492)
        }
        let b: Double
        if t >= 66 { b = 255 } else if t <= 19 { b = 0 } else { b = 138.5177312231 * log(t - 10) - 305.0447927307 }
        func clamp(_ v: Double) -> Double { min(max(v, 0), 255) / 255 }
        return Color(red: clamp(r), green: clamp(g), blue: clamp(b))
    }

    /// A saturated, mid-dark version of a light color that keeps white text readable on glass.
    static func glassTint(for color: Color) -> Color {
        let ui = UIColor(color)
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        // Next to no color: the hue of a cool white is noise, so it gets a neutral card.
        if s < 0.15 { return Color(hue: 0.6, saturation: 0.16, brightness: 0.68) }
        return Color(hue: Double(h), saturation: Double(min(max(s, 0.55), 0.9)), brightness: 0.78)
    }

    static func hueSat(of color: Color) -> (hue: Double, sat: Double) {
        let ui = UIColor(color)
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return (Double(h), Double(s))
    }
}
