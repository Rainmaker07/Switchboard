import SwiftUI

struct XY: Equatable, Codable, Hashable {
    var x: Double
    var y: Double
}

enum LightSource: String, Codable {
    case hue, tuya, switchBot

    /// Shown as a small tag next to the name. Hue lights are the rule, so they have none.
    var badge: String? {
        switch self {
        case .hue: return nil
        case .tuya: return "Smart Life"
        case .switchBot: return "SwitchBot"
        }
    }
}

/// What a Tuya light can do, read from its data points.
struct TuyaInfo: Equatable, Codable {
    var deviceID: String
    var brightnessCode: String?
    var brightnessRange: ClosedRange<Int>
    var temperatureCode: String?
    var temperatureRange: ClosedRange<Int>
    var hasColor: Bool
    /// The on/off data point: `switch_led` for most lights, `light` for ceiling fan lights, `switch_1` for plugs.
    var powerCode: String = "switch_led"
    /// Whether the device has a `work_mode` data point (white / colour). Fan lights don't.
    var hasWorkMode: Bool = true
    /// Seconds until the device switches itself over, if it has such a timer.
    var countdownCode: String?
}

/// A light, or a smart plug, which is switched the same way.
struct Light: Identifiable, Equatable, Codable {
    enum Kind: String, Codable { case lamp, plug }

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
    /// False for smart plugs and other things that only switch on and off.
    var dimmable: Bool = true
    /// Plugs may power anything, so switching a room or the whole home leaves them alone.
    var kind: Kind = .lamp
    /// The color temperatures this lamp can really show.
    var mirekRange: ClosedRange<Int> = 153...500
    /// The light's address in the bridge's older API ("/lights/3"), which is needed for timers.
    var bridgePath: String?

    var supportsColor: Bool { xy != nil }
    var supportsTemperature: Bool { mirek != nil }
    var symbol: String { kind == .plug ? "powerplug.fill" : "lightbulb.fill" }

    var color: Color {
        if isWhiteMode, let mirek { return ColorMath.mirekToColor(mirek) }
        if let xy { return ColorMath.xyToColor(x: xy.x, y: xy.y) }
        if let mirek { return ColorMath.mirekToColor(mirek) }
        return Color(red: 1.0, green: 0.86, blue: 0.62)
    }

    var stateText: String {
        guard online else { return "Offline" }
        guard isOn else { return "Off" }
        return dimmable ? "\(Int(brightness.rounded()))%" : "On"
    }
}

/// How a scene sets one light.
struct SceneLightState: Equatable, Codable {
    var isOn: Bool?
    var brightness: Double?
    var xy: XY?
    var mirek: Int?

    /// The same as changes to that light, so that the app can show them before the bridge confirms.
    var changes: [LightChange] {
        if isOn == false { return [.power(false)] }
        var changes: [LightChange] = isOn == true ? [.power(true)] : []
        if let brightness { changes.append(.brightness(brightness)) }
        if let xy { changes.append(.color(xy)) } else if let mirek { changes.append(.temperature(mirek)) }
        return changes
    }
}

/// A scene stored on the Hue Bridge.
struct HueScene: Identifiable, Equatable, Codable {
    let id: String
    var name: String
    var isActive = false
    /// What the scene sets, by light id. Nil if the bridge didn't say.
    var states: [String: SceneLightState]?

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

struct Room: Identifiable, Equatable, Codable {
    enum Kind: String, Codable {
        /// A room or a zone set up on the Hue Bridge. A zone's lights also belong to a room.
        case hue, zone
        /// Made in this app.
        case custom
        /// Collects the lights of one service that haven't been put in a room.
        case unsorted
    }

    let id: String
    var name: String
    var archetype: String
    var groupedLightID: String?
    var lights: [Light]
    var scenes: [HueScene]
    var kind: Kind = .hue
    /// The room's address in the bridge's older API ("/groups/1"), which is needed for timers.
    var bridgePath: String?

    var lamps: [Light] { lights.filter { $0.kind == .lamp } }
    var hasHuePlug: Bool { lights.contains { $0.source == .hue && $0.kind == .plug } }
    var isOn: Bool { lights.contains { $0.isOn && $0.kind == .lamp } }
    var litCount: Int { lights.filter { $0.isOn && $0.kind == .lamp }.count }

    /// Average brightness of the lamps that are on (0 when everything is off).
    var brightness: Double {
        guard isOn else { return 0 }
        let dimmed = lamps.filter { $0.isOn && $0.dimmable }
        return dimmed.isEmpty ? 100 : dimmed.map(\.brightness).reduce(0, +) / Double(dimmed.count)
    }

    var tint: Color {
        let lit = lamps.first(where: \.isOn) ?? lamps.first
        return ColorMath.glassTint(for: lit?.color ?? .orange)
    }

    var symbol: String { Self.symbol(for: archetype) }

    static func symbol(for archetype: String) -> String {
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

    /// The kinds of room offered when making one.
    static let archetypes: [(id: String, title: String)] = [
        ("living_room", "Living room"), ("bedroom", "Bedroom"), ("kitchen", "Kitchen"), ("office", "Office"),
        ("hallway", "Hallway"), ("bathroom", "Bathroom"), ("garden", "Outdoors"), ("other", "Other"),
    ]
}
