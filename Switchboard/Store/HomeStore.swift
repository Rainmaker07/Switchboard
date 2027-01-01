import SwiftUI
import Observation

/// Holds every room and device from all connected services and routes commands.
///
/// Each service has its own source of truth (`hueRooms`, `tuyaDevices`, `switchBotDevices`). `compose()` builds
/// what the screens show from them and from the user's own `layout`. A command updates the source at once and is
/// "held" for a few seconds, so that a reading taken before the device caught up can't flip the screen back.
///
/// The services live in their own files: HomeStore+Hue, +Tuya and +SwitchBot. Widgets and Siri use this class too.
@Observable
@MainActor
final class HomeStore {
    enum State: Equatable {
        case needsSetup
        case connected
    }

    /// The store of the running app, for Siri and Shortcuts.
    static weak var shared: HomeStore?

    // What the screens show
    /// Rooms, then zones. A zone repeats lights that also belong to a room.
    internal(set) var rooms: [Room] = []
    internal(set) var climate: [ClimateDevice] = []
    internal(set) var fans: [Fan] = []
    internal(set) var accessories: [Accessory] = []
    internal(set) var timers: [OffTimer] = []
    internal(set) var isDemo = false
    internal(set) var bridgeHost: String?
    internal(set) var tuyaAccount: String?
    /// How many Smart Life devices are controlled directly over the home network, and how many could be.
    internal(set) var localDeviceCount = 0
    internal(set) var localCapableCount = 0

    var layout = HomeLayout() {
        didSet {
            guard layout != oldValue else { return }
            if !isDemo { Keychain.encode(layout, for: Self.layoutKey) }
            compose()
        }
    }

    /// The own scene whose editor is open.
    var editingScene: CustomScene?
    var commandError: String?
    var hueError: String?
    /// The Smart Life cloud's last problem.
    var tuyaError: String?
    @ObservationIgnored var commandErrorDate = Date.distantPast

    // Hue
    var hueClient: HueClient?
    @ObservationIgnored var hueRooms: [Room] = []
    @ObservationIgnored var hueLayout: HueLayout?
    @ObservationIgnored var lastLayoutFetch = Date.distantPast
    @ObservationIgnored var lastHueFetch = Date.distantPast
    @ObservationIgnored var hueDirty = false
    @ObservationIgnored var hueOffline: Set<String> = []
    @ObservationIgnored var lastOfflineFetch = Date.distantPast
    @ObservationIgnored var hueFailures = 0
    @ObservationIgnored var lastRelocation = Date.distantPast
    @ObservationIgnored var eventTask: Task<Void, Never>?
    @ObservationIgnored var eventsAlive = false
    @ObservationIgnored var hueOutbox: Outbox<[String: Any]>?

    // Smart Life
    var tuyaClient: TuyaClient?
    @ObservationIgnored var tuyaDevices: [TuyaDevice] = []
    @ObservationIgnored var hub = TuyaLocalHub()
    @ObservationIgnored var hubReady: Task<Void, Never>?
    @ObservationIgnored var dpMaps: [String: [String: Int]] = [:]
    @ObservationIgnored var dpMapsTried: Set<String> = []
    @ObservationIgnored var specs: [String: TuyaSpec] = [:]
    @ObservationIgnored var discoveryTask: Task<Void, Never>?
    @ObservationIgnored var lastDiscovery = Date.distantPast
    /// Grows while devices stay missing, so the network isn't searched over and over.
    @ObservationIgnored var discoveryInterval = HomeStore.firstDiscoveryInterval
    @ObservationIgnored var lastLocalPoll = Date.distantPast
    @ObservationIgnored var lastTuyaFetch = Date.distantPast
    @ObservationIgnored var forceCloud = false
    @ObservationIgnored var localPollInFlight = false
    @ObservationIgnored var tuyaHolds: [String: (values: [String: JSONValue], until: Date)] = [:]
    @ObservationIgnored var tuyaOutboxes: [String: Outbox<[TuyaCommand]>] = [:]
    /// Target temperatures that wait for the user to stop tapping.
    @ObservationIgnored var climateTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var climatePending: [String: (deviceID: String, commands: [TuyaCommand])] = [:]

