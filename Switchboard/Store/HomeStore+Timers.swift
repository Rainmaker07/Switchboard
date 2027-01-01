import Foundation

/// "Switch off in 30 minutes" for a light, plug, room, air conditioner or fan.
struct OffTimer: Codable, Equatable, Identifiable {
    var id = UUID().uuidString
    var targetID: String
    var name: String
    var date: Date
    /// Timers that run on the Hue Bridge.
    var bridgeSchedules: [String] = []
    /// Smart Life lights and plugs, and air conditioners, that count down by themselves.
    var selfTimed: [String] = []
    /// Everything else needs the phone: this app switches it off if it is open, and reminds you if it isn't.
    var needsPhone: [String] = []
    /// True if no reminder could be set because notifications are off.
    var silent: Bool?
    /// Whether the target was on when the timer was set.
    var wasOn: Bool?

    /// How long after its time a timer may still act. Later than that, someone may have switched it on again.
    static let grace: TimeInterval = 120
}

extension HomeStore {
    static let timerMinutes = [15, 30, 60, 120, 240, 480]

    /// Prefers timers that run on the bridge or in the device, because iOS doesn't let apps wait in the background.
    func setTimer(for id: String, minutes: Int) async {
        guard let target = item(id), minutes > 0 else { return }
        if let old = timers.first(where: { $0.targetID == id }) { await cancelTimer(old.id) }
        let seconds = minutes * 60
        var timer = OffTimer(targetID: id, name: target.name, date: Date().addingTimeInterval(TimeInterval(seconds)))
        timer.wasOn = target.isOn
        var lights: [Light] = []
        if let room = findRoom(id) { lights = room.lamps } else if let l = light(id) { lights = [l] }

        if let client = hueClient {
            let hue = lights.filter { $0.source == .hue }
            var paths = hue.map { (ids: [$0.id], path: $0.bridgePath) }
            if hue.count > 1, let room = findRoom(id), !room.hasHuePlug, let path = room.bridgePath { paths = [(hue.map(\.id), path)] }
            for entry in paths {
                if let path = entry.path, let schedule = try? await client.scheduleOff(path, after: seconds) {
                    timer.bridgeSchedules.append(schedule)
                } else {
                    timer.needsPhone += entry.ids
                }
            }
        } else {
            timer.needsPhone += lights.filter { $0.source == .hue }.map(\.id)
        }
        for l in lights where l.source != .hue {
            // The countdown flips the switch, so it only means "off" while the light is on.
            if l.isOn, let info = l.tuya, let code = info.countdownCode, !isDemo {
                transmitTuya(info.deviceID, [TuyaCommand(code: code, value: .int(seconds))])
                timer.selfTimed.append(l.id)
            } else {
                timer.needsPhone.append(l.id)
            }
        }
        if let d = findClimate(id) {
            let commands = ClimateCommands.countdown(d, seconds: seconds)
            if commands.isEmpty || isDemo { timer.needsPhone.append(id) } else {
                transmitTuya(d.deviceID, commands)
                timer.selfTimed.append(id)
            }
        } else if lights.isEmpty {
            timer.needsPhone.append(id)
        }
        timers.append(timer)
        saveTimers()
        if !timer.needsPhone.isEmpty, !isDemo, !(await Notifications.schedule(timer)),
           let i = timers.firstIndex(where: { $0.id == timer.id }) {
            timers[i].silent = true
            saveTimers()
        }
    }

    func cancelTimer(_ id: String) async {
        guard let i = timers.firstIndex(where: { $0.id == id }) else { return }
        let timer = timers.remove(at: i)
        saveTimers()
        Notifications.cancel(timer.id)
        for schedule in timer.bridgeSchedules { try? await hueClient?.cancelSchedule(schedule) }
        for id in timer.selfTimed {
            if let info = light(id)?.tuya, let code = info.countdownCode {
                transmitTuya(info.deviceID, [TuyaCommand(code: code, value: .int(0))])
            } else if let d = findClimate(id) {
                transmitTuya(d.deviceID, ClimateCommands.countdown(d, seconds: 0))
            }
        }
    }

    /// Switches off what depends on the phone, and forgets timers that are over.
    func runDueTimers(now: Date = Date()) {
        let due = timers.filter { $0.date <= now }
        guard !due.isEmpty else { return }
        timers.removeAll { $0.date <= now }
        saveTimers()
        for timer in due where now.timeIntervalSince(timer.date) <= OffTimer.grace {
            timer.needsPhone.forEach { setPower($0, on: false) }
            Notifications.cancel(timer.id)
        }
    }

    /// Forgets the timer of something that has been switched off in the meantime, so that it doesn't
    /// go off after the thing has been switched on again.
    func reviewTimers(now: Date = Date()) {
        for timer in timers where timer.date > now && timer.wasOn == true {
            guard let target = item(timer.targetID), target.online, target.isOn == false else { continue }
            if let i = timers.firstIndex(where: { $0.id == timer.id }) { timers[i].wasOn = nil }  // cancel only once
            Task { await cancelTimer(timer.id) }
        }
    }

    /// "Switch off now" on the reminder.
    func finishTimer(_ ids: [String]) async {
        ids.forEach { setPower($0, on: false) }
        await finishSending()
    }

    private func saveTimers() {
        if !isDemo { Keychain.encode(timers, for: Self.timersKey) }
    }
}
