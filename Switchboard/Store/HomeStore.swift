import SwiftUI
import Observation

/// Holds every room and light from all connected services (Philips Hue, Tuya) and routes commands.
@Observable
@MainActor
final class HomeStore {
    enum State: Equatable {
        case needsSetup
        case connected
    }

    private(set) var rooms: [HueRoom] = []
    private(set) var climate: [ClimateDevice] = []
    private(set) var isDemo = false
    private(set) var bridgeHost: String?
    private(set) var tuyaAccount: String?
    var lastError: String?

    private var hueClient: HueClient?
    private var tuyaClient: TuyaClient?
    private var hueRooms: [HueRoom] = []
    private var tuyaDevices: [TuyaDevice] = []
    private var tuyaLights: [HueLight] = []
    private var tuyaClimate: [ClimateDevice] = []
    private var hub = TuyaLocalHub()
    private var dpMaps: [String: [String: Int]] = [:]
    private var dpMapsTried: Set<String> = []
    private var discoveryTask: Task<Void, Never>?
    private var lastDiscovery = Date.distantPast
    private var lastLocalPoll = Date.distantPast
    private var forceCloud = false
    private var localPollInFlight = false
    /// How many Smart Life devices are controlled directly over the home network, and how many could be.
    private(set) var localDeviceCount = 0
    private(set) var localCapableCount = 0
    private var specs: [String: TuyaSpec] = [:]
    private var specsTried: Set<String> = []
    private var climateTasks: [String: Task<Void, Never>] = [:]
    private var pollTask: Task<Void, Never>?
    private var lastInteraction = Date.distantPast
    private var lastTuyaFetch = Date.distantPast

    private static let hostKey = "bridgeHost"
    private static let keyAccount = "appKey"
    private static let tuyaIDKey = "tuyaAccessID"
    private static let tuyaRegionKey = "tuyaRegion"
    private static let tuyaUIDKey = "tuyaUID"
    private static let tuyaSecretAccount = "tuyaSecret"
    private static let tuyaRoomID = "tuya-room"

    /// Tuya's cloud has API-call quotas. It is only asked when the app opens, on pull-to-refresh, and every
    /// 10 minutes for devices that can't be reached over the home network. Local devices are read every 5 s.
    private static let tuyaCloudFallbackInterval: TimeInterval = 600
    private static let localPollInterval: TimeInterval = 5
    private static let dpMapsKey = "tuyaDPMaps"

    init(demo: Bool = false) {
        if demo { useDemo() }
    }

    /// Demo mode with `-demo`; otherwise resume saved Hue / Tuya connections.
    static func make() -> HomeStore {
        if CommandLine.arguments.contains("-demo") { return HomeStore(demo: true) }
        let store = HomeStore()
        store.restore()
        return store
    }

    var state: State { isDemo || hueClient != nil || tuyaClient != nil ? .connected : .needsSetup }
    var hueConnected: Bool { hueClient != nil }
    var tuyaConnected: Bool { tuyaClient != nil }

    // MARK: Lookup

    func findRoom(_ id: String) -> HueRoom? { rooms.first { $0.id == id } }

    func light(_ id: String, in roomID: String) -> HueLight? {
        findRoom(roomID)?.lights.first { $0.id == id }
    }

    var anyOn: Bool { rooms.contains { $0.isOn } }

    // MARK: Connections

    func useDemo() {
        isDemo = true
        rooms = DemoData.rooms
        climate = DemoData.climate
        bridgeHost = "Demo Bridge"
    }

    func leaveDemo() {
        isDemo = false
        rooms = []
        climate = []
        bridgeHost = nil
        rebuild()
    }

