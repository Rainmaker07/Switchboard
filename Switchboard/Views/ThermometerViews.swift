import SwiftUI
import Charts
import UniformTypeIdentifiers

private func decimal(_ v: Double, _ digits: Int = 1) -> String { String(format: "%.\(digits)f", v) }

/// The list of thermometers on the Devices tab.
struct ThermometerSection: View {
    @Environment(SensorStore.self) private var sensors

    var body: some View {
        if sensors.connected || !sensors.thermometers.isEmpty {
            SectionLabel("Thermometers")
            ErrorBanner(message: sensors.error)
            if sensors.thermometers.isEmpty {
                EmptyCard(title: "No thermometers yet", text: "No SwitchBot thermometers were found in your account.")
            }
            ForEach(sensors.thermometers) { ThermometerRow(meter: $0) }
        }
    }
}

/// How long ago something was, such as "5 min. ago".
func age(_ date: Date, now: Date) -> String {
    let seconds = now.timeIntervalSince(date)
    if seconds < 60 { return "now" }
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .short
    return formatter.localizedString(for: date, relativeTo: now)
}

/// One thermometer. Opens its charts when tapped.
struct ThermometerRow: View {
    @Environment(SensorStore.self) private var sensors
    @Environment(HomeStore.self) private var store
    let meter: Thermometer
    @State private var isOpen = false

    var body: some View {
        let status = sensors.statuses[meter.id]
        let name = store.layout.names[meter.id] ?? meter.name
        Button { isOpen = true } label: {
            HStack(spacing: 14) {
                Image(systemName: "thermometer.medium").scaledFont(22, .medium).frame(width: 32)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(name).scaledFont(19, .semibold)
                        if sensors.alerts[meter.id] != nil { Image(systemName: "bell.fill").scaledFont(12) }
                    }
                    TimelineView(.everyMinute) { timeline in
                        VStack(alignment: .leading, spacing: 2) {
                            Text([status?.humidity.map { "\(Int($0))%" }, status?.co2.map { "\($0) ppm" }]
                                    .compactMap { $0 }.joined(separator: " · "))
                            if let status, status.temperature != nil {
                                Text("checked \(age(status.date, now: timeline.date))")
                            }
                        }
                        .scaledFont(14).foregroundStyle(Theme.secondaryText)
                    }
                }
                Spacer()
                Text(status?.temperature.map { store.layout.temperatureUnit.text($0) } ?? "–").scaledFont(34, .bold).tracking(-0.5)
                    .lineLimit(1).minimumScaleFactor(0.6)
                Image(systemName: "chevron.right").scaledFont(14, .semibold).foregroundStyle(Theme.secondaryText)
            }
            .card()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("meter-\(meter.name)")
        .itemMenu(meter.id, name: name, symbol: "thermometer.medium")
        .sheet(isPresented: $isOpen) { ThermometerDetail(meter: meter) }
    }
}

private enum Metric: String, CaseIterable, Identifiable {
    case temperature = "Temperature", humidity = "Humidity", dewPoint = "Dew point", co2 = "CO₂"
    var id: String { rawValue }

    var unit: String {
        switch self {
        case .temperature, .dewPoint: return "°"
        case .humidity: return "%"
        case .co2: return " ppm"
        }
    }

    var color: Color {
        switch self {
        case .temperature: return Theme.accent
        case .humidity: return Color(red: 0.45, green: 0.75, blue: 1.0)
        case .dewPoint: return Color(red: 0.45, green: 0.9, blue: 0.75)
        case .co2: return Color(red: 1.0, green: 0.55, blue: 0.75)
        }
    }

    func value(_ s: Sample, _ degrees: TemperatureUnit) -> Double? {
        switch self {
        case .temperature: return degrees.value(s.temperature)
        case .humidity: return s.humidity
        case .dewPoint: return s.humidity.map { degrees.value(Air.dewPoint(s.temperature, $0)) }
        case .co2: return s.co2.map(Double.init)
        }
    }
}

private enum Period: String, CaseIterable, Identifiable {
    case day = "24 h", week = "7 days", month = "30 days", all = "All"
    var id: String { rawValue }

