import SwiftUI

/// Anything with a name that can be a favorite, or be used from a widget, Control Center or Siri.
struct HomeItem: Identifiable, Equatable {
    enum Kind { case room, light, plug, climate, fan, accessory, scene }

    let id: String
    var name: String
    var detail: String
    var symbol: String
    var kind: Kind
    /// Nil if it can't be switched on and off.
    var isOn: Bool?
    var online = true
    var tint: Color?
}

extension HomeStore {
    private func item(_ r: Room) -> HomeItem {
        HomeItem(id: r.id, name: r.name, detail: r.isOn ? "\(Int(r.brightness.rounded()))%" : "Off", symbol: r.symbol, kind: .room,
                 isOn: r.lamps.isEmpty ? nil : r.isOn, online: r.lamps.isEmpty || r.lamps.contains(where: \.online),
                 tint: r.isOn ? r.tint : nil)
    }

    private func item(_ l: Light) -> HomeItem {
        HomeItem(id: l.id, name: l.name, detail: l.stateText, symbol: l.symbol, kind: l.kind == .plug ? .plug : .light, isOn: l.isOn,
                 online: l.online, tint: l.isOn ? ColorMath.glassTint(for: l.color) : nil)
    }

    private func item(_ d: ClimateDevice) -> HomeItem {
        HomeItem(id: d.id, name: d.name, detail: d.stateText(layout.temperatureUnit), symbol: "snowflake", kind: .climate, isOn: d.isOn, online: d.online, tint: d.tint)
    }

    private func item(_ f: Fan) -> HomeItem {
        HomeItem(id: f.id, name: f.name, detail: f.stateText, symbol: "fan.fill", kind: .fan, isOn: f.isOn, online: f.online,
                 tint: f.isOn ? .teal : nil)
    }

    private func item(_ a: Accessory) -> HomeItem {
        HomeItem(id: a.id, name: a.name, detail: a.details.first ?? (a.kind == .remote ? "Remote" : a.type), symbol: a.symbol,
                 kind: .accessory, isOn: a.hasPower ? a.isOn ?? false : nil, online: a.online,
                 tint: a.hasPower && a.isOn == true ? .teal : nil)
    }

    private func item(_ s: CustomScene) -> HomeItem {
        HomeItem(id: s.id, name: s.name, detail: "Scene", symbol: s.symbol, kind: .scene, tint: isActive(s) ? .indigo : nil)
    }

    /// Everything, rooms first.
    var items: [HomeItem] {
        rooms.map(item) + allLights.map(item) + climate.map(item) + fans.map(item) + accessories.map(item) + layout.scenes.map(item)
    }

    func item(_ id: String) -> HomeItem? {
        if let r = findRoom(id) { return item(r) }
        if let l = light(id) { return item(l) }
        if let d = findClimate(id) { return item(d) }
        if let f = findFan(id) { return item(f) }
        if let a = findAccessory(id) { return item(a) }
        return layout.scenes.first { $0.id == id }.map(item)
    }

    /// Favorites, or some rooms as long as there are none.
    var highlights: [HomeItem] {
        let chosen = layout.favorites.compactMap(item)
        return chosen.isEmpty ? realRooms.filter { !$0.lamps.isEmpty }.map(item) : chosen
    }

    func setPower(_ id: String, on: Bool) {
        if findRoom(id) != nil { setRoom(id, on: on) }
        else if light(id) != nil { setLight(id, on: on) }
        else if findClimate(id) != nil { setClimatePower(id, on: on) }
        else if findFan(id) != nil { setFan(id, on: on) }
        else if findAccessory(id)?.hasPower == true { setAccessory(id, on: on) }
    }

    func setBrightness(_ id: String, _ percent: Double) {
        if percent < 1 { setPower(id, on: false) }
        else if findRoom(id) != nil { setRoomBrightness(id, percent) }
        else if light(id) != nil { setLightBrightness(id, percent) }
    }
}

extension ClimateDevice {
    var modeTitle: String { mode.map(ClimateLabels.mode) ?? "On" }

    func stateText(_ unit: TemperatureUnit = TemperatureUnit()) -> String {
        guard online else { return "Offline" }
        return isOn ? "\(modeTitle) · \(Self.degrees(target, unit))" : "Off"
    }

    static func degrees(_ v: Double, _ unit: TemperatureUnit = TemperatureUnit()) -> String { unit.text(v, digits: nil) }

    var tint: Color? {
        guard isOn else { return nil }
        switch mode?.lowercased() {
        case "hot", "heat": return Color(hue: 0.06, saturation: 0.8, brightness: 0.78)
        case "wet", "dehumidify", "dry": return Color(hue: 0.48, saturation: 0.65, brightness: 0.62)
        default: return Color(hue: 0.58, saturation: 0.75, brightness: 0.72)
        }
    }
}
