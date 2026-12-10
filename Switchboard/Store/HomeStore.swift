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
    private(set) var isDemo = false
    private(set) var bridgeHost: String?
    private(set) var tuyaAccount: String?
    var lastError: String?

    private var hueClient: HueClient?
    private var tuyaClient: TuyaClient?
    private var hueRooms: [HueRoom] = []
    private var tuyaLights: [HueLight] = []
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

    /// Tuya's cloud has API-call quotas, so it is polled much less often than the local Hue Bridge.
    private static let tuyaPollInterval: TimeInterval = 60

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
        bridgeHost = "Demo Bridge"
    }

    func leaveDemo() {
        isDemo = false
        rooms = []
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
        tuyaLights = devices.filter(\.isLight).map { $0.toLight() }
        lastTuyaFetch = Date()
        rebuild()
        startPolling()
    }

    func disconnectTuya() {
        tuyaClient = nil
        tuyaAccount = nil
        tuyaLights = []
        let d = UserDefaults.standard
        [Self.tuyaIDKey, Self.tuyaRegionKey, Self.tuyaUIDKey].forEach { d.removeObject(forKey: $0) }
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

    /// Combines the Hue rooms with all Tuya lights (which sit in one "Tuya lights" room).
    private func rebuild() {
        guard !isDemo else { return }
        var all = hueRooms
        if !tuyaLights.isEmpty {
            all.append(HueRoom(id: Self.tuyaRoomID, name: "Tuya lights", archetype: "other",
                               groupedLightID: nil, lights: tuyaLights, scenes: []))
        }
        rooms = all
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
        if let tuyaClient, Date().timeIntervalSince(lastTuyaFetch) >= Self.tuyaPollInterval {
            lastTuyaFetch = Date()
            do {
                tuyaLights = try await tuyaClient.devices().filter(\.isLight).map { $0.toLight() }
                lastError = nil
            } catch {
                lastError = error.localizedDescription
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
        guard let tuyaClient, !isDemo, let id = light.tuya?.deviceID, !commands.isEmpty else { return }
        Task {
            do { try await tuyaClient.send(id, commands) } catch { lastError = error.localizedDescription }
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

    func recall(_ scene: HueScene, in roomID: String) {
        touch()
        if isDemo { mutateRoom(roomID) { room in for j in room.lights.indices { room.lights[j].isOn = true } } }
        sendHue { try await $0.recallScene(scene.id) }
    }
}
