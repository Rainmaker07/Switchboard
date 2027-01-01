import Foundation

/// A light's look, as remembered by a scene.
struct LightState: Codable, Equatable {
    var isOn: Bool
    var brightness: Double
    var xy: XY?
    var mirek: Int?

    init(_ light: Light) {
        isOn = light.isOn
        brightness = light.brightness
        if light.isWhiteMode || !light.supportsColor { mirek = light.mirek } else { xy = light.xy }
    }

    /// The changes that bring a light into this state.
    var changes: [LightChange] {
        guard isOn else { return [.power(false)] }
        var list: [LightChange] = [.power(true)]
        if let xy { list.append(.color(xy)) } else if let mirek { list.append(.temperature(mirek)) }
        return list + [.brightness(brightness)]
    }
}

struct ClimateState: Codable, Equatable {
    var isOn: Bool
    var target: Double
    var mode: String?
    var fan: String?
}

/// A scene made in this app. It can hold lights and air conditioners of every brand.
struct CustomScene: Codable, Equatable, Identifiable {
    var id = UUID().uuidString
    var name: String
    var symbol: String
    var lights: [String: LightState] = [:]
    var climate: [String: ClimateState] = [:]

    static let symbols = ["sparkles", "moon.stars.fill", "sun.max.fill", "film.fill", "book.fill", "fork.knife",
                          "party.popper.fill", "bed.double.fill", "figure.walk", "snowflake"]
}

/// How the user has arranged their home in this app. Nothing in here is known to the bridge or the clouds.
struct HomeLayout: Codable, Equatable {
    struct CustomRoom: Codable, Equatable, Identifiable {
        var id = "custom-" + UUID().uuidString
        var name: String
        var archetype: String
    }

    var rooms: [CustomRoom] = []
    /// Item id -> room id.
    var placement: [String: String] = [:]
    /// Item id -> the name to show instead of its own.
    var names: [String: String] = [:]
    var favorites: [String] = []
    var scenes: [CustomScene] = []
    var recentColors: [XY] = []
    /// Room ids in the order to show them. Rooms not listed follow in their usual order.
    var roomOrder: [String] = []
    var fahrenheit = false

    var temperatureUnit: TemperatureUnit { TemperatureUnit(fahrenheit: fahrenheit) }

    init() {}

    /// Tolerates missing parts, so that an update of the app never throws the user's arrangement away.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rooms = (try? c.decode([CustomRoom].self, forKey: .rooms)) ?? []
        placement = (try? c.decode([String: String].self, forKey: .placement)) ?? [:]
        names = (try? c.decode([String: String].self, forKey: .names)) ?? [:]
        favorites = (try? c.decode([String].self, forKey: .favorites)) ?? []
        scenes = (try? c.decode([CustomScene].self, forKey: .scenes)) ?? []
        recentColors = (try? c.decode([XY].self, forKey: .recentColors)) ?? []
        roomOrder = (try? c.decode([String].self, forKey: .roomOrder)) ?? []
        fahrenheit = (try? c.decode(Bool.self, forKey: .fahrenheit)) ?? false
    }

    mutating func remember(_ color: XY) {
        recentColors.removeAll { $0 == color }
        recentColors.insert(color, at: 0)
        recentColors = Array(recentColors.prefix(6))
    }
}
