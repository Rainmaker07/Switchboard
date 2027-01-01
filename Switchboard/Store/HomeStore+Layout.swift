import Foundation

/// Names, rooms, favorites and scenes that exist only in this app.
extension HomeStore {
    // Rooms -----------------------------------------------------------------

    /// Rooms something can be put in.
    var placeableRooms: [Room] { rooms.filter { $0.kind == .hue || $0.kind == .custom } }

    /// Whether this app may move the item. Lights in a Hue room belong to that room on the bridge.
    func canMove(_ light: Light) -> Bool {
        light.source != .hue || !hueRooms.contains { $0.kind == .hue && $0.lights.contains { $0.id == light.id } }
    }

    /// Puts an item in a room, or back where it came from with nil.
    func place(_ id: String, in roomID: String?) { layout.placement[id] = roomID }

    func isPlaced(_ id: String, in roomID: String) -> Bool { layout.placement[id] == roomID }

    /// Items that aren't in any room.
    func isUnplaced(_ id: String) -> Bool { layout.placement[id].flatMap(findRoom) == nil }

    @discardableResult
    func addRoom(name: String, archetype: String) -> String {
        let room = HomeLayout.CustomRoom(name: name, archetype: archetype)
        layout.rooms.append(room)
        return room.id
    }

    /// Removes a room made in this app. Its devices go back to where they came from.
    func deleteRoom(_ id: String) {
        var new = layout
        new.rooms.removeAll { $0.id == id }
        new.placement = new.placement.filter { $0.value != id }
        new.names[id] = nil
        new.favorites.removeAll { $0 == id }
        layout = new
    }

    /// Changes the name shown in this app. An empty name brings the original back.
    func rename(_ id: String, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let i = layout.rooms.firstIndex(where: { $0.id == id }), !name.isEmpty {
            layout.rooms[i].name = name
        } else if let i = layout.scenes.firstIndex(where: { $0.id == id }) {
            if !name.isEmpty { layout.scenes[i].name = name }
        } else {
            layout.names[id] = name.isEmpty ? nil : name
        }
        // Accessories aren't rebuilt by `compose()`.
        if let i = accessories.firstIndex(where: { $0.id == id }) {
            accessories[i].name = layout.names[id] ?? switchBotDevices.first { "switchbot:\($0.id)" == id }?.name ?? accessories[i].name
        }
    }

    // Order -----------------------------------------------------------------

    /// `ids` is the new order of the rooms on screen.
    func setRoomOrder(_ ids: [String]) { layout.roomOrder = ids }

    /// `ids` is the new order of the favorites on screen; any that aren't showing right now are kept.
    func setFavoriteOrder(_ ids: [String]) { layout.favorites = ids + layout.favorites.filter { !ids.contains($0) } }

    func setSceneOrder(_ ids: [String]) {
        let place = Dictionary(ids.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { a, _ in a })
        layout.scenes.sort { (place[$0.id] ?? .max) < (place[$1.id] ?? .max) }
    }

    // Favorites -------------------------------------------------------------

    func isFavorite(_ id: String) -> Bool { layout.favorites.contains(id) }

    func toggleFavorite(_ id: String) {
        if isFavorite(id) { layout.favorites.removeAll { $0 == id } } else { layout.favorites.append(id) }
    }

    // Scenes ----------------------------------------------------------------

    /// Remembers how these lights and air conditioners are set right now. Replaces the scene with the same id.
    /// With `keepingSettings`, what that scene already holds stays as it was and only new members are read.
    func saveScene(id: String? = nil, name: String, symbol: String, lights: Set<String>, climate chosen: Set<String>,
                   keepingSettings: Bool = false) {
        var scene = CustomScene(name: name, symbol: symbol)
        if let id { scene.id = id }
        let old = keepingSettings ? layout.scenes.first { $0.id == id } : nil
        for light in allLights where lights.contains(light.id) { scene.lights[light.id] = LightState(light) }
        for d in climate where chosen.contains(d.id) {
            scene.climate[d.id] = ClimateState(isOn: d.isOn, target: d.target, mode: d.mode, fan: d.fan)
        }
        // Also keeps members that can't be reached at the moment.
        if let old {
            for (id, state) in old.lights where lights.contains(id) { scene.lights[id] = state }
            for (id, state) in old.climate where chosen.contains(id) { scene.climate[id] = state }
        }
        if let i = layout.scenes.firstIndex(where: { $0.id == scene.id }) { layout.scenes[i] = scene } else { layout.scenes.append(scene) }
    }

    func deleteScene(_ id: String) {
        var new = layout
        new.scenes.removeAll { $0.id == id }
        new.favorites.removeAll { $0 == id }
        layout = new
    }

    func run(_ scene: CustomScene) {
        for light in allLights { if let state = scene.lights[light.id] { change(light, state.changes) } }
        for d in climate {
            guard let state = scene.climate[d.id] else { continue }
            setClimatePower(d.id, on: state.isOn)
            guard state.isOn else { continue }
            if let mode = state.mode, mode != d.mode { setClimateMode(d.id, mode) }
            setClimateTarget(d.id, state.target)
            if let fan = state.fan, fan != d.fan { setClimateFan(d.id, fan) }
        }
    }

    /// Whether everything in the scene is the way the scene wants it.
    func isActive(_ scene: CustomScene) -> Bool {
        guard !(scene.lights.isEmpty && scene.climate.isEmpty) else { return false }
        let lights = Dictionary(allLights.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for (id, state) in scene.lights {
            guard let l = lights[id], l.isOn == state.isOn else { return false }
            if l.isOn, l.dimmable, abs(l.brightness - state.brightness) > 2 { return false }
            if l.isOn, let xy = state.xy, l.isWhiteMode || hypot((l.xy?.x ?? 0) - xy.x, (l.xy?.y ?? 0) - xy.y) > 0.03 { return false }
            if l.isOn, state.xy == nil, let m = state.mirek, abs((l.mirek ?? m) - m) > 8 || (l.supportsColor && !l.isWhiteMode) { return false }
        }
        for (id, state) in scene.climate {
            guard let d = findClimate(id), d.isOn == state.isOn else { return false }
            if d.isOn, d.target != state.target || (state.mode != nil && d.mode != state.mode) { return false }
        }
        return true
    }
}
