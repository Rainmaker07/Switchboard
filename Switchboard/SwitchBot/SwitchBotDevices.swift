import Foundation

struct SwitchBotCommand: Equatable, Sendable {
    var name: String
    var parameter: String

    init(_ name: String, _ parameter: String = "default") {
        self.name = name
        self.parameter = parameter
    }

    /// Commands of one family replace each other while they wait to be sent.
    var family: String { name.hasPrefix("turn") ? "power" : name }
}

/// An entry of the SwitchBot account.
struct SwitchBotDevice: Codable, Equatable, Identifiable, Sendable {
    let id: String
    var name: String
    var type: String
    /// An infrared remote taught to a hub. It can't report its state.
    var isRemote = false

    struct List: Decodable {
        struct Device: Decodable { let deviceId: String; let deviceName: String?; let deviceType: String? }
        struct Remote: Decodable { let deviceId: String; let deviceName: String?; let remoteType: String? }
        let deviceList: [Device]?
        let infraredRemoteList: [Remote]?

        var all: [SwitchBotDevice] {
            (deviceList ?? []).compactMap { d in
                d.deviceType.map { SwitchBotDevice(id: d.deviceId, name: d.deviceName ?? $0, type: $0) }
            } + (infraredRemoteList ?? []).compactMap { d in
                d.remoteType.map { SwitchBotDevice(id: d.deviceId, name: d.deviceName ?? $0, type: $0, isRemote: true) }
            }
        }
    }

    var thermometer: Thermometer? {
        !isRemote && Thermometer.isThermometer(type: type) ? Thermometer(id: id, name: name, type: type) : nil
    }

    // Lights and plugs ------------------------------------------------------

    private var isPlug: Bool { !isRemote && (type.hasPrefix("Plug") || type.hasPrefix("Relay Switch")) }
    private var isBulb: Bool {
        !isRemote && ["Color Bulb", "Strip Light", "Ceiling Light", "Floor Lamp"].contains { type.hasPrefix($0) }
    }
    var isLight: Bool { isPlug || isBulb }

    func light(_ status: [String: JSONValue]?) -> Light? {
        guard isLight else { return nil }
        let s = status ?? [:]
        let isOn = s["power"]?.stringValue?.lowercased() == "on" || s["switchStatus"]?.intValue == 1
        guard isBulb else {
            return Light(id: "switchbot:\(id)", name: name, isOn: isOn, brightness: 100, source: .switchBot,
                         online: status != nil, dimmable: false, kind: .plug)
        }
        let parts = (s["color"]?.stringValue ?? "").split(separator: ":").compactMap { Double($0) }
        let kelvin = s["colorTemperature"]?.intValue ?? 0
        let hasColor = !type.hasPrefix("Ceiling")
        var xy: XY? = hasColor ? XY(x: 0.3127, y: 0.3290) : nil
        if hasColor, parts.count == 3, parts.contains(where: { $0 > 0 }) {
            xy = ColorMath.rgbToXY(r: parts[0] / 255, g: parts[1] / 255, b: parts[2] / 255)
        }
        return Light(id: "switchbot:\(id)", name: name, isOn: isOn,
                     brightness: Double(min(max(s["brightness"]?.intValue ?? 100, 1), 100)), xy: xy,
                     mirek: type == "Strip Light" ? nil : (kelvin > 0 ? 1_000_000 / kelvin : 300),
                     isWhiteMode: kelvin > 0 && type != "Strip Light" || !hasColor, source: .switchBot,
                     online: status != nil, mirekRange: 154...370)
    }
}