    var start: Date? {
        switch self {
        case .day: return Date().addingTimeInterval(-86_400)
        case .week: return Date().addingTimeInterval(-7 * 86_400)
        case .month: return Date().addingTimeInterval(-30 * 86_400)
        case .all: return nil
        }
    }
}

/// Everything about one thermometer: current values, charts and getting its history.
struct ThermometerDetail: View {
    @Environment(SensorStore.self) private var sensors
    @Environment(HomeStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let meter: Thermometer

    @State private var importing = false

    private var history: History { sensors.histories[meter.id] ?? History() }

    var body: some View {
        Screen {
            SheetHeader(title: store.layout.names[meter.id] ?? meter.name) { dismiss() }
            TimelineView(.everyMinute) { timeline in
                Text(["SwitchBot \(meter.typeName)",
                      sensors.statuses[meter.id].flatMap { s in s.temperature.map { _ in "checked \(age(s.date, now: timeline.date))" } }]
                        .compactMap { $0 }.joined(separator: " · "))
                    .scaledFont(14).foregroundStyle(Theme.secondaryText).padding(.horizontal, 6)
            }
            now
            HistoryChart(history: history, isLoading: sensors.histories[meter.id] == nil && !sensors.isDemo, measuresCO2: meter.measuresCO2,
                         unit: store.layout.temperatureUnit)
            AlertPanel(meter: meter)
            if meter.storesHistory { historyPanel }
        }
        .task { await sensors.loadHistory(meter.id) }
        .onAppear { if sensors.download?.deviceID != meter.id { sensors.clearMessage(meter.id) } }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.commaSeparatedText, .plainText]) { result in
            if case .success(let url) = result { sensors.importCSV(url, into: meter.id) }
        }
    }

    // MARK: Current values

    private var facts: [(String, String)] {
        let status = sensors.statuses[meter.id]
        let last = history.samples.last
        var out: [(String, String)] = []
        let t = status?.temperature ?? last?.temperature
        let h = status?.humidity ?? last?.humidity
        let unit = store.layout.temperatureUnit
        if let t { out.append(("Temperature", "\(decimal(unit.value(t)))\(unit.symbol)")) }
        if let h { out.append(("Humidity", "\(Int(h))%")) }
        if let t, let h {
            out.append(("Dew point", "\(decimal(unit.value(Air.dewPoint(t, h))))\(unit.symbol)"))
            out.append(("Absolute humidity", "\(decimal(Air.absoluteHumidity(t, h))) g/m³"))
            out.append(("VPD", "\(decimal(Air.vpd(t, h), 2)) kPa"))
        }
        if let co2 = status?.co2 ?? last?.co2 { out.append(("CO₂", "\(co2) ppm")) }
        if let light = status?.lightLevel { out.append(("Light level", "\(light) of 20")) }
        if let battery = status?.battery { out.append(("Battery", "\(battery)%")) }
        if let version = status?.version { out.append(("Firmware", version)) }
        return out
    }

    private var now: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 14) {
            ForEach(facts, id: \.0) { fact in
                VStack(alignment: .leading, spacing: 2) {
                    Text(fact.0).scaledFont(12, .semibold).foregroundStyle(Theme.secondaryText)
                    Text(fact.1).scaledFont(20, .bold)
                }
            }
        }
        .card()
    }

    // MARK: Getting history

    private var historyPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("History").scaledFont(19, .semibold)
            Text(historyNote).scaledFont(14).foregroundStyle(Theme.secondaryText)
            if let download = sensors.download, download.deviceID == meter.id {
                ProgressView(value: download.fraction).tint(Theme.accent)
                HStack {
                    Text(download.total > 0 ? "\(download.done) of \(download.total)" : "Looking for the thermometer…")
                        .scaledFont(13)
                    Spacer()
                    Button("Stop") { sensors.cancelDownload() }.scaledFont(15, .semibold)
                }
            } else {
                Button { sensors.downloadHistory(meter) } label: {
                    Label("Download from thermometer", systemImage: "antenna.radiowaves.left.and.right")
                }
                .buttonStyle(.soft)
                .disabled(sensors.isDemo || sensors.download != nil)
                Button { importing = true } label: { Label("Import CSV from the SwitchBot app", systemImage: "square.and.arrow.down") }
                    .buttonStyle(.soft)
                    .disabled(sensors.isDemo)
            }
            if let message = sensors.messages[meter.id] {
                Text(message).scaledFont(14).foregroundStyle(Theme.accent)
            }
            ForEach(sensors.nearby[meter.id] ?? []) { found in
                Button("\(found.name) (signal \(found.signal))") { sensors.downloadHistory(meter, picked: found.id) }
                    .scaledFont(15, .semibold)
            }
        }
        .card()
    }

    private var historyNote: String {
        guard let first = history.samples.first else {
            return "Stand near the thermometer and download what it has stored. The first time can take several minutes; keep the app open."
        }
        return "\(history.samples.count) readings saved, since \(first.date.formatted(date: .abbreviated, time: .shortened))."
    }
}