    // SwitchBot
    @ObservationIgnored var switchBotClient: SwitchBotClient?
    @ObservationIgnored var switchBotDevices: [SwitchBotDevice] = []
    /// Lights and plugs from SwitchBot, or the sample ones of the demo.
    @ObservationIgnored var extraLights: [Light] = []
    @ObservationIgnored var switchBotOutbox: Outbox<SwitchBotCommand>?

    /// Lights that were just told to do something (Hue and SwitchBot).
    @ObservationIgnored var lightHolds: [String: (light: Light, until: Date)] = [:]
    @ObservationIgnored var pollTask: Task<Void, Never>?
    @ObservationIgnored var refreshTask: Task<Void, Never>?
    @ObservationIgnored var hueTask: Task<Void, Never>?
    @ObservationIgnored var tuyaTask: Task<Void, Never>?
    /// Refreshes what another store looks after (SwitchBot), so that "refresh" means everything.
    @ObservationIgnored var alsoRefresh: (@MainActor () async -> Void)?
    /// Missed status readings in a row, for each SwitchBot device.
    @ObservationIgnored var switchBotMisses: [String: Int] = [:]
    /// Writes the saved state, in order and off the main thread.
    nonisolated static let disk = DispatchQueue(label: "home.state", qos: .utility)
    @ObservationIgnored var cacheTask: Task<Void, Never>?
    /// When the restored state was saved.
    @ObservationIgnored private(set) var cacheDate = Date.distantPast
    #if !WIDGET
    @ObservationIgnored private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    #endif

    nonisolated static let hostKey = "bridgeHost"
    nonisolated static let bridgeIDKey = "bridgeID"
    nonisolated static let keyAccount = "appKey"
    nonisolated static let tuyaIDKey = "tuyaAccessID"
    nonisolated static let tuyaRegionKey = "tuyaRegion"
    nonisolated static let tuyaUIDKey = "tuyaUID"
    nonisolated static let tuyaSecretAccount = "tuyaSecret"
    nonisolated static let tuyaDevicesAccount = "tuyaDevices"
    nonisolated static let dpMapsKey = "tuyaDPMaps"
    nonisolated static let specsKey = "tuyaSpecs2"
    nonisolated static let addressesKey = "tuyaAddresses"
    nonisolated static let switchBotTokenAccount = "switchBotToken"
    nonisolated static let switchBotSecretAccount = "switchBotSecret"
    nonisolated static let layoutKey = "homeLayout"
    nonisolated static let cacheKey = "homeCache"
    nonisolated static let timersKey = "offTimers"

    static let tuyaRoomID = "tuya-room"
    static let switchBotRoomID = "switchbot-room"
    static let holdTime: TimeInterval = 6
    static let firstDiscoveryInterval: TimeInterval = 60

    init(demo: Bool = false) {
        if demo { useDemo() }
    }

    /// Demo mode with `-demo`; otherwise resume the saved connections.
    static func make() -> HomeStore {
        let store = HomeStore(demo: CommandLine.arguments.contains("-demo"))
        if !store.isDemo {
            Keychain.migrate(
                settings: [hostKey, bridgeIDKey, tuyaIDKey, tuyaRegionKey, tuyaUIDKey, dpMapsKey, addressesKey,
                           Thermometer.listKey],
                secrets: [keyAccount, tuyaSecretAccount, tuyaDevicesAccount, switchBotTokenAccount, switchBotSecretAccount])
            store.restore()
        }
        shared = store
        return store
    }

    var state: State { isDemo || hueClient != nil || tuyaClient != nil ? .connected : .needsSetup }
    var hueConnected: Bool { hueClient != nil }
    var tuyaConnected: Bool { tuyaClient != nil }