/// A SwitchBot device that is neither a light, a plug nor a thermometer.
struct Accessory: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable {
        case bot, curtain, tilt, shade, lock, fan, humidifier, purifier, vacuum, garage, sensor, remote
    }

    struct Action: Equatable, Identifiable {
        var title: String
        var symbol: String
        var command: SwitchBotCommand
        /// Ask first, e.g. before unlocking a door.
        var confirm = false
        var id: String { title }
    }

    let deviceID: String
    var name: String
    var type: String
    var kind: Kind
    var online = true
    var isOn: Bool?
    /// Fan speed, or how far a curtain is closed. 0...100
    var level: Int?
    var details: [String] = []

    var id: String { "switchbot:\(deviceID)" }

    init?(_ device: SwitchBotDevice) {
        guard !device.isLight, device.thermometer == nil else { return nil }
        let type = device.type
        if device.isRemote { kind = .remote }
        else if type == "Bot" { kind = .bot }
        else if type.hasPrefix("Curtain") { kind = .curtain }
        else if type == "Blind Tilt" { kind = .tilt }
        else if type == "Roller Shade" { kind = .shade }
        else if type.contains("Lock") { kind = .lock }
        else if type.contains("Fan") { kind = .fan }
        else if type.contains("Humidifier") { kind = .humidifier }
        else if type.contains("Air Purifier") { kind = .purifier }
        else if type.contains("Cleaner") || type.contains("K10") || type.contains("K20") { kind = .vacuum }
        else if type.contains("Garage") { kind = .garage }
        else if type.contains("Sensor") || type.contains("Detector") { kind = .sensor }
        else { return nil }  // hubs, keypads, cameras: nothing to show or control
        deviceID = device.id
        name = device.name
        self.type = type
    }

    var symbol: String {
        switch kind {
        case .bot: return "hand.tap.fill"
        case .curtain, .tilt, .shade: return "blinds.horizontal.closed"
        case .lock: return isOn == false ? "lock.open.fill" : "lock.fill"
        case .fan: return "fan.fill"
        case .humidifier: return "humidifier.fill"
        case .purifier: return "air.purifier.fill"
        case .vacuum: return "circle.circle.fill"
        case .garage: return "door.garage.closed"
        case .sensor: return "sensor.fill"
        case .remote: return "av.remote.fill"
        }
    }

    /// Whether the plain on/off switch makes sense.
    var hasPower: Bool { [.fan, .humidifier, .purifier].contains(kind) }

    var levelTitle: String? {
        switch kind {
        case .fan: return "Speed"
        case .curtain, .shade: return "Closed"
        default: return nil
        }
    }

    func levelCommand(_ value: Int) -> SwitchBotCommand {
        switch kind {
        case .fan: return SwitchBotCommand("setWindSpeed", "\(min(max(value, 1), 100))")
        case .shade: return SwitchBotCommand("setPosition", "\(value)")
        default: return SwitchBotCommand("setPosition", "0,ff,\(value)")
        }
    }

    var actions: [Action] {
        func a(_ title: String, _ symbol: String, _ name: String, _ parameter: String = "default", confirm: Bool = false) -> Action {
            Action(title: title, symbol: symbol, command: SwitchBotCommand(name, parameter), confirm: confirm)
        }
        switch kind {
        case .bot: return [a("Press", "hand.tap.fill", "press"), a("On", "power", "turnOn"), a("Off", "poweroff", "turnOff")]
        case .curtain, .shade:
            return [a("Open", "arrow.up.left.and.arrow.down.right", kind == .shade ? "setPosition" : "turnOn", kind == .shade ? "0" : "default"),
                    a("Close", "arrow.down.right.and.arrow.up.left", kind == .shade ? "setPosition" : "turnOff", kind == .shade ? "100" : "default")]
        case .tilt: return [a("Open", "blinds.horizontal.open", "fullyOpen"), a("Close", "blinds.horizontal.closed", "closeDown")]
        case .lock: return [a("Lock", "lock.fill", "lock"), a("Unlock", "lock.open.fill", "unlock", confirm: true)]
        case .vacuum:
            // The larger models start cleaning with options that differ per model.
            return type.contains("S10") || type.contains("S20") || type.contains("Combo") || type.contains("K20")
                ? [a("Pause", "pause.fill", "pause"), a("Dock", "house.fill", "dock")]
                : [a("Start", "play.fill", "start"), a("Stop", "stop.fill", "stop"), a("Dock", "house.fill", "dock")]
        case .garage: return [a("Open", "door.garage.open", "turnOn", confirm: true), a("Close", "door.garage.closed", "turnOff", confirm: true)]
        case .remote: return [a("On", "power", "turnOn"), a("Off", "poweroff", "turnOff")]
        case .fan, .humidifier, .purifier, .sensor: return []
        }
    }

    /// Takes in what the cloud reports.
    mutating func update(_ s: [String: JSONValue]) {
        online = s["onlineStatus"]?.stringValue != "offline"
        details = []
        func add(_ text: String?) { if let text { details.append(text) } }
        switch kind {
        case .lock:
            isOn = s["lockState"]?.stringValue.map { $0.lowercased() == "locked" }
            add(isOn.map { $0 ? "Locked" : "Unlocked" })
            add(s["doorState"]?.stringValue.map { "Door \($0.lowercased())" })
        case .curtain, .shade:
            level = s["slidePosition"]?.intValue
            add(level.map { $0 <= 5 ? "Open" : ($0 >= 95 ? "Closed" : "\($0)% closed") })
        case .sensor:
            if let moved = s["moveDetected"]?.boolValue { add(moved ? "Motion" : "No motion") }
            add(s["openState"]?.stringValue.map { ["open": "Open", "close": "Closed", "timeOutNotClose": "Left open"][$0] ?? $0 })
            if type.contains("Water") || type.contains("Detector"), let wet = s["status"]?.intValue { add(wet == 1 ? "Water!" : "Dry") }
        case .garage:
            add(s["doorStatus"]?.intValue.map { $0 == 0 ? "Open" : "Closed" })
        case .vacuum:
            add(s["workingStatus"]?.stringValue)
        default:
            isOn = s["power"]?.stringValue.map { $0.lowercased() == "on" }
            if kind == .fan { level = s["fanSpeed"]?.intValue }
            if hasPower { add(isOn.map { $0 ? "On" : "Off" }) }
        }
        add(s["battery"]?.intValue.map { "Battery \($0)%" })
    }
}