/// Limits that send a warning.
private struct AlertPanel: View {
    @Environment(SensorStore.self) private var sensors
    let meter: Thermometer
    @Environment(HomeStore.self) private var store
    @State private var isDenied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Alerts").scaledFont(19, .semibold)
            Text("Get a notification when a reading crosses a limit. iOS decides how often the app may check while it is closed, so a warning can come late.")
                .scaledFont(14).foregroundStyle(Theme.secondaryText)
            let degrees = store.layout.temperatureUnit
            row("Warmer than", \.maxTemperature, start: 26, step: degrees.fahrenheit ? 1 : 0.5, unit: "°", in: -30...60, degrees: degrees)
            row("Colder than", \.minTemperature, start: 16, step: degrees.fahrenheit ? 1 : 0.5, unit: "°", in: -30...60, degrees: degrees)
            row("More humid than", \.maxHumidity, start: 65, step: 1, unit: "%", in: 0...100)
            row("Drier than", \.minHumidity, start: 35, step: 1, unit: "%", in: 0...100)
            if isDenied {
                Text("Notifications are off for Switchboard. Allow them in iOS Settings > Notifications.").scaledFont(14).foregroundStyle(Theme.accent)
            }
        }
        .card()
    }

    private func row(_ title: String, _ limit: WritableKeyPath<ClimateAlert, Double?>, start: Double, step: Double, unit: String,
                     in range: ClosedRange<Double>, degrees: TemperatureUnit = TemperatureUnit()) -> some View {
        let value = sensors.alerts[meter.id]?[keyPath: limit]
        func set(_ new: Double?) {
            var alert = sensors.alerts[meter.id] ?? ClimateAlert()
            alert[keyPath: limit] = new
            sensors.setAlert(alert, for: meter.id)
        }
        return HStack {
            Text(title).scaledFont(15, .semibold)
            Spacer()
            if let value {
                // Stored in Celsius, stepped and shown in the chosen unit.
                let shown = degrees.fahrenheit ? degrees.value(value).rounded() : value
                Stepper(value: Binding(get: { shown }, set: { set(degrees.celsius($0)) }),
                        in: degrees.value(range.lowerBound)...degrees.value(range.upperBound), step: step) {
                    Text(String(format: "%g", shown) + unit).scaledFont(15, .semibold).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
                }
                .accessibilityLabel(title)
            }
            Toggle(title, isOn: Binding(get: { value != nil }, set: { on in
                Haptics.tap()
                set(on ? start : nil)
                if on, !sensors.isDemo { Task { isDenied = !(await Notifications.requestPermission()) } }
            }))
            .labelsHidden().tint(Theme.accent)
        }
        .frame(minHeight: 36)
    }
}

/// Chart of one measure over a period. The points are worked out in the background and only when the
/// readings or choices change, so touching the chart stays smooth however long the history is.
private struct HistoryChart: View {
    let history: History
    let isLoading: Bool
    let measuresCO2: Bool
    let unit: TemperatureUnit

    private struct Request: Equatable {
        var unit: TemperatureUnit
        var metric: Metric
        var period: Period
        var count: Int
        var last: Sample?
    }

    @State private var metric = Metric.temperature
    @State private var period = Period.day
    @State private var summary: History.Summary?
    @State private var touched: Date?

