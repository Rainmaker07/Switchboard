import AppIntents
import WidgetKit

/// The way into the home for widgets, Control Center, Siri and Shortcuts.
@MainActor
enum HomeSession {
    /// The running app's store or, in a widget, one brought back from the saved state.
    static func store() -> HomeStore {
        if let shared = HomeStore.shared { return shared }
        let store = HomeStore()
        store.restore()
        return store
    }

    /// Does something and waits until every command has gone out.
    static func perform(_ action: (HomeStore) async throws -> Void) async throws {
        let store = store()
        store.commandError = nil
        try await action(store)
        await store.finishSending()
        store.saveCache()
        if let message = store.commandError { throw IntentError.failed(message) }
        #if !WIDGET
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }
}

enum IntentError: Error, CustomLocalizedStringResourceConvertible {
    case failed(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .failed(let message): return "\(message)"
        }
    }
}

extension HomeStore {
    /// Commands to something unreachable go nowhere, so Siri mustn't claim they worked. The saved state may
    /// be old, so it looks once more before giving up.
    func requireReachable(_ id: String) async throws {
        if let item = item(id), item.online { return }
        await refreshAll()
        guard let item = item(id) else { throw IntentError.failed("This room or device no longer exists.") }
        guard item.online else { throw IntentError.failed("\(item.name) is offline.") }
    }
}

// MARK: What can be chosen

/// A room, light, plug, air conditioner, fan or other device that can be switched.
struct HomeEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Room or Device"
    static let defaultQuery = HomeEntityQuery()

    let id: String
    let name: String
    let detail: String
    let symbol: String

    init(_ item: HomeItem) {
        id = item.id
        name = item.name
        detail = item.kind == .room ? "Room" : ""
        symbol = item.symbol
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(detail)", image: .init(systemName: symbol))
    }
}

struct HomeEntityQuery: EntityStringQuery {
    @MainActor private var all: [HomeEntity] { HomeSession.store().items.filter { $0.isOn != nil }.map(HomeEntity.init) }

    func entities(for identifiers: [String]) async throws -> [HomeEntity] {
        let store = await HomeSession.store()
        return await MainActor.run { identifiers.compactMap { id in store.item(id).map(HomeEntity.init) } }
    }

    func entities(matching string: String) async throws -> [HomeEntity] {
        await all.filter { $0.name.localizedCaseInsensitiveContains(string) }
    }

    func suggestedEntities() async throws -> [HomeEntity] { await all }
}

/// A scene made in this app, or one of a Hue room.
struct SceneEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Scene"
    static let defaultQuery = SceneEntityQuery()

    let id: String
    let name: String
    let room: String
    let symbol: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(room)", image: .init(systemName: symbol))
    }
}

struct SceneEntityQuery: EntityStringQuery {
    @MainActor private var all: [SceneEntity] {
        let store = HomeSession.store()
        return store.layout.scenes.map { SceneEntity(id: $0.id, name: $0.name, room: "My scenes", symbol: $0.symbol) }
            + store.rooms.flatMap { room in
                room.scenes.map { SceneEntity(id: "\(room.id)/\($0.id)", name: $0.name, room: room.name, symbol: $0.symbol) }
            }
    }

    func entities(for identifiers: [String]) async throws -> [SceneEntity] { await all.filter { identifiers.contains($0.id) } }

    func entities(matching string: String) async throws -> [SceneEntity] {
        await all.filter { "\($0.name) \($0.room)".localizedCaseInsensitiveContains(string) }
    }

    func suggestedEntities() async throws -> [SceneEntity] { await all }
}

// MARK: What can be done

/// Used by the switches in widgets and Control Center.
struct SwitchIntent: SetValueIntent {
    static let title: LocalizedStringResource = "Switch"
    static let isDiscoverable = false

    @Parameter(title: "Room or Device") var target: HomeEntity
    @Parameter(title: "On") var value: Bool

    init() {}
    init(_ target: HomeEntity, on: Bool = false) {
        self.target = target
        value = on
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        try await HomeSession.perform {
            try await $0.requireReachable(target.id)
            $0.setPower(target.id, on: value)
        }
        return .result()
    }
}

struct AllLightsIntent: SetValueIntent {
    static let title: LocalizedStringResource = "Turn All Lights On or Off"
    static let description = IntentDescription("Switches every light in your home. Plugs are left alone.")

    @Parameter(title: "On") var value: Bool

    static var parameterSummary: some ParameterSummary { Summary("Turn all lights on: \(\.$value)") }

    init() {}
    init(on: Bool) { value = on }

    @MainActor
    func perform() async throws -> some IntentResult {
        try await HomeSession.perform { $0.setAll(on: value) }
        return .result()
    }
}

struct RunSceneIntent: AppIntent {
    static let title: LocalizedStringResource = "Run Scene"
    static let description = IntentDescription("Starts one of your own scenes, or a scene of a Hue room.")

    @Parameter(title: "Scene") var scene: SceneEntity

    static var parameterSummary: some ParameterSummary { Summary("Run \(\.$scene)") }

    init() {}
    init(_ scene: SceneEntity) { self.scene = scene }

    @MainActor
    func perform() async throws -> some IntentResult {
        try await HomeSession.perform { store in
            let parts = scene.id.split(separator: "/", maxSplits: 1).map(String.init)
            if let own = store.layout.scenes.first(where: { $0.id == scene.id }) {
                store.run(own)
            } else if parts.count == 2, let hue = store.findRoom(parts[0])?.scenes.first(where: { $0.id == parts[1] }) {
                store.recall(hue, in: parts[0])
            } else {
                throw IntentError.failed("This scene no longer exists.")
            }
        }
        return .result()
    }
}

// MARK: Thermometers

struct MeterEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Thermometer"
    static let defaultQuery = MeterEntityQuery()

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", image: .init(systemName: "thermometer.medium"))
    }
}

struct MeterEntityQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [MeterEntity] {
        try await suggestedEntities().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [MeterEntity] {
        let names = await HomeSession.store().layout.names
        return (Keychain.decode([Thermometer].self, Thermometer.listKey) ?? []).map { MeterEntity(id: $0.id, name: names[$0.id] ?? $0.name) }
    }
}

enum MeterReading {
    /// The last known values, asked again if they are older than five minutes.
    static func latest(_ id: String) async -> SensorStatus? {
        let saved = Keychain.decode([String: SensorStatus].self, Thermometer.statusesKey)?[id]
        if let saved, saved.temperature != nil, saved.date.timeIntervalSinceNow > -300 { return saved }
        guard let token = Keychain.get("switchBotToken"), let secret = Keychain.get("switchBotSecret"),
              let fresh = try? await SwitchBotClient(token: token, secret: secret).status(id),
              (fresh.temperature ?? 0) != 0 || (fresh.humidity ?? 0) != 0 else { return saved }
        return fresh
    }
}
