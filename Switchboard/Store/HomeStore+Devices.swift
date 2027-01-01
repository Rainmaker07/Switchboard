import Foundation

/// Air conditioners, fans and SwitchBot devices.
extension HomeStore {
    // MARK: Air conditioners

    private func mutateClimate(_ id: String, _ change: (inout ClimateDevice) -> Void) -> ClimateDevice? {
        guard let i = climate.firstIndex(where: { $0.id == id }) else { return nil }
        change(&climate[i])
        return climate[i]
    }

    func setClimatePower(_ id: String, on: Bool) {
        if let d = mutateClimate(id, { $0.isOn = on }) { sendTuya(d.deviceID, ClimateCommands.power(d, on: on)) }
    }

    /// Changes the target temperature on screen at once and sends it once the user stops tapping.
    func setClimateTarget(_ id: String, _ temp: Double) {
        guard let d = mutateClimate(id, { $0.target = min(max(temp, $0.minTemp), $0.maxTemp) }) else { return }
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

    func sendPendingTarget(_ id: String) {
        climateTasks.removeValue(forKey: id)?.cancel()
        guard let pending = climatePending.removeValue(forKey: id) else { return }
        transmitTuya(pending.deviceID, pending.commands)
    }

    func setClimateMode(_ id: String, _ mode: String) {
        if let d = mutateClimate(id, { $0.mode = mode }) { sendTuya(d.deviceID, ClimateCommands.mode(d, mode: mode)) }
    }

    func setClimateFan(_ id: String, _ speed: String) {
        if let d = mutateClimate(id, { $0.fan = speed }) { sendTuya(d.deviceID, ClimateCommands.fan(d, speed: speed)) }
    }

    // MARK: Fans

    private func changeFan(_ id: String, _ change: (inout Fan) -> Void, _ commands: (Fan) -> [TuyaCommand]) {
        guard let i = fans.firstIndex(where: { $0.id == id }), fans[i].online else { return }
        change(&fans[i])
        sendTuya(fans[i].deviceID, commands(fans[i]))
    }

    func setFan(_ id: String, on: Bool) {
        changeFan(id, { $0.isOn = on }, { [TuyaCommand(code: $0.powerCode, value: .bool(on))] })
    }

    func setFanSpeed(_ id: String, _ speed: String) {
        changeFan(id, { $0.isOn = true; $0.speed = speed }, { $0.command(speed: speed) })
    }

    func setFanDirection(_ id: String, _ direction: String) {
        changeFan(id, { $0.direction = direction }, { _ in [TuyaCommand(code: "fan_direction", value: .string(direction))] })
    }

    // MARK: SwitchBot

    func openSwitchBot(_ client: SwitchBotClient) {
        switchBotClient = client
        switchBotOutbox = Outbox { key, command in
            try await client.send(String(key.prefix { $0 != "/" }), command)
        } finished: { [weak self] error in
            guard let self, client == self.switchBotClient else { return }
            self.showCommandError(error)
            if error != nil { self.lightHolds = self.lightHolds.filter { $0.value.light.source != .switchBot } }
        }
    }

    /// Called with the account's devices whenever they were fetched, and with nil when it was disconnected.
    func updateSwitchBot(_ client: SwitchBotClient?, _ devices: [SwitchBotDevice]) async {
        guard let client else {
            switchBotClient = nil
            switchBotOutbox = nil
            switchBotDevices = []
            switchBotMisses = [:]
            extraLights = []
            accessories = []
            compose()
            saveCache()
            return
        }
        if client != switchBotClient { openSwitchBot(client) }
        switchBotDevices = devices.filter { $0.isLight || Accessory($0) != nil }
        await refreshSwitchBot(switchBotDevices)
        saveCache()
    }

    /// Reads the state of these devices and shows it.
    private func refreshSwitchBot(_ devices: [SwitchBotDevice]) async {
        guard let client = switchBotClient else { return }
        typealias Status = (id: String, values: [String: JSONValue]?)
        let statuses = await withTaskGroup(of: Status.self, returning: [String: [String: JSONValue]].self) { group in
            for d in devices where !d.isRemote { group.addTask { (d.id, try? await client.values(d.id)) } }
            var all: [String: [String: JSONValue]] = [:]
            for await status in group { all[status.id] = status.values }
            return all
        }
        guard client == switchBotClient, !isDemo else { return }
        let refreshed = Set(devices.map(\.id))
        for d in devices where !d.isRemote { switchBotMisses[d.id] = statuses[d.id] == nil ? (switchBotMisses[d.id] ?? 0) + 1 : 0 }
        extraLights = held(switchBotDevices.compactMap { d in
            guard d.isLight else { return nil }
            let old = extraLights.first { $0.id == "switchbot:\(d.id)" }
            // One missed reading is a hiccup; only several in a row mean the light is gone.
            let keep = !refreshed.contains(d.id) || (statuses[d.id] == nil && (switchBotMisses[d.id] ?? 0) < 3)
            return keep ? old ?? d.light(statuses[d.id]) : d.light(statuses[d.id])
        })
        let new = switchBotDevices.compactMap { d -> Accessory? in
            guard var a = Accessory(d) else { return nil }
            if let old = findAccessory(a.id), statuses[d.id] == nil { a = old }
            if let s = statuses[d.id] { a.update(s) }
            a.name = layout.names[a.id] ?? d.name
            return a
        }
        if accessories != new { accessories = new }
        compose()
    }

    /// `id` is an item id such as "switchbot:C271111EC0AB".
    func sendSwitchBot(_ id: String, _ command: SwitchBotCommand) {
        guard !isDemo else { return }
        let deviceID = String(id.dropFirst("switchbot:".count))
        switchBotOutbox?.send("\(deviceID)/\(command.family)", command)
    }

    func run(_ action: Accessory.Action, on id: String) {
        send(action.command, to: id) { a in
            switch action.command.name {
            case "turnOn" where a.hasPower: a.isOn = true
            case "turnOff" where a.hasPower: a.isOn = false
            case "lock": a.isOn = true
            case "unlock": a.isOn = false
            default: break
            }
        }
    }

    func setAccessory(_ id: String, on: Bool) {
        send(SwitchBotCommand(on ? "turnOn" : "turnOff"), to: id) { $0.isOn = on }
    }

    func setAccessoryLevel(_ id: String, _ value: Int) {
        guard let a = findAccessory(id) else { return }
        send(a.levelCommand(value), to: id) { $0.level = value; if $0.hasPower { $0.isOn = true } }
    }

    private func send(_ command: SwitchBotCommand, to id: String, _ change: (inout Accessory) -> Void) {
        guard let i = accessories.firstIndex(where: { $0.id == id }) else { return }
        change(&accessories[i])
        sendSwitchBot(id, command)
        guard !isDemo, let device = switchBotDevices.first(where: { "switchbot:\($0.id)" == id }), !device.isRemote else { return }
        // Curtains and locks take a while, so look once more when they should be done.
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            await self?.refreshSwitchBot([device])
        }
    }
}