    private func restore() {
        let d = UserDefaults.standard
        if let host = d.string(forKey: Self.hostKey), let key = Keychain.get(Self.keyAccount) {
            connectHue(host: host, key: key)
        }
        if let id = d.string(forKey: Self.tuyaIDKey), let secret = Keychain.get(Self.tuyaSecretAccount),
           let uid = d.string(forKey: Self.tuyaUIDKey),
           let region = TuyaRegion(rawValue: d.string(forKey: Self.tuyaRegionKey) ?? "") {
            tuyaClient = TuyaClient(config: TuyaConfig(accessID: id, accessSecret: secret, region: region, uid: uid))
            tuyaAccount = uid
            if let data = d.data(forKey: Self.dpMapsKey),
               let maps = try? JSONDecoder().decode([String: [String: Int]].self, from: data) { dpMaps = maps }
            startPolling()
        }
    }

    private func connectHue(host: String, key: String) {
        hueClient = HueClient(host: host, appKey: key)
        bridgeHost = host
        startPolling()
    }

    func discoverBridges() async -> [String] {
        (try? await HueClient.discover()) ?? []
    }

    /// Pairs with the bridge at `host`. Throws `HueError.linkButtonNotPressed` until the user presses the button.
    func pair(host: String) async throws {
        let key = try await HueClient(host: host, appKey: nil).pair()
        UserDefaults.standard.set(host, forKey: Self.hostKey)
        Keychain.set(key, for: Self.keyAccount)
        connectHue(host: host, key: key)
    }

    func disconnectHue() {
        hueClient = nil
        bridgeHost = nil
        hueRooms = []
        UserDefaults.standard.removeObject(forKey: Self.hostKey)
        Keychain.delete(Self.keyAccount)
        stopPollingIfIdle()
        rebuild()
    }

    /// Checks the credentials by listing the devices, then saves them.
    func connectTuya(_ config: TuyaConfig) async throws {
        let client = TuyaClient(config: config)
        let devices = try await client.devices()
        let d = UserDefaults.standard
        d.set(config.accessID, forKey: Self.tuyaIDKey)
        d.set(config.region.rawValue, forKey: Self.tuyaRegionKey)
        d.set(config.uid, forKey: Self.tuyaUIDKey)
        Keychain.set(config.accessSecret, for: Self.tuyaSecretAccount)
        tuyaClient = client
        tuyaAccount = config.uid
        await applyCloudDevices(devices, using: client)
        lastTuyaFetch = Date()
        rebuild()
        startPolling()
    }

    func disconnectTuya() {
        tuyaClient = nil
        tuyaAccount = nil
        tuyaDevices = []
        tuyaLights = []
        tuyaClimate = []
        specs = [:]
        specsTried = []
        dpMaps = [:]
        dpMapsTried = []
        discoveryTask?.cancel()
        discoveryTask = nil
        hub = TuyaLocalHub()
        localDeviceCount = 0
        localCapableCount = 0
        lastTuyaFetch = .distantPast
        let d = UserDefaults.standard
        [Self.tuyaIDKey, Self.tuyaRegionKey, Self.tuyaUIDKey, Self.dpMapsKey].forEach { d.removeObject(forKey: $0) }
        Keychain.delete(Self.tuyaSecretAccount)
        stopPollingIfIdle()
        rebuild()
    }

