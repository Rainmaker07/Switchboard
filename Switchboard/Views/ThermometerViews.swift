import SwiftUI
import Charts
import UniformTypeIdentifiers

private func decimal(_ v: Double, _ digits: Int = 1) -> String { String(format: "%.\(digits)f", v) }

/// The list of thermometers on the Devices tab.
struct ThermometerSection: View {
    @Environment(SensorStore.self) private var sensors
    @State private var selected: Thermometer?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            rows
        }
        .sheet(item: $selected) { ThermometerDetail(meter: $0) }
    }

    @ViewBuilder private var rows: some View {
        SectionLabel("Thermometers")
        ErrorBanner(message: sensors.error)
        if sensors.thermometers.isEmpty {
            EmptyCard(title: "No thermometers yet",
                      text: sensors.connected ? "No SwitchBot thermometers were found in your account."
                          : "Connect SwitchBot in Settings and your thermometers will show up here.")
        }
        ForEach(sensors.thermometers) { meter in
            Button { selected = meter } label: { card(meter) }
                .buttonStyle(.plain)
                .accessibilityIdentifier("meter-\(meter.name)")
        }
    }

    private func card(_ meter: Thermometer) -> some View {
        let status = sensors.statuses[meter.id]
        let last = sensors.histories[meter.id]?.samples.last
        let temperature = status?.temperature ?? last?.temperature
        let humidity = status?.humidity ?? last?.humidity
        return HStack(spacing: 14) {
            Image(systemName: "thermometer.medium").font(.system(size: 22, weight: .medium)).frame(width: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(meter.name).font(.system(size: 19, weight: .semibold))
                Text([humidity.map { "\(Int($0))% humidity" }, status?.co2.map { "\($0) ppm" }]
                        .compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 14)).foregroundStyle(Theme.secondaryText)
            }
            Spacer()
            Text(temperature.map { "\(decimal($0))°" } ?? "–").font(.system(size: 34, weight: .bold)).tracking(-0.5)
            Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.secondaryText)
        }
        .padding(18)
        .glass()
        .contentShape(Rectangle())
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

    func value(_ s: Sample) -> Double? {
        switch self {
        case .temperature: return s.temperature
        case .humidity: return s.humidity
        case .dewPoint: return s.humidity.map { Air.dewPoint(s.temperature, $0) }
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
    @Environment(\.dismiss) private var dismiss
    let meter: Thermometer

    @State private var importing = false

    private var history: History { sensors.histories[meter.id] ?? History() }

    var body: some View {
        ZStack {
            Backdrop()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(meter.name).font(.system(size: 32, weight: .bold))
                            Text("SwitchBot \(meter.typeName)").font(.system(size: 14)).foregroundStyle(Theme.secondaryText)
                        }
                        Spacer()
                        Button("Done") { dismiss() }.font(.system(size: 17, weight: .semibold))
                    }
                    .padding(.horizontal, 6)

                    now
                    HistoryChart(history: history, measuresCO2: meter.measuresCO2)
                    if meter.storesHistory { historyPanel }
                }
                .padding(16)
                .foregroundStyle(.white)
            }
            .scrollIndicators(.hidden)
        }
        .onAppear { sensors.clearDownloadMessage() }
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
        if let t { out.append(("Temperature", "\(decimal(t))°C")) }
        if let h { out.append(("Humidity", "\(Int(h))%")) }
        if let t, let h {
            out.append(("Dew point", "\(decimal(Air.dewPoint(t, h)))°C"))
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
                    Text(fact.0).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.secondaryText)
                    Text(fact.1).font(.system(size: 20, weight: .bold))
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glass()
    }

    // MARK: Getting history

    private var historyPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("History").font(.system(size: 19, weight: .semibold))
            Text(historyNote).font(.system(size: 14)).foregroundStyle(Theme.secondaryText)
            if let download = sensors.download, download.deviceID == meter.id {
                ProgressView(value: download.fraction).tint(Theme.accent)
                HStack {
                    Text(download.total > 0 ? "\(download.done) of \(download.total)" : "Looking for the thermometer…")
                        .font(.system(size: 13))
                    Spacer()
                    Button("Stop") { sensors.cancelDownload() }.font(.system(size: 15, weight: .semibold))
                }
            } else {
                button("Download from thermometer", "antenna.radiowaves.left.and.right") { sensors.downloadHistory(meter) }
                    .disabled(sensors.isDemo || sensors.download != nil)
                button("Import CSV from the SwitchBot app", "square.and.arrow.down") { importing = true }
                    .disabled(sensors.isDemo)
            }
            if let message = sensors.downloadMessage {
                Text(message).font(.system(size: 14)).foregroundStyle(Theme.accent)
            }
            ForEach(sensors.nearby) { found in
                Button("\(found.name) (signal \(found.signal))") { sensors.downloadHistory(meter, picked: found.id) }
                    .font(.system(size: 15, weight: .semibold))
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glass()
    }

    private var historyNote: String {
        guard let first = history.samples.first else {
            return "Stand near the thermometer and download what it has stored. The first time can take several minutes; keep the app open."
        }
        return "\(history.samples.count) readings saved, since \(first.date.formatted(date: .abbreviated, time: .shortened))."
    }

    private func button(_ title: String, _ icon: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Label(title, systemImage: icon)
                .font(.system(size: 15, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(.white.opacity(0.18), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Chart of one measure over a period. The points are worked out in the background and only when the
/// readings or choices change, so touching the chart stays smooth however long the history is.
private struct HistoryChart: View {
    let history: History
    let measuresCO2: Bool

    private struct Request: Equatable {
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
        Request(metric: metric, period: period, count: history.samples.count, last: history.samples.last)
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
                Text(summary == nil ? "" : "No readings for this period yet.")
                    .font(.system(size: 14)).foregroundStyle(Theme.secondaryText)
                    .frame(maxWidth: .infinity, minHeight: 200)
            }
        }
        .padding(18)
        .glass()
        .task(id: request) {
            let history = self.history, metric = self.metric, start = period.start
            let result = await Task.detached(priority: .userInitiated) {
                history.summary(since: start) { metric.value($0) }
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
            .font(.system(size: 13, weight: .semibold))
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
                    Text(item.0).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.secondaryText)
                    Text(item.1.map { decimal($0, digits) + metric.unit } ?? "–").font(.system(size: 18, weight: .bold))
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
}

/// Connects a SwitchBot account with the token and secret key from the SwitchBot app.
struct SwitchBotSetupView: View {
    @Environment(SensorStore.self) private var sensors
    @Environment(HomeStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var token = ""
    @State private var secret = ""
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        ZStack {
            Backdrop()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("SwitchBot").font(.system(size: 42, weight: .bold)).padding(.leading, 6)
                    Text("In the SwitchBot app: Profile > Preferences > About, tap \"App Version\" 10 times, then open Developer Options and copy the Token and Secret Key here.\n\nTo get live values, your thermometers need a SwitchBot Hub and Cloud Services switched on.")
                        .font(.system(size: 15)).foregroundStyle(Theme.secondaryText).padding(.horizontal, 6)

                    VStack(alignment: .leading, spacing: 12) {
                        field("Token", text: $token)
                        field("Secret Key", text: $secret)
                    }
                    .padding(18)
                    .glass()

                    if let message {
                        Text(message).font(.system(size: 14)).foregroundStyle(Theme.accent).padding(.horizontal, 6)
                    }

                    Button {
                        Task { await connect() }
                    } label: {
                        Text(busy ? "Connecting…" : "Connect")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(Color(red: 0.17, green: 0.11, blue: 0.02))
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .background(Theme.accent, in: Capsule())
                    }
                    .disabled(token.isEmpty || secret.isEmpty || busy)

                    Button("Cancel") { dismiss() }
                        .font(.system(size: 16, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .padding(16)
                .foregroundStyle(.white)
            }
        }
    }

    private func field(_ title: String, text: Binding<String>) -> some View {
        SecureField(title, text: text)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .padding(14)
            .background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .accessibilityLabel(title)
    }

    private func connect() async {
        busy = true
        defer { busy = false }
        do {
            try await sensors.connect(token: token.trimmingCharacters(in: .whitespacesAndNewlines),
                                      secret: secret.trimmingCharacters(in: .whitespacesAndNewlines))
            store.leaveDemo()  // don't mix real thermometers with demo lights
            dismiss()
        } catch {
            message = error.localizedDescription
        }
    }
}
