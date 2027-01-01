import SwiftUI

/// Switching and adjusting lights, whatever their brand.
extension HomeStore {
    /// Shows lights in their new state at once, before the device confirms.
    func show(_ changed: [Light]) {
        guard !changed.isEmpty else { return }
        let byID = Dictionary(changed.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
        // Names given in this app stay out of the sources.
        func replaced(_ light: Light) -> Light {
            guard var new = byID[light.id] else { return light }
            new.name = light.name
            return new
        }
        for i in hueRooms.indices {
            hueRooms[i].lights = hueRooms[i].lights.map(replaced)
            // Changing a light by hand ends its scene.
            if hueRooms[i].lights.contains(where: { byID[$0.id] != nil }) {
                for j in hueRooms[i].scenes.indices { hueRooms[i].scenes[j].isActive = false }
            }
        }
        extraLights = extraLights.map(replaced)
        if !isDemo {
            let until = Date().addingTimeInterval(Self.holdTime)
            for light in (hueRooms.flatMap(\.lights) + extraLights) where byID[light.id] != nil { lightHolds[light.id] = (light, until) }
        }
        compose()
    }

    /// Applies changes to one light: on screen at once, then on the light itself.
    func change(_ light: Light, _ changes: [LightChange], send: Bool = true) {
        guard light.online else { return }
        var new = light
        var hue: [String: Any] = [:], tuya: [TuyaCommand] = [], switchBot: [SwitchBotCommand] = []
        for change in changes {
            change.apply(to: &new)
            switch light.source {
            case .hue: hue = LightChange.merge(hue, change.hueBody(new))
            case .tuya: tuya = LightChange.merge(tuya, change.tuyaCommands(new))
            case .switchBot: switchBot += change.switchBotCommands(new)
            }
        }
        show([new])
        guard send, !isDemo else { return }
        switch light.source {
        case .hue:
            if !hue.isEmpty { hueOutbox?.send("light/\(light.id)", hue) }
        case .tuya:
            if let id = light.tuya?.deviceID { sendTuya(id, tuya) }
        case .switchBot:
            for command in switchBot { sendSwitchBot(light.id, command) }
        }
    }

    // One light -------------------------------------------------------------

    func setLight(_ id: String, on: Bool) {
        if let l = light(id) { change(l, [.power(on)]) }
    }

    func setLightBrightness(_ id: String, _ value: Double) {
        if let l = light(id) { change(l, [.brightness(value)]) }
    }

    func setLightColor(_ id: String, _ color: Color) {
        guard let l = light(id), l.supportsColor else { return }
        setColor(id, ColorMath.xy(for: color))
    }

    /// Gives a light, or every lamp of a room that can show it, this color.
    func setColor(_ id: String, _ xy: XY) {
        let lights = findRoom(id)?.lamps ?? light(id).map { [$0] } ?? []
        for l in lights where l.supportsColor { change(l, [.color(xy)]) }
        layout.remember(xy)
    }

    func setLightTemperature(_ id: String, mirek: Int) {
        if let l = light(id) { change(l, [.temperature(mirek)]) }
    }

    // Rooms -----------------------------------------------------------------

    /// Switches every lamp of the home. Plugs are left alone.
    func setAll(on: Bool) {
        for room in realRooms { setRoom(room.id, on: on) }
    }

    func setRoom(_ id: String, on: Bool) {
        guard let room = findRoom(id) else { return }
        changeRoom(room, room.lamps.filter(\.online).map { ($0, .power(on)) }, group: ["on": ["on": on]])
    }

    /// Dims or brightens the lamps that are on, keeping their differences. If the room is off, turns it on.
    func setRoomBrightness(_ id: String, _ value: Double) {
        guard let room = findRoom(id) else { return }
        let v = min(max(value, 1), 100), old = room.brightness, wasOn = room.isOn
        let lamps = room.lamps.filter { $0.online && ($0.isOn || !wasOn) }
        let changes = lamps.map { l in (l, LightChange.brightness(wasOn ? LightChange.scaled(l.brightness, from: old, to: v) : v)) }
        // The bridge can set a whole room at once, but only to one brightness.
        let levels = Set(changes.map { change -> Double in
            if case .brightness(let b) = change.1 { return b.rounded() }
            return 0
        })
        let isUniform = levels.count == 1 && lamps.count == room.lamps.filter(\.online).count
        changeRoom(room, changes, group: isUniform ? ["on": ["on": true], "dimming": ["brightness": levels.first ?? v]] : nil)
    }

    /// `group` is a request that has the same effect on all Hue lamps of the room.
    private func changeRoom(_ room: Room, _ changes: [(Light, LightChange)], group: [String: Any]?) {
        // The bridge's group switch would also switch the plugs in the room, so then each lamp is told by itself.
        let grouped = group != nil && room.groupedLightID != nil && changes.contains { $0.0.source == .hue } && !room.hasHuePlug
        for (light, change) in changes { self.change(light, [change], send: !(grouped && light.source == .hue)) }
        if grouped, let id = room.groupedLightID, let group { hueOutbox?.send("grouped_light/\(id)", group) }
    }

    /// Starts a scene stored on the bridge.
    func recall(_ scene: HueScene, in roomID: String) {
        guard let room = findRoom(roomID) else { return }
        for light in room.lights { lightHolds[light.id] = nil }
        // Show what the scene is going to do at once; the bridge's next reading corrects any difference.
        show(room.lights.filter(\.online).compactMap { light in
            guard let state = scene.states?[light.id] else {
                guard isDemo, room.lamps.contains(where: { $0.id == light.id }) else { return nil }
                var new = light
                new.isOn = true
                return new
            }
            var new = light
            state.changes.forEach { $0.apply(to: &new) }
            return new
        })
        if let i = hueRooms.firstIndex(where: { $0.id == roomID }) {
            for j in hueRooms[i].scenes.indices { hueRooms[i].scenes[j].isActive = hueRooms[i].scenes[j].id == scene.id }
            compose()
        }
        hueOutbox?.send("scene/\(scene.id)", ["recall": ["action": "active"]])
        hueDirty = true
    }
}