    // MARK: Refresh

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(nanoseconds: 4_000_000_000)
            }
        }
    }

    private func stopPollingIfIdle() {
        if hueClient == nil && tuyaClient == nil { pollTask?.cancel(); pollTask = nil }
    }

    /// Combines the Hue rooms with all Tuya lights (which sit in one "Smart Life lights" room).
    private func rebuild() {
        guard !isDemo else { return }
        var all = hueRooms
        if !tuyaLights.isEmpty {
            all.append(HueRoom(id: Self.tuyaRoomID, name: "Smart Life lights", archetype: "other",
                               groupedLightID: nil, lights: tuyaLights, scenes: []))
        }
        rooms = all
        climate = tuyaClimate
    }

    /// Rebuilds the light / climate models from the latest Tuya device data.
    private func recomputeTuya() {
        tuyaLights = tuyaDevices.filter(\.isLight).map { $0.toLight() }
        tuyaClimate = tuyaDevices.filter(\.isClimate).compactMap { $0.toClimate(spec: specs[$0.id]) }
    }

    /// Takes a fresh cloud device list: fetches each AC's specification and each device's data point
    /// numbers once, and tells the local-control hub about the devices' keys.
    private func applyCloudDevices(_ devices: [TuyaDevice], using client: TuyaClient) async {
        tuyaDevices = devices
        for d in devices.filter(\.isClimate) where !specsTried.contains(d.id) {
            specsTried.insert(d.id)
            if let spec = try? await client.specification(d.id) { specs[d.id] = spec }
        }
        for d in devices where d.local_key != nil && (d.isLight || d.isClimate)
            && dpMaps[d.id] == nil && !dpMapsTried.contains(d.id) {
            dpMapsTried.insert(d.id)
            if let map = try? await client.dpMap(d.id), !map.isEmpty { dpMaps[d.id] = map }
        }
        if let data = try? JSONEncoder().encode(dpMaps) { UserDefaults.standard.set(data, forKey: Self.dpMapsKey) }
        await hub.register(devices, dpMaps: dpMaps)
        localCapableCount = devices.filter { ($0.isLight || $0.isClimate) && $0.local_key != nil }.count
        recomputeTuya()
        startDiscovery()
    }

    /// Looks for the devices on the home network (UDP broadcasts) without blocking the refresh loop.
    private func startDiscovery() {
        guard discoveryTask == nil, !tuyaDevices.isEmpty else { return }
        lastDiscovery = Date()
        let hub = self.hub
        discoveryTask = Task { [weak self] in
            await hub.discover()
            guard let self, !Task.isCancelled else { return }
            self.discoveryTask = nil
            self.lastLocalPoll = .distantPast
        }
    }

    /// Reads the devices that are reachable over the home network and updates their state (no cloud calls).
    private func pollLocal() async {
        let readings = await hub.poll()
        localDeviceCount = await hub.localCount
        // Don't fight the user's finger: ignore readings that were requested before a recent edit.
        guard !readings.isEmpty, Date().timeIntervalSince(lastInteraction) > 2 else { return }
        for i in tuyaDevices.indices {
            if let r = readings[tuyaDevices[i].id] {
                tuyaDevices[i] = tuyaDevices[i].merging(r.map { (code: $0.code, value: $0.value) })
            }
        }
        recomputeTuya()
    }

    /// Refreshes everything now, including the Smart Life cloud (used when the app opens and on pull-to-refresh).
    func refreshAll() async {
        if Date().timeIntervalSince(lastTuyaFetch) > 30 { forceCloud = true }
        lastInteraction = .distantPast
        await refresh()
    }

    func refresh() async {
        // Don't fight the user's finger: skip refreshes right after an edit.
        guard Date().timeIntervalSince(lastInteraction) > 2 else { return }
        if let hueClient {
            do {
                hueRooms = try await hueClient.snapshot().toRooms()
                lastError = nil
            } catch {
                lastError = error.localizedDescription
            }
        }
        if let tuyaClient {
            let now = Date()
            let unreachable = localDeviceCount < localCapableCount || localCapableCount < tuyaDevices.filter { $0.isLight || $0.isClimate }.count
            let cloudDue = lastTuyaFetch == .distantPast || forceCloud
                || (unreachable && now.timeIntervalSince(lastTuyaFetch) >= Self.tuyaCloudFallbackInterval)
            if cloudDue {
                forceCloud = false
                lastTuyaFetch = now
                do {
                    await applyCloudDevices(try await tuyaClient.devices(), using: tuyaClient)
                    lastError = nil
                } catch {
                    lastError = error.localizedDescription
                }
                lastLocalPoll = .distantPast
            } else if localDeviceCount < localCapableCount, now.timeIntervalSince(lastDiscovery) > 120 {
                startDiscovery()
            }
            if now.timeIntervalSince(lastLocalPoll) >= Self.localPollInterval, !localPollInFlight {
                lastLocalPoll = now
                localPollInFlight = true
                // Unreachable devices can take a few seconds to time out, so don't hold up the Hue refresh.
                Task {
                    await pollLocal()
                    localPollInFlight = false
                    rebuild()
                }
            }
        }
        rebuild()
    }

    // MARK: Commands

    private func touch() { lastInteraction = Date() }

    private func sendHue(_ work: @escaping (HueClient) async throws -> Void) {
        guard let hueClient, !isDemo else { return }
        Task {
            do { try await work(hueClient) } catch { lastError = error.localizedDescription }
        }
    }

    private func sendTuya(_ light: HueLight, _ commands: [TuyaCommand]) {
        guard let id = light.tuya?.deviceID else { return }
        sendTuyaCommands(id, commands)
    }

    /// Sends over the home network when the device is reachable there, otherwise through the cloud.
    private func sendTuyaCommands(_ deviceID: String, _ commands: [TuyaCommand]) {
        guard tuyaClient != nil, !isDemo, !commands.isEmpty else { return }
        let hub = self.hub
        Task {
            if await hub.send(deviceID, commands) { return }
            guard let client = tuyaClient else { return }
            do { try await client.send(deviceID, commands) } catch { lastError = error.localizedDescription }
        }
    }

    private func mutateRoom(_ id: String, _ change: (inout HueRoom) -> Void) {
        guard let i = rooms.firstIndex(where: { $0.id == id }) else { return }
        change(&rooms[i])
    }

    private func mutateLight(_ roomID: String, _ lightID: String, _ change: (inout HueLight) -> Void) {
        mutateRoom(roomID) { room in
            guard let j = room.lights.firstIndex(where: { $0.id == lightID }) else { return }
            change(&room.lights[j])
        }
    }

    func setAll(on: Bool) {
        for room in rooms { setRoom(room.id, on: on) }
    }

    func setRoom(_ id: String, on: Bool) {
        touch()
        mutateRoom(id) { room in for j in room.lights.indices { room.lights[j].isOn = on } }
        guard let room = findRoom(id) else { return }
        let hue = room.lights.filter { $0.source == .hue }
        if let g = room.groupedLightID, !hue.isEmpty {
            sendHue { try await $0.putGroupedLight(g, ["on": ["on": on]]) }
        } else {
            for l in hue { sendHue { try await $0.putLight(l.id, ["on": ["on": on]]) } }
        }
        for l in room.lights where l.source == .tuya { sendTuya(l, TuyaCommands.power(l, on: on)) }
    }

    /// Sets every light in the room to `value` (0...100). Pass `commit: true` to send it.
    func setRoomBrightness(_ id: String, _ value: Double, commit: Bool = false) {
        touch()
        let v = max(value, 1)
        mutateRoom(id) { room in
            for j in room.lights.indices { room.lights[j].brightness = v; room.lights[j].isOn = true }
        }
        guard commit, let room = findRoom(id) else { return }
        let hue = room.lights.filter { $0.source == .hue }
        if let g = room.groupedLightID, !hue.isEmpty {
            sendHue { try await $0.putGroupedLight(g, ["on": ["on": true], "dimming": ["brightness": v]]) }
        } else {
            for l in hue { sendHue { try await $0.putLight(l.id, ["on": ["on": true], "dimming": ["brightness": v]]) } }
        }
        for l in room.lights where l.source == .tuya { sendTuya(l, TuyaCommands.brightness(l, percent: v)) }
    }

    func setLight(_ lightID: String, in roomID: String, on: Bool) {
        touch()
        mutateLight(roomID, lightID) { $0.isOn = on }
        guard let l = light(lightID, in: roomID) else { return }
        switch l.source {
        case .hue: sendHue { try await $0.putLight(lightID, ["on": ["on": on]]) }
        case .tuya: sendTuya(l, TuyaCommands.power(l, on: on))
        }
    }

    func setLightBrightness(_ lightID: String, in roomID: String, _ value: Double, commit: Bool = false) {
        touch()
        let v = max(value, 1)
        mutateLight(roomID, lightID) { $0.brightness = v; $0.isOn = true }
        guard commit, let l = light(lightID, in: roomID) else { return }
        switch l.source {
        case .hue: sendHue { try await $0.putLight(lightID, ["on": ["on": true], "dimming": ["brightness": v]]) }
        case .tuya: sendTuya(l, TuyaCommands.brightness(l, percent: v))
        }
    }

    func setLightColor(_ lightID: String, in roomID: String, _ color: Color, commit: Bool = false) {
        touch()
        let xy = ColorMath.xy(for: color)
        mutateLight(roomID, lightID) { $0.xy = xy; $0.isWhiteMode = false; $0.isOn = true }
        guard commit, let l = light(lightID, in: roomID) else { return }
        switch l.source {
        case .hue: sendHue { try await $0.putLight(lightID, ["on": ["on": true], "color": ["xy": ["x": xy.x, "y": xy.y]]]) }
        case .tuya: sendTuya(l, TuyaCommands.color(l, color: color))
        }
    }

    func setLightTemperature(_ lightID: String, in roomID: String, mirek: Int, commit: Bool = false) {
        touch()
        let m = min(max(mirek, 153), 500)
        mutateLight(roomID, lightID) { $0.mirek = m; $0.isWhiteMode = true; $0.isOn = true }
        guard commit, let l = light(lightID, in: roomID) else { return }
        switch l.source {
        case .hue: sendHue { try await $0.putLight(lightID, ["on": ["on": true], "color_temperature": ["mirek": m]]) }
        case .tuya: sendTuya(l, TuyaCommands.temperature(l, mirek: m))
        }
    }

    // MARK: Climate (air conditioners)

    func findClimate(_ id: String) -> ClimateDevice? { climate.first { $0.id == id } }

    private func mutateClimate(_ id: String, _ change: (inout ClimateDevice) -> Void) {
        guard let i = climate.firstIndex(where: { $0.id == id }) else { return }
        change(&climate[i])
    }

    private func sendClimate(_ device: ClimateDevice, _ commands: [TuyaCommand]) {
        sendTuyaCommands(device.deviceID, commands)
    }

    func setClimatePower(_ id: String, on: Bool) {
        touch()
        mutateClimate(id) { $0.isOn = on }
        if let d = findClimate(id) { sendClimate(d, ClimateCommands.power(d, on: on)) }
    }

    /// Changes the target temperature on screen at once and sends it once the user stops tapping.
    func setClimateTarget(_ id: String, _ temp: Double) {
        touch()
        mutateClimate(id) { $0.target = min(max(temp, $0.minTemp), $0.maxTemp) }
        climateTasks[id]?.cancel()
        climateTasks[id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled, let self, let d = self.findClimate(id) else { return }
            self.sendClimate(d, ClimateCommands.target(d, temp: d.target))
        }
    }

    func setClimateMode(_ id: String, _ mode: String) {
        touch()
        mutateClimate(id) { $0.mode = mode }
        if let d = findClimate(id) { sendClimate(d, ClimateCommands.mode(d, mode: mode)) }
    }

    func setClimateFan(_ id: String, _ speed: String) {
        touch()
        mutateClimate(id) { $0.fan = speed }
        if let d = findClimate(id) { sendClimate(d, ClimateCommands.fan(d, speed: speed)) }
    }

    func recall(_ scene: HueScene, in roomID: String) {
        touch()
        if isDemo { mutateRoom(roomID) { room in for j in room.lights.indices { room.lights[j].isOn = true } } }
        sendHue { try await $0.recallScene(scene.id) }
    }
}
