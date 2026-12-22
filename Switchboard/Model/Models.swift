import SwiftUI

struct XY: Equatable {
    var x: Double
    var y: Double
}

enum LightSource: String, Equatable {
    case hue, tuya
}

/// What a Tuya light can do, read from its data points.
struct TuyaInfo: Equatable {
    var deviceID: String
    var brightnessCode: String?
    var brightnessRange: ClosedRange<Int>
    var temperatureCode: String?
    var temperatureRange: ClosedRange<Int>
    var hasColor: Bool
    /// The on/off data point: `switch_led` for most lights, `light` for ceiling fan lights.
    var powerCode: String = "switch_led"
    /// Whether the device has a `work_mode` data point (white / colour). Fan lights don't.
    var hasWorkMode: Bool = true
}

struct HueLight: Identifiable, Equatable {
    let id: String
    var name: String
    var isOn: Bool
    /// 0...100
    var brightness: Double
    var xy: XY?
    var mirek: Int?
    /// True when the light is currently in color-temperature (white) mode.
    var isWhiteMode: Bool = false
    var source: LightSource = .hue
    var tuya: TuyaInfo?
    /// False when the bridge or cloud says it can't be reached (e.g. switched off at the wall).
    var online: Bool = true
    var supportsColor: Bool { xy != nil }
    var supportsTemperature: Bool { mirek != nil }

    var color: Color {
        if isWhiteMode, let mirek { return ColorMath.mirekToColor(mirek) }
        if let xy { return ColorMath.xyToColor(x: xy.x, y: xy.y) }
        if let mirek { return ColorMath.mirekToColor(mirek) }
        return Color(red: 1.0, green: 0.86, blue: 0.62)
    }
}

struct HueScene: Identifiable, Equatable {
    let id: String
    var name: String

    var symbol: String {
        switch name.lowercased() {
        case let n where n.contains("relax"): return "cup.and.saucer.fill"
        case let n where n.contains("read"): return "book.fill"
        case let n where n.contains("night"): return "moon.stars.fill"
        case let n where n.contains("energ"): return "sun.max.fill"
        case let n where n.contains("concentr"): return "scope"
        case let n where n.contains("bright"): return "lightbulb.max.fill"
        default: return "sparkles"
        }
    }

    var gradient: [Color] {
        switch name.lowercased() {
        case let n where n.contains("relax"): return [Color(red: 0.94, green: 0.70, blue: 0.31), Color(red: 0.97, green: 0.85, blue: 0.47)]
        case let n where n.contains("read"): return [Color(red: 0.96, green: 0.87, blue: 0.60), Color(red: 0.89, green: 0.72, blue: 0.40)]
        case let n where n.contains("night"): return [Color(red: 0.82, green: 0.34, blue: 0.12), Color(red: 0.48, green: 0.20, blue: 0.15)]
        case let n where n.contains("energ"): return [Color(red: 0.49, green: 0.75, blue: 0.87), Color(red: 0.31, green: 0.56, blue: 0.78)]
        default: return [Color(red: 0.55, green: 0.42, blue: 0.90), Color(red: 0.35, green: 0.30, blue: 0.70)]
        }
    }
}

struct HueRoom: Identifiable, Equatable {
    let id: String
    var name: String
    var archetype: String
    var groupedLightID: String?
    var lights: [HueLight]
    var scenes: [HueScene]

    var isOn: Bool { lights.contains { $0.isOn } }
    var hasHueLights: Bool { lights.contains { $0.source == .hue } }
    var litCount: Int { lights.filter(\.isOn).count }

    /// Average brightness of the lights that are on (0 when everything is off).
    var brightness: Double {
        let lit = lights.filter(\.isOn)
        guard !lit.isEmpty else { return 0 }
        return lit.map(\.brightness).reduce(0, +) / Double(lit.count)
    }

    var tint: Color {
        let lit = lights.first(where: \.isOn) ?? lights.first
        return ColorMath.glassTint(for: lit?.color ?? .orange)
    }

    var statusText: String {
        if lights.isEmpty { return "No lights" }
        return isOn ? "\(litCount) of \(lights.count) on" : "Off"
    }

    var symbol: String {
        switch archetype {
        case "living_room", "lounge": return "sofa.fill"
        case "bedroom", "master_bedroom", "kids_bedroom", "guest_room": return "bed.double.fill"
        case "kitchen", "dining": return "fork.knife"
        case "office", "computer", "home_office": return "desktopcomputer"
        case "hallway", "corridor", "landing", "front_door": return "door.left.hand.open"
        case "bathroom", "toilet": return "shower.fill"
        case "garden", "terrace", "balcony": return "leaf.fill"
        default: return "lightbulb.fill"
        }
    }
}
