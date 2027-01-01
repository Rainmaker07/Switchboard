import Foundation

/// The Smart Life (Tuya) side of the store.
extension HomeStore {
    /// Tuya's cloud has API-call quotas. It is only asked when the app opens, on pull-to-refresh, and every
    /// 10 minutes for devices that can't be reached over the home network. Local devices are read every 5 s.
    private static let cloudFallbackInterval: TimeInterval = 600
    private static let localPollInterval: TimeInterval = 5

    /// Brings back the last device list and keys, so home network control works even if the cloud doesn't.
    func restoreTuyaCache() {
        dpMaps = Keychain.decode([String: [String: Int]].self, Self.dpMapsKey) ?? [:]
        specs = Keychain.decode([String: TuyaSpec].self, Self.specsKey) ?? [:]
        let addresses = Keychain.decode([String: TuyaAddress].self, Self.addressesKey) ?? [:]
        guard let devices = Keychain.decode([TuyaDevice].self, Self.tuyaDevicesAccount) else { return }
        load(devices: devices)
        let hub = self.hub, maps = dpMaps
        hubReady = Task { await hub.register(devices, dpMaps: maps, addresses: addresses) }
    }

    /// Shows a device list without talking to anything.
    func load(devices: [TuyaDevice]) {
        tuyaDevices = devices
        localCapableCount = devices.filter(Self.isLocalCapable).count
        compose()
    }

    static func isControllable(_ d: TuyaDevice) -> Bool { d.isLight || d.isPlug || d.isClimate || d.isFan }
    static func isLocalCapable(_ d: TuyaDevice) -> Bool { isControllable(d) && d.local_key?.utf8.count == 16 }

    /// Checks the credentials by listing the devices, then saves them.
    func connectTuya(_ config: TuyaConfig) async throws {
        let client = TuyaClient(config: config)
        let devices = try await client.devices()
        leaveDemo()
        Keychain.set(config.accessID, for: Self.tuyaIDKey)
        Keychain.set(config.region.rawValue, for: Self.tuyaRegionKey)
        Keychain.set(config.uid, for: Self.tuyaUIDKey)
        Keychain.set(config.accessSecret, for: Self.tuyaSecretAccount)
        tuyaClient = client
        tuyaAccount = config.uid
        tuyaOutboxes = [:]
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
        tuyaOutboxes = [:]
        hubReady = nil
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
        Self.disk.sync {}  // so that a save still on its way can't bring the devices back
        [Self.tuyaIDKey, Self.tuyaRegionKey, Self.tuyaUIDKey, Self.dpMapsKey, Self.specsKey, Self.addressesKey,
         Self.tuyaSecretAccount, Self.tuyaDevicesAccount].forEach(Keychain.delete)
        stopPollingIfIdle()
        compose()
    }

    /// Re-applies recent commands on top of a fresh Tuya reading.
    func held(_ device: TuyaDevice) -> TuyaDevice {
        guard let h = tuyaHolds[device.id], h.until > Date() else { return device }
        return device.merging(h.values.map { (code: $0.key, value: $0.value) })
    }

    /// Takes a fresh cloud device list: fetches each AC's and fan's specification and each device's data point
    /// numbers once, saves them, and tells the local-control hub about the devices' keys.
    private func applyCloudDevices(_ devices: [TuyaDevice], using client: TuyaClient) async {
        tuyaDevices = devices.map { held($0) }
        compose()
        // Asked for all devices at once; whatever fails is retried on the next fetch.
        let jobs = devices.map { d in
            (id: d.id, spec: (d.isClimate || d.isFan) && specs[d.id] == nil,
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
        Keychain.encode(dpMaps, for: Self.dpMapsKey)
        Keychain.encode(specs, for: Self.specsKey)
        Keychain.encode(devices, for: Self.tuyaDevicesAccount)
        let hub = self.hub
        let addresses = Keychain.decode([String: TuyaAddress].self, Self.addressesKey) ?? [:]
        await hub.register(devices, dpMaps: dpMaps, addresses: addresses)
        guard client === tuyaClient else { return }
        localCapableCount = devices.filter(Self.isLocalCapable).count
        compose()
        startDiscovery()
    }

    /// Searches the home network for the devices without blocking the refresh loop.
    func startDiscovery() {
        guard discoveryTask == nil, localCapableCount > 0 else { return }
        lastDiscovery = Date()
        let hub = self.hub
        discoveryTask = Task { [weak self] in
            await hub.discover()
            let found = await hub.addresses()
            guard let self, !Task.isCancelled, hub === self.hub else { return }
            if !found.isEmpty { Keychain.encode(found, for: Self.addressesKey) }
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

    func pollLocal() async {
        let hub = self.hub
        let readings = await hub.poll()
        let count = await hub.localCount
        guard hub === self.hub else { return }
        if localDeviceCount != count { localDeviceCount = count }
        if !readings.isEmpty { applyReadings(readings) }
    }

    func refreshTuya() async {
        guard let client = tuyaClient else { return }
        let now = Date()
        let controllable = tuyaDevices.filter(Self.isControllable).count
        let unreachable = localDeviceCount < controllable
        let cloudDue = lastTuyaFetch == .distantPast || forceCloud
            || (unreachable && now.timeIntervalSince(lastTuyaFetch) >= Self.cloudFallbackInterval)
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

    /// Shows the result of Tuya commands at once, before the device confirms.
    func applyTuya(_ deviceID: String, _ commands: [TuyaCommand]) {
        guard !isDemo, !commands.isEmpty else { return }
        var values = tuyaHolds[deviceID].flatMap { $0.until > Date() ? $0.values : nil } ?? [:]
        for c in commands { values[c.code] = JSONValue(c.value) }
        tuyaHolds[deviceID] = (values, Date().addingTimeInterval(Self.holdTime))
        if let i = tuyaDevices.firstIndex(where: { $0.id == deviceID }) { tuyaDevices[i] = held(tuyaDevices[i]) }
        compose()
    }

    /// Sends over the home network when the device is reachable there, otherwise through the cloud.
    func transmitTuya(_ deviceID: String, _ commands: [TuyaCommand]) {
        guard let client = tuyaClient, !isDemo, !commands.isEmpty else { return }
        let hub = self.hub, ready = hubReady
        if tuyaOutboxes[deviceID] == nil {
            tuyaOutboxes[deviceID] = Outbox(merge: LightChange.merge) { id, commands in
                await ready?.value
                if await hub.send(id, commands) { return }
                do { try await client.send(id, commands) } catch {
                    guard await hub.send(id, commands, evenIfBroken: true) else { throw error }
                }
            } finished: { [weak self] error in
                guard let self, hub === self.hub else { return }
                self.showCommandError(error)
                if error != nil {
                    self.tuyaHolds[deviceID] = nil
                    self.forceCloud = true  // find out what the device is really doing
                }
            }
        }
        tuyaOutboxes[deviceID]?.send(deviceID, commands)
    }

    func sendTuya(_ deviceID: String, _ commands: [TuyaCommand]) {
        applyTuya(deviceID, commands)
        transmitTuya(deviceID, commands)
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
