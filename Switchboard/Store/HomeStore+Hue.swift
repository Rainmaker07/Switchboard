import Foundation

/// The Philips Hue side of the store.
extension HomeStore {
    func openHue(host: String, key: String) {
        eventTask?.cancel()
        eventTask = nil
        hueClient?.invalidate()
        let client = HueClient(host: host, appKey: key)
        hueClient = client
        hueOutbox = Outbox(merge: LightChange.merge) { resource, body in
            try await client.put(resource, body)
        } finished: { [weak self] error in
            guard let self, client === self.hueClient else { return }
            self.showCommandError(error)
            if error != nil {  // find out what the lights are really doing
                self.lightHolds = self.lightHolds.filter { $0.value.light.source != .hue }
                self.hueDirty = true
            }
        }
        bridgeHost = host
        hueLayout = nil
        hueFailures = 0
        lastOfflineFetch = .distantPast
        hueDirty = true
    }

    func discoverBridges() async -> [String] {
        ((try? await HueClient.discover()) ?? []).map(\.internalipaddress)
    }

    /// Pairs with the bridge at `host`. Throws `HueError.linkButtonNotPressed` until the user presses the button.
    func pair(host text: String) async throws {
        let host = HueClient.normalizedHost(text)
        let client = HueClient(host: host, appKey: nil)
        defer { client.invalidate() }
        let key = try await client.pair()
        let id = try? await client.bridgeID()
        leaveDemo()
        Keychain.set(host, for: Self.hostKey)
        if let id { Keychain.set(id, for: Self.bridgeIDKey) } else { Keychain.delete(Self.bridgeIDKey) }
        Keychain.set(key, for: Self.keyAccount)
        openHue(host: host, key: key)
        startPolling()
    }

    func disconnectHue() {
        eventTask?.cancel()
        eventTask = nil
        eventsAlive = false
        hueClient?.invalidate()
        hueClient = nil
        hueOutbox?.clear()
        hueOutbox = nil
        bridgeHost = nil
        hueRooms = []
        hueLayout = nil
        lightHolds = lightHolds.filter { $0.value.light.source != .hue }
        hueError = nil
        commandError = nil
        [Self.hostKey, Self.bridgeIDKey, Self.keyAccount].forEach(Keychain.delete)
        stopPollingIfIdle()
        compose()
        saveCache()
    }

    func startEvents() {
        guard eventTask == nil, let client = hueClient else { return }
        eventTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await client.watchEvents { changed in
                    guard let self, client === self.hueClient else { return }
                    self.eventsAlive = true
                    guard let changed else { self.hueDirty = true; return }
                    if !changed.isDisjoint(with: ["room", "zone", "scene"]) { self.lastLayoutFetch = .distantPast }
                    if changed.contains("zigbee_connectivity") { self.lastOfflineFetch = .distantPast }
                    // Motion sensors, buttons and the like report often and don't matter here.
                    if !changed.isDisjoint(with: ["light", "room", "zone", "scene", "zigbee_connectivity"]) { self.hueDirty = true }
                }
                guard !Task.isCancelled else { return }
                self?.eventsAlive = false
                try? await Task.sleep(nanoseconds: 10_000_000_000)
            }
        }
    }

    /// Re-applies recent commands on top of a fresh reading.
    func held(_ lights: [Light]) -> [Light] {
        let now = Date()
        return lights.map { l in lightHolds[l.id].flatMap { $0.until > now ? $0.light : nil } ?? l }
    }

    func held(_ fresh: [Room]) -> [Room] {
        guard !lightHolds.isEmpty else { return fresh }
        return fresh.map { room in
            var room = room
            room.lights = held(room.lights)
            return room
        }
    }

    func refreshHue() async {
        guard let client = hueClient else { return }
        let active = lightHolds.filter { $0.value.until > Date() }
        if active.count != lightHolds.count {  // a command has settled: see what the lights really did
            lightHolds = active
            hueDirty = true
        }
        // The event stream reports changes as they happen, so only check now and then while it works.
        let age = Date().timeIntervalSince(lastHueFetch)
        guard hueDirty && (hueFailures == 0 || age >= 4) || age >= (eventsAlive ? 30 : 4) else { return }
        hueDirty = false
        lastHueFetch = Date()
        do {
            let known = hueLayout
            let isStale = known == nil || Date().timeIntervalSince(lastLayoutFetch) > 60
            if isStale { lastLayoutFetch = Date() }  // before asking, so that a change reported meanwhile is fetched next time
            // Side by side, so that reloading rooms and scenes doesn't hold up the lights.
            async let freshLayout = isStale ? client.layout() : nil
            async let freshLights = client.lights()
            let lights = try await freshLights
            let layout = try await freshLayout ?? known
            var offline: Set<String>?
            if Date().timeIntervalSince(lastOfflineFetch) > 30 {
                lastOfflineFetch = Date()
                offline = try? await client.offlineDevices()
            }
            guard client === hueClient, let layout else { return }
            if let offline { hueOffline = offline }
            hueLayout = layout
            hueRooms = held(HueSnapshot(lights: lights, layout: layout, offlineDevices: hueOffline).toRooms())
            compose()
            hueFailures = 0
            if hueError != nil { hueError = nil }
            if Keychain.get(Self.bridgeIDKey) == nil, let id = try? await client.bridgeID() {
                Keychain.set(id, for: Self.bridgeIDKey)
            }
        } catch {
            guard client === hueClient else { return }
            hueError = error.localizedDescription
            hueFailures += 1
            hueDirty = true
            hueLayout = nil
            if hueFailures >= 3 { await relocateBridge() }
        }
    }

    /// The router may have given the bridge a new address: find it again by its id.
    private func relocateBridge() async {
        guard Date().timeIntervalSince(lastRelocation) > 300, let id = Keychain.get(Self.bridgeIDKey),
              let key = Keychain.get(Self.keyAccount), let old = bridgeHost else { return }
        lastRelocation = Date()
        guard let found = try? await HueClient.discover().first(where: { $0.id.lowercased() == id }),
              found.internalipaddress != old, bridgeHost == old else { return }
        Keychain.set(found.internalipaddress, for: Self.hostKey)
        openHue(host: found.internalipaddress, key: key)
        startEvents()
    }
}
