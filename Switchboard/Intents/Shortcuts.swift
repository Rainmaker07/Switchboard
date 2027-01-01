import AppIntents

struct TurnOnIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn On"
    static let description = IntentDescription("Turns on a room, light, plug, air conditioner or fan.")
    @Parameter(title: "Room or Device") var target: HomeEntity
    static var parameterSummary: some ParameterSummary { Summary("Turn on \(\.$target)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await HomeSession.perform {
            try await $0.requireReachable(target.id)
            $0.setPower(target.id, on: true)
        }
        return .result(dialog: "\(target.name) is on.")
    }
}

struct TurnOffIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn Off"
    static let description = IntentDescription("Turns off a room, light, plug, air conditioner or fan.")
    @Parameter(title: "Room or Device") var target: HomeEntity
    static var parameterSummary: some ParameterSummary { Summary("Turn off \(\.$target)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await HomeSession.perform {
            try await $0.requireReachable(target.id)
            $0.setPower(target.id, on: false)
        }
        return .result(dialog: "\(target.name) is off.")
    }
}

/// Without parameters, so that Siri can do it in one sentence.
struct LightsOffIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn Off All Lights"
    static let description = IntentDescription("Turns off every light in your home. Plugs are left alone.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await HomeSession.perform { $0.setAll(on: false) }
        return .result(dialog: "All lights are off.")
    }
}

struct SetBrightnessIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Brightness"
    static let description = IntentDescription("Sets the brightness of a room or light.")
    @Parameter(title: "Room or Light") var target: HomeEntity
    @Parameter(title: "Brightness", inclusiveRange: (0, 100)) var percent: Int
    static var parameterSummary: some ParameterSummary { Summary("Set \(\.$target) to \(\.$percent)%") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await HomeSession.perform { store in
            guard store.findRoom(target.id) != nil || store.light(target.id)?.dimmable == true else {
                throw IntentError.failed("\(target.name) can't be dimmed.")
            }
            try await store.requireReachable(target.id)
            store.setBrightness(target.id, Double(percent))
        }
        return .result(dialog: "\(target.name) is at \(percent)%.")
    }
}

struct SetTemperatureIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Air Conditioner Temperature"
    static let description = IntentDescription("Sets the target temperature of your air conditioner.")
    @Parameter(title: "Temperature") var degrees: Double
    @Parameter(title: "Air Conditioner", description: "Leave empty for the first one.") var target: HomeEntity?
    static var parameterSummary: some ParameterSummary { Summary("Set the air conditioner to \(\.$degrees)°") { \.$target } }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        var text = ""
        try await HomeSession.perform { store in
            guard let device = target.map({ store.findClimate($0.id) }) ?? store.climate.first else {
                throw IntentError.failed("No air conditioner found.")
            }
            try await store.requireReachable(device.id)
            let unit = store.layout.temperatureUnit
            if !device.isOn { store.setClimatePower(device.id, on: true) }
            store.setClimateTarget(device.id, unit.celsius(degrees))
            text = "\(device.name) is set to \(ClimateDevice.degrees(store.findClimate(device.id)?.target ?? unit.celsius(degrees), unit))."
        }
        return .result(dialog: "\(text)")
    }
}

struct ReadThermometerIntent: AppIntent {
    static let title: LocalizedStringResource = "Read Thermometer"
    static let description = IntentDescription("Tells the temperature and humidity of a SwitchBot thermometer.")
    @Parameter(title: "Thermometer", description: "Leave empty for the first one.") var meter: MeterEntity?
    static var parameterSummary: some ParameterSummary { Summary("Read \(\.$meter)") }

    func perform() async throws -> some IntentResult & ReturnsValue<Double> & ProvidesDialog {
        let all = try await MeterEntityQuery().suggestedEntities()
        guard let meter = meter ?? all.first else { throw IntentError.failed("No thermometer found.") }
        let status = await MeterReading.latest(meter.id)
        guard let t = status?.temperature else { throw IntentError.failed("\(meter.name) has no reading yet.") }
        let unit = await HomeSession.store().layout.temperatureUnit
        let humidity = status?.humidity.map { " and \(Int($0))% humidity" } ?? ""
        return .result(value: unit.value(t), dialog: "\(meter.name): \(String(format: "%.1f", unit.value(t))) degrees\(humidity).")
    }
}

struct OffTimerIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn Off Later"
    static let description = IntentDescription("Turns something off after some minutes. Hue lights and most Smart Life devices do this by themselves; others need this app to be open and otherwise send a reminder.")
    @Parameter(title: "Room or Device") var target: HomeEntity
    @Parameter(title: "Minutes", default: 30, inclusiveRange: (1, 1440)) var minutes: Int
    static var parameterSummary: some ParameterSummary { Summary("Turn off \(\.$target) in \(\.$minutes) minutes") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await HomeSession.perform {
            try await $0.requireReachable(target.id)
            await $0.setTimer(for: target.id, minutes: minutes)
        }
        return .result(dialog: "\(target.name) turns off in \(minutes) minutes.")
    }
}

/// What Siri understands without any setup.
struct SwitchboardShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: LightsOffIntent(), phrases: [
            "Turn off all lights in \(.applicationName)", "Turn everything off in \(.applicationName)",
        ], shortTitle: "All Lights Off", systemImageName: "lightbulb.slash")
        AppShortcut(intent: TurnOnIntent(), phrases: [
            "Turn on \(\.$target) in \(.applicationName)", "Turn something on in \(.applicationName)",
        ], shortTitle: "Turn On", systemImageName: "lightbulb.fill")
        AppShortcut(intent: TurnOffIntent(), phrases: [
            "Turn off \(\.$target) in \(.applicationName)", "Turn something off in \(.applicationName)",
        ], shortTitle: "Turn Off", systemImageName: "power")
        AppShortcut(intent: RunSceneIntent(), phrases: [
            "Run \(\.$scene) in \(.applicationName)", "Run a scene in \(.applicationName)",
        ], shortTitle: "Run Scene", systemImageName: "sparkles")
        AppShortcut(intent: SetBrightnessIntent(), phrases: ["Dim lights in \(.applicationName)"],
                    shortTitle: "Brightness", systemImageName: "sun.max.fill")
        AppShortcut(intent: SetTemperatureIntent(), phrases: ["Set the air conditioner in \(.applicationName)"],
                    shortTitle: "Air Conditioner", systemImageName: "snowflake")
        AppShortcut(intent: ReadThermometerIntent(), phrases: [
            "What's the temperature in \(.applicationName)", "Read \(\.$meter) in \(.applicationName)",
        ], shortTitle: "Temperature", systemImageName: "thermometer.medium")
        AppShortcut(intent: OffTimerIntent(), phrases: ["Set an off timer in \(.applicationName)"],
                    shortTitle: "Turn Off Later", systemImageName: "timer")
    }
}
