import SwiftUI
import Observation

@Observable
@MainActor
final class HueStore {
    enum State: Equatable {
        case needsSetup
        case connected
    }

    private(set) var rooms: [HueRoom] = []
    private(set) var state: State = .needsSetup
    private(set) var isDemo = false
    private(set) var bridgeHost: String?
    var lastError: String?

    private var client: HueClient?
    private var pollTask: Task<Void, Never>?
    private var lastInteraction = Date.distantPast
    private var lastSent: [String: Date] = [:]

    private static let hostKey = "bridgeHost"
    private static let keyAccount = "appKey"

    init(demo: Bool = false) {
        if demo {
            isDemo = true
            rooms = DemoData.rooms
            state = .connected
            bridgeHost = "Demo Bridge"
        }
    }

    /// Demo mode with `-demo`; otherwise resume a saved bridge pairing if there is one.
    static func make() -> HueStore {
        if CommandLine.arguments.contains("-demo") { return HueStore(demo: true) }
        let store = HueStore()
        store.restore()
        return store
    }

    // MARK: Lookup

    func findRoom(_ id: String) -> HueRoom? { rooms.first { $0.id == id } }

    func light(_ id: String, in roomID: String) -> HueLight? {
        findRoom(roomID)?.lights.first { $0.id == id }
    }

    var anyOn: Bool { rooms.contains { $0.isOn } }

    // MARK: Connection

    func useDemo() {
        isDemo = true
        rooms = DemoData.rooms
        state = .connected
        bridgeHost = "Demo Bridge"
    }

    private func restore() {
        guard let host = UserDefaults.standard.string(forKey: Self.hostKey),
              let key = Keychain.get(Self.keyAccount) else { return }
        connect(host: host, key: key)
    }

    private func connect(host: String, key: String) {
        client = HueClient(host: host, appKey: key)
        bridgeHost = host
        state = .connected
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
        connect(host: host, key: key)
    }

    func disconnect() {
        pollTask?.cancel()
        client = nil
        rooms = []
        isDemo = false
        bridgeHost = nil
        UserDefaults.standard.removeObject(forKey: Self.hostKey)
        Keychain.delete(Self.keyAccount)
        state = .needsSetup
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

    func refresh() async {
        guard let client else { return }
        // Don't fight the user's finger: skip refreshes right after an edit.
        guard Date().timeIntervalSince(lastInteraction) > 2 else { return }
        do {
            let snap = try await client.snapshot()
            rooms = snap.toRooms()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: Commands

    private func touch() { lastInteraction = Date() }

    /// Live drags send to the bridge as they go, but no faster than `interval` per target
    /// (the bridge handles ~10 light commands/s and ~1 group command/s).
    private func due(_ key: String, every interval: TimeInterval) -> Bool {
        let now = Date()
        if let last = lastSent[key], now.timeIntervalSince(last) < interval { return false }
        lastSent[key] = now
        return true
    }

    private func send(_ work: @escaping (HueClient) async throws -> Void) {
        guard let client, !isDemo else { return }
        Task {
            do { try await work(client) } catch { lastError = error.localizedDescription }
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
        if let g = room.groupedLightID {
            send { try await $0.putGroupedLight(g, ["on": ["on": on]]) }
        } else {
            for l in room.lights { send { try await $0.putLight(l.id, ["on": ["on": on]]) } }
        }
    }

    /// Sets every light in the room to `value` (0...100). Pass `commit: true` to send it to the bridge.
    func setRoomBrightness(_ id: String, _ value: Double, commit: Bool = false) {
        touch()
        let v = max(value, 1)
        mutateRoom(id) { room in
            for j in room.lights.indices { room.lights[j].brightness = v; room.lights[j].isOn = true }
        }
        guard let room = findRoom(id), commit || due("room-\(id)", every: 0.25) else { return }
        let body: [String: Any] = ["on": ["on": true], "dimming": ["brightness": v], "dynamics": ["duration": 100]]
        if let g = room.groupedLightID {
            send { try await $0.putGroupedLight(g, body) }
        } else {
            for l in room.lights { send { try await $0.putLight(l.id, body) } }
        }
    }

    func setLight(_ lightID: String, in roomID: String, on: Bool) {
        touch()
        mutateLight(roomID, lightID) { $0.isOn = on }
        send { try await $0.putLight(lightID, ["on": ["on": on]]) }
    }

    func setLightBrightness(_ lightID: String, in roomID: String, _ value: Double, commit: Bool = false) {
        touch()
        let v = max(value, 1)
        mutateLight(roomID, lightID) { $0.brightness = v; $0.isOn = true }
        if commit || due("light-\(lightID)", every: 0.1) {
            send { try await $0.putLight(lightID, ["on": ["on": true], "dimming": ["brightness": v], "dynamics": ["duration": 100]]) }
        }
    }

    func setLightColor(_ lightID: String, in roomID: String, _ color: Color, commit: Bool = false) {
        touch()
        let xy = ColorMath.xy(for: color)
        mutateLight(roomID, lightID) { $0.xy = xy; $0.isWhiteMode = false; $0.isOn = true }
        if commit || due("light-\(lightID)", every: 0.1) {
            send { try await $0.putLight(lightID, ["on": ["on": true], "color": ["xy": ["x": xy.x, "y": xy.y]], "dynamics": ["duration": 100]]) }
        }
    }

    func setLightTemperature(_ lightID: String, in roomID: String, mirek: Int, commit: Bool = false) {
        touch()
        let m = min(max(mirek, 153), 500)
        mutateLight(roomID, lightID) { $0.mirek = m; $0.isWhiteMode = true; $0.isOn = true }
        if commit || due("light-\(lightID)", every: 0.1) {
            send { try await $0.putLight(lightID, ["on": ["on": true], "color_temperature": ["mirek": m], "dynamics": ["duration": 100]]) }
        }
    }

    func recall(_ scene: HueScene, in roomID: String) {
        touch()
        if isDemo { mutateRoom(roomID) { room in for j in room.lights.indices { room.lights[j].isOn = true } } }
        send { try await $0.recallScene(scene.id) }
    }
}