    /// What to show on the main screens. A cloud problem doesn't matter while every device answers locally.
    var lastError: String? {
        let allLocal = localDeviceCount > 0 && localDeviceCount >= tuyaDevices.filter(Self.isControllable).count
        return commandError ?? hueError ?? (allLocal ? nil : tuyaError)
    }

    func showCommandError(_ error: Error?) {
        commandError = error?.localizedDescription
        commandErrorDate = Date()
    }

    // MARK: Lookup

    var realRooms: [Room] { rooms.filter { $0.kind != .zone } }
    var zones: [Room] { rooms.filter { $0.kind == .zone } }
    var allLights: [Light] { realRooms.flatMap(\.lights) }

    func findRoom(_ id: String) -> Room? { rooms.first { $0.id == id } }
    func findClimate(_ id: String) -> ClimateDevice? { climate.first { $0.id == id } }
    func findFan(_ id: String) -> Fan? { fans.first { $0.id == id } }
    func findAccessory(_ id: String) -> Accessory? { accessories.first { $0.id == id } }

    func light(_ id: String) -> Light? {
        for room in rooms { if let l = room.lights.first(where: { $0.id == id }) { return l } }
        return nil
    }

    func light(_ id: String, in roomID: String) -> Light? {
        findRoom(roomID)?.lights.first { $0.id == id }
    }

    var anyOn: Bool { rooms.contains { $0.isOn } }

    // MARK: Demo

    func useDemo() {
        isDemo = true
        layout = DemoData.layout
        hueRooms = DemoData.rooms
        extraLights = DemoData.extraLights
        climate = DemoData.climate
        fans = DemoData.fans
        accessories = DemoData.accessories
        bridgeHost = "Demo Bridge"
        compose()
    }

    func leaveDemo() {
        guard isDemo else { return }
        hueRooms = []
        extraLights = []
        climate = []
        fans = []
        accessories = []
        timers = []
        bridgeHost = nil
        layout = HomeLayout()
        isDemo = false
        layout = Keychain.decode(HomeLayout.self, Self.layoutKey) ?? HomeLayout()
        compose()
    }

    // MARK: Saved state

    /// What the bridge and SwitchBot last said, so that the app and its widgets have something to show at once.
    private struct Cache: Codable {
        var hueRooms: [Room]
        var switchBotDevices: [SwitchBotDevice]
        var switchBotLights: [Light]
        var accessories: [Accessory]
        var date: Date?
    }

    /// Brings back the saved connections and the last known state. Nothing is sent or fetched yet.
    func restore() {
        layout = Keychain.decode(HomeLayout.self, Self.layoutKey) ?? HomeLayout()
        timers = Keychain.decode([OffTimer].self, Self.timersKey) ?? []
        let cache = Keychain.decode(Cache.self, Self.cacheKey)
        cacheDate = cache?.date ?? .distantPast
        if let host = Keychain.get(Self.hostKey), let key = Keychain.get(Self.keyAccount) {
            hueRooms = cache?.hueRooms ?? []
            openHue(host: host, key: key)
        }
        if let id = Keychain.get(Self.tuyaIDKey), let secret = Keychain.get(Self.tuyaSecretAccount),
           let uid = Keychain.get(Self.tuyaUIDKey),
           let region = TuyaRegion(rawValue: Keychain.get(Self.tuyaRegionKey) ?? "") {
            tuyaClient = TuyaClient(config: TuyaConfig(accessID: id, accessSecret: secret, region: region, uid: uid))
            tuyaAccount = uid
            restoreTuyaCache()
        }
        if let client = SwitchBotClient.saved {
            openSwitchBot(client)
            switchBotDevices = cache?.switchBotDevices ?? []
            extraLights = cache?.switchBotLights ?? []
            accessories = cache?.accessories ?? []
        }
        compose()
    }

