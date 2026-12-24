import SwiftUI
import Observation

/// Holds every room and light from all connected services (Philips Hue, Tuya) and routes commands.
///
/// `hueRooms` and `tuyaDevices` are the source of truth; `rooms` and `climate` are built from them.
/// A command updates the source at once and is "held" for a few seconds, so that a reading taken
/// before the device caught up can't flip the screen back.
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
    /// How many Smart Life devices are controlled directly over the home network, and how many could be.
    private(set) var localDeviceCount = 0
    private(set) var localCapableCount = 0

    private var commandError: String?
    private var hueError: String?
    /// The Smart Life cloud's last problem.
    private(set) var tuyaError: String?

    /// What to show on the main screens. A cloud problem doesn't matter while every device answers locally.
    var lastError: String? { commandError ?? hueError ?? (allTuyaLocal ? nil : tuyaError) }

    private var allTuyaLocal: Bool {
        localDeviceCount > 0 && localDeviceCount >= climate.count + (findRoom(Self.tuyaRoomID)?.lights.count ?? 0)
    }

    // Hue
    private var hueClient: HueClient?
    @ObservationIgnored private var hueRooms: [HueRoom] = []
    @ObservationIgnored private var hueLayout: (rooms: [HueRoomDTO], scenes: [HueSceneDTO])?
    @ObservationIgnored private var lastLayoutFetch = Date.distantPast
    @ObservationIgnored private var lastHueFetch = Date.distantPast
    @ObservationIgnored private var hueDirty = false
    @ObservationIgnored private var hueOffline: Set<String> = []
    @ObservationIgnored private var lastOfflineFetch = Date.distantPast
    @ObservationIgnored private var hueFailures = 0
    @ObservationIgnored private var lastRelocation = Date.distantPast
    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private var eventsAlive = false

    // Smart Life
    private var tuyaClient: TuyaClient?
    @ObservationIgnored private var tuyaDevices: [TuyaDevice] = []
    @ObservationIgnored private var hub = TuyaLocalHub()
    @ObservationIgnored private var dpMaps: [String: [String: Int]] = [:]
    @ObservationIgnored private var dpMapsTried: Set<String> = []
    @ObservationIgnored private var specs: [String: TuyaSpec] = [:]
    @ObservationIgnored private var discoveryTask: Task<Void, Never>?
    @ObservationIgnored private var lastDiscovery = Date.distantPast
    /// Grows while devices stay missing, so the network isn't searched over and over.
    @ObservationIgnored private var discoveryInterval = HomeStore.firstDiscoveryInterval
    @ObservationIgnored private var lastLocalPoll = Date.distantPast
    @ObservationIgnored private var lastTuyaFetch = Date.distantPast
    @ObservationIgnored private var forceCloud = false
    @ObservationIgnored private var localPollInFlight = false

    // Commands
    @ObservationIgnored private var hueHolds: [String: (light: HueLight, until: Date)] = [:]
    @ObservationIgnored private var tuyaHolds: [String: (values: [String: JSONValue], until: Date)] = [:]
    @ObservationIgnored private var sendQueues: [String: Task<Void, Never>] = [:]
    /// Target temperatures that wait for the user to stop tapping.
    @ObservationIgnored private var climateTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var climatePending: [String: (deviceID: String, commands: [TuyaCommand])] = [:]
    @ObservationIgnored private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private var commandErrorDate = Date.distantPast
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    private static let hostKey = "bridgeHost"
    private static let bridgeIDKey = "bridgeID"
    private static let keyAccount = "appKey"
    private static let tuyaIDKey = "tuyaAccessID"
    private static let tuyaRegionKey = "tuyaRegion"
    private static let tuyaUIDKey = "tuyaUID"
    private static let tuyaSecretAccount = "tuyaSecret"
    /// The device list holds local keys, so it lives in the Keychain.
    private static let tuyaDevicesAccount = "tuyaDevices"
    private static let dpMapsKey = "tuyaDPMaps"
    private static let specsKey = "tuyaSpecs"
    private static let addressesKey = "tuyaAddresses"
    private static let tuyaRoomID = "tuya-room"

    /// Tuya's cloud has API-call quotas. It is only asked when the app opens, on pull-to-refresh, and every
    /// 10 minutes for devices that can't be reached over the home network. Local devices are read every 5 s.
    private static let tuyaCloudFallbackInterval: TimeInterval = 600
    private static let localPollInterval: TimeInterval = 5
    private static let holdTime: TimeInterval = 6
    private static let firstDiscoveryInterval: TimeInterval = 60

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
        guard isDemo else { return }
        isDemo = false
        rooms = []
        climate = []
        bridgeHost = nil
        compose()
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
            restoreTuyaCache()
            startPolling()
        }
    }

    /// Brings back the last device list and keys, so home network control works even if the cloud doesn't.
    private func restoreTuyaCache() {
        let d = UserDefaults.standard
        func decode<T: Decodable>(_ type: T.Type, _ data: Data?) -> T? {
            data.flatMap { try? JSONDecoder().decode(type, from: $0) }
        }
        dpMaps = decode([String: [String: Int]].self, d.data(forKey: Self.dpMapsKey)) ?? [:]
        specs = decode([String: TuyaSpec].self, d.data(forKey: Self.specsKey)) ?? [:]
        let addresses = decode([String: TuyaAddress].self, d.data(forKey: Self.addressesKey)) ?? [:]
        guard let devices = decode([TuyaDevice].self, Keychain.getData(Self.tuyaDevicesAccount)) else { return }
        load(devices: devices)
        let hub = self.hub, maps = dpMaps
        Task {
            await hub.register(devices, dpMaps: maps, addresses: addresses)
            guard hub === self.hub else { return }
            startDiscovery()
        }
    }

    /// Shows a device list without talking to anything.
    func load(devices: [TuyaDevice]) {
        tuyaDevices = devices
        localCapableCount = devices.filter(Self.isLocalCapable).count
        compose()
    }

    private static func isControllable(_ d: TuyaDevice) -> Bool { d.isLight || d.isClimate }
    private static func isLocalCapable(_ d: TuyaDevice) -> Bool { isControllable(d) && d.local_key?.utf8.count == 16 }

    private func connectHue(host: String, key: String) {
        eventTask?.cancel()
        eventTask = nil
        hueClient?.invalidate()
        hueClient = HueClient(host: host, appKey: key)
        bridgeHost = host
        hueLayout = nil
        hueFailures = 0
        lastOfflineFetch = .distantPast
        hueDirty = true
        startPolling()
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
        UserDefaults.standard.set(host, forKey: Self.hostKey)
        UserDefaults.standard.set(id, forKey: Self.bridgeIDKey)
        Keychain.set(key, for: Self.keyAccount)
        connectHue(host: host, key: key)
    }

    func disconnectHue() {
        eventTask?.cancel()
        eventTask = nil
        eventsAlive = false
        hueClient?.invalidate()
        hueClient = nil
        bridgeHost = nil
        hueRooms = []
        hueLayout = nil
        hueHolds = [:]
        hueError = nil
        commandError = nil
        UserDefaults.standard.removeObject(forKey: Self.hostKey)
        UserDefaults.standard.removeObject(forKey: Self.bridgeIDKey)
        Keychain.delete(Self.keyAccount)
        stopPollingIfIdle()
        compose()
    }

    /// Checks the credentials by listing the devices, then saves them.
    func connectTuya(_ config: TuyaConfig) async throws {
        let client = TuyaClient(config: config)
        let devices = try await client.devices()
        leaveDemo()
        let d = UserDefaults.standard
        d.set(config.accessID, forKey: Self.tuyaIDKey)
        d.set(config.region.rawValue, forKey: Self.tuyaRegionKey)
        d.set(config.uid, forKey: Self.tuyaUIDKey)
        Keychain.set(config.accessSecret, for: Self.tuyaSecretAccount)
        tuyaClient = client
        tuyaAccount = config.uid
        lastTuyaFetch = Date()
        await applyCloudDevices(devices, using: client)
        compose()
        startPolling()
    }

    func disconnectTuya() {
        tuyaClient = nil
        tuyaAccount = nil
        tuyaDevices = []
        tuyaHolds = [:]
        specs = [:]
        dpMaps = [:]
        dpMapsTried = []
        climateTasks.values.forEach { $0.cancel() }
        climateTasks = [:]
        climatePending = [:]
        discoveryTask?.cancel()
        discoveryTask = nil
        let old = hub
        Task { await old.closeAll() }
        hub = TuyaLocalHub()
        localDeviceCount = 0
        localCapableCount = 0
        lastTuyaFetch = .distantPast
        tuyaError = nil
        commandError = nil
        let d = UserDefaults.standard
        [Self.tuyaIDKey, Self.tuyaRegionKey, Self.tuyaUIDKey, Self.dpMapsKey, Self.specsKey, Self.addressesKey]
            .forEach { d.removeObject(forKey: $0) }
        Keychain.delete(Self.tuyaSecretAccount)
        Keychain.delete(Self.tuyaDevicesAccount)
        stopPollingIfIdle()
        compose()
    }

    // MARK: Lifecycle

    private func startPolling() {
        if pollTask == nil {
            pollTask = Task { [weak self] in
                while !Task.isCancelled {
                    await self?.refresh()
                    try? await Task.sleep(nanoseconds: 1_000_000_000)  // each source decides if it is due
                }
            }
        }
        startEvents()
    }

    private func startEvents() {
        guard eventTask == nil, let client = hueClient else { return }
        eventTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await client.watchEvents { changed in
                    guard let self, client === self.hueClient else { return }
                    self.eventsAlive = true
                    guard let changed else { self.hueDirty = true; return }
                    if changed.contains("room") { self.hueLayout = nil }
                    if changed.contains("zigbee_connectivity") { self.lastOfflineFetch = .distantPast }
                    // Motion sensors, buttons and the like report often and don't matter here.
                    if !changed.isDisjoint(with: ["light", "room", "zigbee_connectivity"]) { self.hueDirty = true }
                }
                guard !Task.isCancelled else { return }
                self?.eventsAlive = false
                try? await Task.sleep(nanoseconds: 10_000_000_000)
            }
        }
    }

    /// Stops all network activity while the app is in the background.
    func suspend() {
        pollTask?.cancel()
        pollTask = nil
        eventTask?.cancel()
        eventTask = nil
        eventsAlive = false
        finishSending()
    }

    /// Asks iOS for a little time, so that a change made just before leaving the app still goes out.
    private func finishSending() {
        climatePending.keys.forEach(sendPendingTarget)
        endBackgroundTask()
        backgroundTask = UIApplication.shared.beginBackgroundTask { [weak self] in
            MainActor.assumeIsolated { self?.endBackgroundTask() }
        }
        let sends = Array(sendQueues.values), hub = self.hub, mine = backgroundTask
        Task {
            for send in sends { await send.value }
            await hub.closeAll()
            if mine == backgroundTask { endBackgroundTask() }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    /// Starts again when the app is back in front, with fresh data.
    func activate() async {
        guard !isDemo, hueClient != nil || tuyaClient != nil else { return }
        startPolling()
        await refreshAll()
    }

    private func stopPollingIfIdle() {
        if hueClient == nil && tuyaClient == nil { pollTask?.cancel(); pollTask = nil }
    }

    // MARK: Refresh

    /// Builds what the screens show. Only assigns on a real change, so idle polls don't redraw anything.
    private func compose() {
        guard !isDemo else { return }
        var all = hueRooms
        let lights = tuyaDevices.filter(\.isLight).map { $0.toLight() }
        if !lights.isEmpty {
            all.append(HueRoom(id: Self.tuyaRoomID, name: "Smart Life lights", archetype: "other",
                               groupedLightID: nil, lights: lights, scenes: []))
        }
        let devices = tuyaDevices.filter(\.isClimate).compactMap { $0.toClimate(spec: specs[$0.id]) }
        if rooms != all { rooms = all }
        if climate != devices { climate = devices }
    }

    /// Re-applies recent commands on top of a fresh Tuya reading.
    private func held(_ device: TuyaDevice) -> TuyaDevice {
        guard let h = tuyaHolds[device.id], h.until > Date() else { return device }
        return device.merging(h.values.map { (code: $0.key, value: $0.value) })
    }

    /// Re-applies recent commands on top of a fresh Hue reading.
    private func held(_ fresh: [HueRoom]) -> [HueRoom] {
        guard !hueHolds.isEmpty else { return fresh }
        var result = fresh
        for i in result.indices {
            for j in result[i].lights.indices {
                if let h = hueHolds[result[i].lights[j].id] { result[i].lights[j] = h.light }
            }
        }
        return result
    }

    /// Takes a fresh cloud device list: fetches each AC's specification and each device's data point
    /// numbers once, saves them, and tells the local-control hub about the devices' keys.
    private func applyCloudDevices(_ devices: [TuyaDevice], using client: TuyaClient) async {
        tuyaDevices = devices.map { held($0) }
        compose()
        // Asked for all devices at once; whatever fails is retried on the next fetch.
        let jobs = devices.map { d in
            (id: d.id, spec: d.isClimate && specs[d.id] == nil,
             map: Self.isLocalCapable(d) && dpMaps[d.id] == nil && !dpMapsTried.contains(d.id))
        }.filter { $0.spec || $0.map }
        typealias Detail = (id: String, spec: TuyaSpec?, map: [String: Int]?)
        let details = await withTaskGroup(of: Detail.self, returning: [Detail].self) { group in
            for job in jobs {
                group.addTask {
                    var detail: Detail = (job.id, nil, nil)
                    if job.spec { detail.spec = try? await client.specification(job.id) }
                    if job.map { detail.map = try? await client.dpMap(job.id) }
                    return detail
                }
            }
            var all: [Detail] = []
            for await detail in group { all.append(detail) }
            return all
        }
        guard client === tuyaClient else { return }
        for detail in details {
            if let spec = detail.spec { specs[detail.id] = spec }
            if let map = detail.map {
                dpMapsTried.insert(detail.id)
                if !map.isEmpty { dpMaps[detail.id] = map }
            }
        }
        let defaults = UserDefaults.standard
        defaults.set(try? JSONEncoder().encode(dpMaps), forKey: Self.dpMapsKey)
        defaults.set(try? JSONEncoder().encode(specs), forKey: Self.specsKey)
        if let data = try? JSONEncoder().encode(devices) { Keychain.setData(data, for: Self.tuyaDevicesAccount) }
        let hub = self.hub
        let addresses = defaults.data(forKey: Self.addressesKey)
            .flatMap { try? JSONDecoder().decode([String: TuyaAddress].self, from: $0) } ?? [:]
        await hub.register(devices, dpMaps: dpMaps, addresses: addresses)
        guard client === tuyaClient else { return }
        localCapableCount = devices.filter(Self.isLocalCapable).count
        compose()
        startDiscovery()
    }

    /// Searches the home network for the devices without blocking the refresh loop.
    private func startDiscovery() {
        guard discoveryTask == nil, localCapableCount > 0 else { return }
        lastDiscovery = Date()
        let hub = self.hub
        discoveryTask = Task { [weak self] in
            await hub.discover()
            let found = await hub.addresses()
            guard let self, !Task.isCancelled, hub === self.hub else { return }
            if !found.isEmpty { UserDefaults.standard.set(try? JSONEncoder().encode(found), forKey: Self.addressesKey) }
            self.discoveryTask = nil
            self.lastLocalPoll = .distantPast
        }
    }

    /// Takes readings that came straight from devices on the home network.
    func applyReadings(_ readings: [String: [TuyaLocalHub.Reading]]) {
        for i in tuyaDevices.indices {
            guard let r = readings[tuyaDevices[i].id] else { continue }
            var device = tuyaDevices[i].merging(r.map { (code: $0.code, value: $0.value) })
            device.online = true
            tuyaDevices[i] = held(device)
        }
        compose()
    }

    private func pollLocal() async {
        let hub = self.hub
        let readings = await hub.poll()
        let count = await hub.localCount
        guard hub === self.hub else { return }
        if localDeviceCount != count { localDeviceCount = count }
        if !readings.isEmpty { applyReadings(readings) }
    }

    /// Refreshes everything now, including the Smart Life cloud (app opened, or pull-to-refresh).
    func refreshAll() async {
        if Date().timeIntervalSince(lastTuyaFetch) > 30 { forceCloud = true }
        hueDirty = true
        hueLayout = nil
        lastOfflineFetch = .distantPast
        discoveryInterval = Self.firstDiscoveryInterval
        await refresh()
        startDiscovery()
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

    private func performRefresh() async {
        guard !isDemo else { return }
        if commandError != nil, Date().timeIntervalSince(commandErrorDate) > 15 { commandError = nil }
        // Side by side, so that a bridge that doesn't answer can't hold up the Smart Life devices.
        async let hue: Void = refreshHue()
        await refreshTuya()
        await hue
    }

    private func refreshHue() async {
        guard let client = hueClient else { return }
        let active = hueHolds.filter { $0.value.until > Date() }
        if active.count != hueHolds.count {  // a command has settled: see what the lights really did
            hueHolds = active
            hueDirty = true
        }
        // The event stream reports changes as they happen, so only check now and then while it works.
        let age = Date().timeIntervalSince(lastHueFetch)
        guard hueDirty && (hueFailures == 0 || age >= 4) || age >= (eventsAlive ? 30 : 4) else { return }
        hueDirty = false
        lastHueFetch = Date()
        do {
            var layout = hueLayout
            if layout == nil || Date().timeIntervalSince(lastLayoutFetch) > 60 {
                layout = try await client.layout()
                lastLayoutFetch = Date()
            }
            let lights = try await client.lights()
            var offline: Set<String>?
            if Date().timeIntervalSince(lastOfflineFetch) > 30 {
                lastOfflineFetch = Date()
                offline = try? await client.offlineDevices()
            }
            guard client === hueClient, let layout else { return }
            if let offline { hueOffline = offline }
            hueLayout = layout
            hueRooms = held(HueSnapshot(lights: lights, rooms: layout.rooms, scenes: layout.scenes,
                                        offlineDevices: hueOffline).toRooms())
            compose()
            hueFailures = 0
            if hueError != nil { hueError = nil }
            if UserDefaults.standard.string(forKey: Self.bridgeIDKey) == nil, let id = try? await client.bridgeID() {
                UserDefaults.standard.set(id, forKey: Self.bridgeIDKey)
            }
        } catch {
            guard client === hueClient else { return }
            hueError = error.localizedDescription
            hueFailures += 1
            hueDirty = true
            if hueFailures >= 3 { await relocateBridge() }
        }
    }

    /// The router may have given the bridge a new address: find it again by its id.
    private func relocateBridge() async {
        guard Date().timeIntervalSince(lastRelocation) > 300,
              let id = UserDefaults.standard.string(forKey: Self.bridgeIDKey),
              let key = Keychain.get(Self.keyAccount), let old = bridgeHost else { return }
        lastRelocation = Date()
        guard let found = try? await HueClient.discover().first(where: { $0.id.lowercased() == id }),
              found.internalipaddress != old, bridgeHost == old else { return }
        UserDefaults.standard.set(found.internalipaddress, forKey: Self.hostKey)
        connectHue(host: found.internalipaddress, key: key)
    }

    private func refreshTuya() async {
        guard let client = tuyaClient else { return }
        let now = Date()
        let controllable = tuyaDevices.filter(Self.isControllable).count
        let unreachable = localDeviceCount < controllable
        let cloudDue = lastTuyaFetch == .distantPast || forceCloud
            || (unreachable && now.timeIntervalSince(lastTuyaFetch) >= Self.tuyaCloudFallbackInterval)
        if cloudDue {
            forceCloud = false
            lastTuyaFetch = now
            do {
                let devices = try await client.devices()
                guard client === tuyaClient else { return }
                await applyCloudDevices(devices, using: client)
                if tuyaError != nil { tuyaError = nil }
            } catch {
                guard client === tuyaClient else { return }
                tuyaError = error.localizedDescription
            }
            lastLocalPoll = .distantPast
        } else if localDeviceCount < localCapableCount, now.timeIntervalSince(lastDiscovery) > discoveryInterval {
            discoveryInterval = min(discoveryInterval * 2, 900)
            startDiscovery()
        }
        if now.timeIntervalSince(lastLocalPoll) >= Self.localPollInterval, !localPollInFlight {
            lastLocalPoll = now
            localPollInFlight = true
            // Unreachable devices can take a few seconds to time out, so don't hold up the Hue refresh.
            Task {
                await pollLocal()
                localPollInFlight = false
            }
        }
    }

    // MARK: Sending

    /// Commands for the same target go out one after another, in the order they were given.
    private func enqueue(_ key: String, _ work: @escaping @MainActor () async -> Void) {
        let previous = sendQueues[key]
        sendQueues[key] = Task {
            await previous?.value
            await work()
        }
    }

    private func showCommandError(_ error: Error) {
        commandError = error.localizedDescription
        commandErrorDate = Date()
    }

    /// Records what a Hue light was just told to do.
    private func holdHue(_ light: HueLight) {
        hueHolds[light.id] = (light, Date().addingTimeInterval(Self.holdTime))
        hueRooms = held(hueRooms)
    }

    private func sendHue(_ work: @escaping (HueClient) async throws -> Void) {
        guard let client = hueClient, !isDemo else { return }
        enqueue("hue") { [weak self] in
            do {
                try await work(client)
                self?.commandError = nil
            } catch {
                guard let self, client === self.hueClient else { return }
                self.showCommandError(error)
                self.hueHolds = [:]
                self.hueDirty = true
            }
        }
    }

    /// Shows the result of Tuya commands at once, before the device confirms.
    private func applyTuya(_ deviceID: String, _ commands: [TuyaCommand]) {
        guard !isDemo, !commands.isEmpty else { return }
        var values = tuyaHolds[deviceID].flatMap { $0.until > Date() ? $0.values : nil } ?? [:]
        for c in commands { values[c.code] = JSONValue(c.value) }
        tuyaHolds[deviceID] = (values, Date().addingTimeInterval(Self.holdTime))
        if let i = tuyaDevices.firstIndex(where: { $0.id == deviceID }) { tuyaDevices[i] = held(tuyaDevices[i]) }
        compose()
    }

    /// Sends over the home network when the device is reachable there, otherwise through the cloud.
    private func transmitTuya(_ deviceID: String, _ commands: [TuyaCommand]) {
        guard tuyaClient != nil, !isDemo, !commands.isEmpty else { return }
        let hub = self.hub
        enqueue("tuya:\(deviceID)") { [weak self] in
            if await hub.send(deviceID, commands) { self?.commandError = nil; return }
            guard let self, hub === self.hub, let client = self.tuyaClient else { return }
            do {
                try await client.send(deviceID, commands)
                self.commandError = nil
            } catch {
                if await hub.send(deviceID, commands, evenIfBroken: true) { self.commandError = nil; return }
                guard hub === self.hub else { return }
                self.showCommandError(error)
                self.tuyaHolds[deviceID] = nil
                self.forceCloud = true  // find out what the device is really doing
            }
        }
    }

    private func sendTuya(_ light: HueLight, _ commands: [TuyaCommand]) {
        guard let id = light.tuya?.deviceID else { return }
        applyTuya(id, commands)
        transmitTuya(id, commands)
    }

    // MARK: Light commands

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
        mutateRoom(id) { room in for j in room.lights.indices where room.lights[j].online { room.lights[j].isOn = on } }
        guard !isDemo, let room = findRoom(id) else { return }
        let lights = room.lights.filter(\.online)
        let hue = lights.filter { $0.source == .hue }
        hue.forEach(holdHue)  // before the Tuya sends, which rebuild the rooms
        if let g = room.groupedLightID, !hue.isEmpty {
            sendHue { try await $0.putGroupedLight(g, ["on": ["on": on]]) }
        } else {
            for l in hue { sendHue { try await $0.putLight(l.id, ["on": ["on": on]]) } }
        }
        for l in lights where l.source == .tuya { sendTuya(l, TuyaCommands.power(l, on: on)) }
    }

    /// Sets the brightness (0...100) of the lights that are on; if the room is off, turns it on.
    func setRoomBrightness(_ id: String, _ value: Double) {
        guard let before = findRoom(id) else { return }
        let v = max(value, 1)
        let ids = Set(before.lights.filter { $0.online && ($0.isOn || !before.isOn) }.map(\.id))
        mutateRoom(id) { room in
            for j in room.lights.indices where ids.contains(room.lights[j].id) {
                if room.lights[j].dimmable { room.lights[j].brightness = v }
                room.lights[j].isOn = true
            }
        }
        guard !isDemo, let room = findRoom(id) else { return }
        let lights = room.lights.filter { ids.contains($0.id) }
        let hue = lights.filter { $0.source == .hue }
        hue.forEach(holdHue)
        if let g = room.groupedLightID, !hue.isEmpty, hue.count == room.lights.filter({ $0.source == .hue }).count {
            sendHue { try await $0.putGroupedLight(g, ["on": ["on": true], "dimming": ["brightness": v]]) }
        } else {
            for l in hue {
                sendHue { try await $0.putLight(l.id, l.dimmable ? ["on": ["on": true], "dimming": ["brightness": v]] : ["on": ["on": true]]) }
            }
        }
        for l in lights where l.source == .tuya {
            sendTuya(l, l.dimmable ? TuyaCommands.brightness(l, percent: v) : TuyaCommands.power(l, on: true))
        }
    }

    /// Updates one light on screen, then sends the change to whichever service it belongs to.
    private func change(_ lightID: String, in roomID: String, _ update: (inout HueLight) -> Void,
                        hue body: @escaping () -> [String: Any], tuya commands: (HueLight) -> [TuyaCommand]) {
        mutateLight(roomID, lightID, update)
        guard !isDemo, let l = light(lightID, in: roomID) else { return }
        switch l.source {
        case .hue:
            holdHue(l)
            let payload = body()
            sendHue { try await $0.putLight(lightID, payload) }
        case .tuya:
            sendTuya(l, commands(l))
        }
    }

    func setLight(_ lightID: String, in roomID: String, on: Bool) {
        change(lightID, in: roomID, { $0.isOn = on },
               hue: { ["on": ["on": on]] },
               tuya: { TuyaCommands.power($0, on: on) })
    }

    func setLightBrightness(_ lightID: String, in roomID: String, _ value: Double) {
        let v = max(value, 1)
        change(lightID, in: roomID, { $0.brightness = v; $0.isOn = true },
               hue: { ["on": ["on": true], "dimming": ["brightness": v]] },
               tuya: { TuyaCommands.brightness($0, percent: v) })
    }

    func setLightColor(_ lightID: String, in roomID: String, _ color: Color) {
        let xy = ColorMath.xy(for: color)
        change(lightID, in: roomID, { $0.xy = xy; $0.isWhiteMode = false; $0.isOn = true },
               hue: { ["on": ["on": true], "color": ["xy": ["x": xy.x, "y": xy.y]]] },
               tuya: { TuyaCommands.color($0, color: color) })
    }

    func setLightTemperature(_ lightID: String, in roomID: String, mirek: Int) {
        let m = min(max(mirek, 153), 500)
        change(lightID, in: roomID, { $0.mirek = m; $0.isWhiteMode = true; $0.isOn = true },
               hue: { ["on": ["on": true], "color_temperature": ["mirek": m]] },
               tuya: { TuyaCommands.temperature($0, mirek: m) })
    }

    // MARK: Climate (air conditioners)

    func findClimate(_ id: String) -> ClimateDevice? { climate.first { $0.id == id } }

    private func mutateClimate(_ id: String, _ change: (inout ClimateDevice) -> Void) {
        guard let i = climate.firstIndex(where: { $0.id == id }) else { return }
        change(&climate[i])
    }

    private func sendClimate(_ deviceID: String, _ commands: [TuyaCommand]) {
        applyTuya(deviceID, commands)
        transmitTuya(deviceID, commands)
    }

    func setClimatePower(_ id: String, on: Bool) {
        mutateClimate(id) { $0.isOn = on }
        if let d = findClimate(id) { sendClimate(d.deviceID, ClimateCommands.power(d, on: on)) }
    }

    /// Changes the target temperature on screen at once and sends it once the user stops tapping.
    func setClimateTarget(_ id: String, _ temp: Double) {
        mutateClimate(id) { $0.target = min(max(temp, $0.minTemp), $0.maxTemp) }
        guard let d = findClimate(id) else { return }
        let commands = ClimateCommands.target(d, temp: d.target)
        applyTuya(d.deviceID, commands)
        climatePending[id] = (d.deviceID, commands)
        climateTasks[id]?.cancel()
        climateTasks[id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            self?.sendPendingTarget(id)
        }
    }

    private func sendPendingTarget(_ id: String) {
        climateTasks.removeValue(forKey: id)?.cancel()
        guard let pending = climatePending.removeValue(forKey: id) else { return }
        transmitTuya(pending.deviceID, pending.commands)
    }

    func setClimateMode(_ id: String, _ mode: String) {
        mutateClimate(id) { $0.mode = mode }
        if let d = findClimate(id) { sendClimate(d.deviceID, ClimateCommands.mode(d, mode: mode)) }
    }

    func setClimateFan(_ id: String, _ speed: String) {
        mutateClimate(id) { $0.fan = speed }
        if let d = findClimate(id) { sendClimate(d.deviceID, ClimateCommands.fan(d, speed: speed)) }
    }

    func recall(_ scene: HueScene, in roomID: String) {
        if isDemo { mutateRoom(roomID) { room in for j in room.lights.indices { room.lights[j].isOn = true } } }
        findRoom(roomID)?.lights.forEach { hueHolds[$0.id] = nil }
        sendHue { [weak self] client in
            try await client.recallScene(scene.id)
            await MainActor.run { self?.hueDirty = true }
        }
    }
}

extension JSONValue {
    /// The value a device will report back after being told `v`.
    init(_ v: TuyaValue) {
        switch v {
        case .bool(let b): self = .bool(b)
        case .int(let i): self = .int(i)
        case .string(let s): self = .string(s)
        case .hsv(let h, let s, let v): self = .object(["h": .int(h), "s": .int(s), "v": .int(v)])
        }
    }
}