    private var request: Request {
        Request(unit: unit, metric: metric, period: period, count: history.samples.count, last: history.samples.last)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Measure", selection: $metric) {
                ForEach(Metric.allCases.filter { $0 != .co2 || measuresCO2 }) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            Picker("Period", selection: $period) {
                ForEach(Period.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)

            if let summary, !summary.buckets.isEmpty {
                chart(summary)
            } else {
                Text(isLoading || summary == nil ? "" : "No readings for this period yet.")
                    .scaledFont(14).foregroundStyle(Theme.secondaryText)
                    .frame(maxWidth: .infinity, minHeight: 200)
            }
        }
        .padding(18)
        .glass()
        .task(id: request) {
            let history = self.history, metric = self.metric, unit = self.unit, start = period.start
            let result = await Task.detached(priority: .userInitiated) {
                history.summary(since: start) { metric.value($0, unit) }
            }.value
            if !Task.isCancelled { summary = result }
        }
    }

    @ViewBuilder private func chart(_ summary: History.Summary) -> some View {
        let selected = touched.flatMap { t in
            summary.buckets.min { abs($0.date.timeIntervalSince(t)) < abs($1.date.timeIntervalSince(t)) }
        }
        let digits = metric == .co2 ? 0 : 1
        Text(selected.map { "\($0.date.formatted(date: .abbreviated, time: .shortened)): \(decimal($0.average, digits))\(metric.unit)" }
             ?? "Touch the chart to read a point")
            .scaledFont(13, .semibold)
        Chart {
            ForEach(summary.buckets) { b in
                AreaMark(x: .value("Time", b.date), yStart: .value("Low", b.low), yEnd: .value("High", b.high))
                    .foregroundStyle(metric.color.opacity(0.25))
                LineMark(x: .value("Time", b.date), y: .value("Average", b.average))
                    .foregroundStyle(metric.color)
            }
            if let selected {
                RuleMark(x: .value("Selected", selected.date)).foregroundStyle(.white.opacity(0.6))
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXSelection(value: $touched)
        .frame(height: 200)

        HStack {
            ForEach([("Lowest", summary.low), ("Average", summary.average), ("Highest", summary.high)], id: \.0) { item in
                VStack(spacing: 2) {
                    Text(item.0).scaledFont(12, .semibold).foregroundStyle(Theme.secondaryText)
                    Text(item.1.map { decimal($0, digits) + metric.unit } ?? "–").scaledFont(18, .bold)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
}

/// Connects a SwitchBot account with the token and secret key from the SwitchBot app.
struct SwitchBotSetupView: View {
    @Environment(SensorStore.self) private var sensors
    @Environment(\.dismiss) private var dismiss
    @State private var token = ""
    @State private var secret = ""
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        Screen {
            ScreenTitle("SwitchBot").padding(.top, 14)
            Steps(steps: [
                .init(text: "In the SwitchBot app, open Profile > Preferences > About."),
                .init(text: "Tap \"App Version\" 10 times. \"Developer Options\" appears; open it."),
                .init(text: "Copy the Token and the Secret Key into the fields below."),
                .init(text: "For live values and control, your devices need a SwitchBot Hub with Cloud Services switched on (in each device's settings)."),
            ])
            VStack(alignment: .leading, spacing: 12) {
                FormField("Token", text: $token, isSecret: true)
                FormField("Secret Key", text: $secret, isSecret: true)
            }
            .textInputAutocapitalization(.never)
            .card()
            if let message { Text(message).scaledFont(14).foregroundStyle(Theme.accent).padding(.horizontal, 6) }
            Button(busy ? "Connecting…" : "Connect") { Task { await connect() } }
                .buttonStyle(.primary)
                .disabled(token.isEmpty || secret.isEmpty || busy)
            Button("Cancel") { dismiss() }.scaledFont(16, .semibold).frame(maxWidth: .infinity, minHeight: 44)
        }
    }

    private func connect() async {
        busy = true
        defer { busy = false }
        do {
            try await sensors.connect(token: token.trimmingCharacters(in: .whitespacesAndNewlines),
                                      secret: secret.trimmingCharacters(in: .whitespacesAndNewlines))
            dismiss()
        } catch {
            message = error.localizedDescription
        }
    }
}