    /// Saves the current state for the next launch and for the widgets.
    /// With `waiting` it is stored when this returns, as needed before the app or a widget is put to sleep.
    func saveCache(waiting: Bool = true) {
        cacheTask?.cancel()
        cacheTask = nil
        guard !isDemo else { return }
        let cache = Cache(hueRooms: hueRooms, switchBotDevices: switchBotDevices,
                          switchBotLights: extraLights, accessories: accessories, date: Date())
        let devices = tuyaDevices
        let write = {
            Keychain.encode(cache, for: Self.cacheKey)
            if !devices.isEmpty { Keychain.encode(devices, for: Self.tuyaDevicesAccount) }
        }
        if waiting { Self.disk.sync(execute: write) } else { Self.disk.async(execute: write) }
    }

    private func saveCacheSoon() {
        guard !isDemo, cacheTask == nil, pollTask != nil else { return }
        cacheTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if !Task.isCancelled { self?.saveCache(waiting: false) }
        }
    }

    // MARK: Building the rooms

    /// Builds what the screens show. Only assigns on a real change, so idle polls don't redraw anything.
    func compose() {
        var all = hueRooms.filter { $0.kind != .zone }
        all += layout.rooms.map { Room(id: $0.id, name: $0.name, archetype: $0.archetype, lights: [], scenes: [], kind: .custom) }

        // Lights the bridge has no room for can be put anywhere, just like those of other brands.
        var loose: [Light] = []
        if let i = all.firstIndex(where: { $0.id == HueSnapshot.unsortedID }) {
            loose = all[i].lights.filter { layout.placement[$0.id] != nil }
            all[i].lights.removeAll { layout.placement[$0.id] != nil }
        }
        loose += tuyaDevices.flatMap(\.lights) + extraLights
        for light in loose {
            if let room = layout.placement[light.id], let i = all.firstIndex(where: { $0.id == room }) {
                all[i].lights.append(light)
            } else {
                let (id, name) = light.source == .tuya ? (Self.tuyaRoomID, "Smart Life lights")
                    : light.source == .switchBot ? (Self.switchBotRoomID, "SwitchBot lights") : (HueSnapshot.unsortedID, "Other lights")
                if let i = all.firstIndex(where: { $0.id == id }) { all[i].lights.append(light) } else {
                    all.append(Room(id: id, name: name, archetype: "other", lights: [light], scenes: [], kind: .unsorted))
                }
            }
        }
        all.removeAll { $0.kind == .unsorted && $0.lights.isEmpty }
        if !layout.roomOrder.isEmpty {
            let place = Dictionary(layout.roomOrder.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { a, _ in a })
            let count = layout.roomOrder.count
            all = all.enumerated().sorted { (place[$0.element.id] ?? count + $0.offset) < (place[$1.element.id] ?? count + $1.offset) }.map(\.element)
        }
        all += hueRooms.filter { $0.kind == .zone }

        if !layout.names.isEmpty {
            for i in all.indices {
                if let name = layout.names[all[i].id] { all[i].name = name }
                for j in all[i].lights.indices { if let name = layout.names[all[i].lights[j].id] { all[i].lights[j].name = name } }
            }
        }
        var changed = rooms != all
        if changed { rooms = all }

        if !isDemo {
            var devices = tuyaDevices.filter(\.isClimate).compactMap { $0.toClimate(spec: specs[$0.id]) }
            for i in devices.indices { if let name = layout.names[devices[i].id] { devices[i].name = name } }
            if climate != devices { climate = devices; changed = true }
            var motors = tuyaDevices.compactMap { $0.toFan(spec: specs[$0.id]) }
            for i in motors.indices { if let name = layout.names[motors[i].id] { motors[i].name = name } }
            if fans != motors { fans = motors; changed = true }
        }
        if changed { saveCacheSoon() }
    }

    // MARK: Lifecycle

    func startPolling() {
        guard hueClient != nil || tuyaClient != nil || switchBotClient != nil else { return }
        if pollTask == nil {
            pollTask = Task { [weak self] in
                while !Task.isCancelled {
                    self?.refreshWhatIsIdle()
                    self?.runDueTimers()
                    self?.reviewTimers()
                    try? await Task.sleep(nanoseconds: 1_000_000_000)  // each source decides if it is due
                }
            }
        }
        startEvents()
    }

    func stopPollingIfIdle() {
        if hueClient == nil && tuyaClient == nil && switchBotClient == nil { pollTask?.cancel(); pollTask = nil }
    }

    /// Stops all network activity while the app is in the background.
    func suspend() {
        pollTask?.cancel()
        pollTask = nil
        eventTask?.cancel()
        eventTask = nil
        eventsAlive = false
        saveCache()
        #if !WIDGET
        // Ask iOS for a little time, so that a change made just before leaving the app still goes out.
        endBackgroundTask()
        backgroundTask = UIApplication.shared.beginBackgroundTask { [weak self] in
            MainActor.assumeIsolated { self?.endBackgroundTask() }
        }
        let mine = backgroundTask
        Task {
            await finishSending()
            if mine == backgroundTask { endBackgroundTask() }
        }
        #endif
    }

    #if !WIDGET
    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
    #endif

    /// Returns once every command has gone out, then lets go of the devices.
    func finishSending() async {
        for id in Array(climatePending.keys) { sendPendingTarget(id) }
        await hueOutbox?.flush()
        for outbox in Array(tuyaOutboxes.values) { await outbox.flush() }
        await switchBotOutbox?.flush()
        await hub.closeAll()
    }

    /// Starts again when the app is back in front, with fresh data.
    func activate() async {
        guard !isDemo else { return }
        startPolling()
        await refreshAll()
    }

    // MARK: Refresh

    /// Refreshes everything now, including the Smart Life cloud (app opened, or pull-to-refresh).
    func refreshAll() async {
        guard !isDemo else { return }
        if Date().timeIntervalSince(lastTuyaFetch) > 30 { forceCloud = true }
        hueDirty = true
        hueLayout = nil
        lastOfflineFetch = .distantPast
        discoveryInterval = Self.firstDiscoveryInterval
        let others = Task { await alsoRefresh?() }
        await refresh()
        startDiscovery()
        await others.value
    }

    /// Runs one refresh at a time; a second caller waits for the first, then runs its own.
    func refresh() async {
        while let running = refreshTask { await running.value }
        let task = Task {
            await performRefresh()
            refreshTask = nil
        }
        refreshTask = task
        await task.value
    }

    /// One quick look at the devices in the home network, for widgets. Leaves the clouds and their quotas alone.
    func refreshLocally() async {
        guard !isDemo else { return }
        lastOfflineFetch = Date()
        async let hue: Void = refreshHue()
        await hubReady?.value
        await pollLocal()
        await hue
        await hub.closeAll()
        saveCache()
    }

    private func performRefresh() async {
        guard !isDemo else { return }
        expireCommandError()
        async let hue: Void = refreshHueOnce()
        await refreshTuyaOnce()
        await hue
    }

    /// For the poll loop: each service that isn't still busy gets its turn, so a slow one holds up nobody.
    private func refreshWhatIsIdle() {
        guard !isDemo else { return }
        expireCommandError()
        if hueTask == nil { Task { await refreshHueOnce() } }
        if tuyaTask == nil { Task { await refreshTuyaOnce() } }
    }

    private func expireCommandError() {
        if commandError != nil, Date().timeIntervalSince(commandErrorDate) > 15 { commandError = nil }
    }

    private func refreshHueOnce() async {
        while let running = hueTask { await running.value }
        let task = Task {
            await refreshHue()
            hueTask = nil
        }
        hueTask = task
        await task.value
    }

    private func refreshTuyaOnce() async {
        while let running = tuyaTask { await running.value }
        let task = Task {
            await refreshTuya()
            tuyaTask = nil
        }
        tuyaTask = task
        await task.value
    }
}
