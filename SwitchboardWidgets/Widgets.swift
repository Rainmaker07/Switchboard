import AppIntents
import SwiftUI
import WidgetKit

@main
struct Launcher {
    static func main() {
        if #available(iOS 18, *) { WidgetsWithControls.main() } else { Widgets.main() }
    }
}

struct Widgets: WidgetBundle {
    var body: some Widget {
        ControlsWidget()
        SingleWidget()
        MeterWidget()
    }
}

@available(iOS 18, *)
struct WidgetsWithControls: WidgetBundle {
    var body: some Widget {
        ControlsWidget()
        SingleWidget()
        MeterWidget()
        PowerControl()
        SceneControl()
        AllLightsControl()
    }
}

/// The saved state, checked against the devices at home unless it is brand new (such as right after a tap).
@MainActor
private func freshStore() async -> HomeStore {
    let store = HomeSession.store()
    if store.cacheDate.timeIntervalSinceNow < -20 { await store.refreshLocally() }
    return store
}

// MARK: Favorites and rooms

struct ControlsConfig: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Controls"
    static let description = IntentDescription("Switch your lights and devices.")
    @Parameter(title: "Show", description: "Leave empty to show your favorites.") var items: [HomeEntity]?
}

struct ControlsEntry: TimelineEntry {
    let date = Date()
    let items: [HomeItem]
}

struct ControlsProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> ControlsEntry { ControlsEntry(items: HomeItem.samples) }

    func snapshot(for configuration: ControlsConfig, in context: Context) async -> ControlsEntry {
        let entry = await entry(HomeSession.store(), configuration)
        return context.isPreview && entry.items.isEmpty ? placeholder(in: context) : entry
    }

    func timeline(for configuration: ControlsConfig, in context: Context) async -> Timeline<ControlsEntry> {
        Timeline(entries: [await entry(freshStore(), configuration)], policy: .after(Date(timeIntervalSinceNow: 1800)))
    }

    @MainActor
    private func entry(_ store: HomeStore, _ configuration: ControlsConfig) -> ControlsEntry {
        let chosen = configuration.items ?? []
        let items = chosen.isEmpty ? store.highlights : chosen.compactMap { store.item($0.id) }
        return ControlsEntry(items: items.filter { $0.isOn != nil || $0.kind == .scene })
    }
}

/// A tile that does something when tapped.
struct ActionTile: View {
    let item: HomeItem

    var body: some View {
        Group {
            if item.kind == .scene {
                Button(intent: RunSceneIntent(SceneEntity(id: item.id, name: item.name, room: "", symbol: item.symbol))) { WidgetTile(item: item) }
            } else {
                Button(intent: SwitchIntent(HomeEntity(item), on: item.isOn != true)) { WidgetTile(item: item) }
                    .disabled(!item.online)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.name), \(item.detail)")
    }
}

struct ControlsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ControlsEntry

    var body: some View {
        WidgetGrid(items: entry.items, columns: family == .systemSmall ? 1 : 2, rows: family == .systemLarge ? 6 : 3) {
            ActionTile(item: $0)
        }
        .containerBackground(for: .widget) { WidgetGround() }
    }
}

struct ControlsWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "controls", intent: ControlsConfig.self, provider: ControlsProvider()) { ControlsWidgetView(entry: $0) }
            .configurationDisplayName("Controls")
            .description("Switch your favorites, rooms and devices.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

// MARK: One device on the Lock Screen

struct SingleConfig: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "One Device"
    static let description = IntentDescription("Switch one light, room or device.")
    @Parameter(title: "Show", description: "Leave empty for your first favorite.") var item: HomeEntity?
}

struct SingleProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> ControlsEntry { ControlsEntry(items: Array(HomeItem.samples.prefix(1))) }

    func snapshot(for configuration: SingleConfig, in context: Context) async -> ControlsEntry {
        let entry = await entry(HomeSession.store(), configuration)
        return context.isPreview && entry.items.isEmpty ? placeholder(in: context) : entry
    }

    func timeline(for configuration: SingleConfig, in context: Context) async -> Timeline<ControlsEntry> {
        Timeline(entries: [await entry(freshStore(), configuration)], policy: .after(Date(timeIntervalSinceNow: 1800)))
    }

    @MainActor
    private func entry(_ store: HomeStore, _ configuration: SingleConfig) -> ControlsEntry {
        let item = configuration.item.map { store.item($0.id) } ?? store.highlights.first { $0.isOn != nil }
        return ControlsEntry(items: item.map { [$0] } ?? [])
    }
}

struct SingleWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ControlsEntry

    var body: some View {
        Group {
            if let item = entry.items.first {
                Button(intent: SwitchIntent(HomeEntity(item), on: item.isOn != true)) {
                    if family == .accessoryCircular {
                        ZStack {
                            AccessoryWidgetBackground()
                            Image(systemName: item.symbol).font(.title2).opacity(item.isOn == true ? 1 : 0.5)
                        }
                        .overlay { if item.isOn == true { Circle().strokeBorder(lineWidth: 3) } }
                    } else {
                        HStack {
                            Image(systemName: item.symbol).font(.title3)
                            VStack(alignment: .leading) {
                                Text(item.name).font(.headline).lineLimit(1)
                                Text(item.detail).font(.caption)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(item.name), \(item.detail)")
            } else {
                Image(systemName: "house.fill")
            }
        }
        .containerBackground(for: .widget) { Color.clear }
    }
}

struct SingleWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "single", intent: SingleConfig.self, provider: SingleProvider()) { SingleWidgetView(entry: $0) }
            .configurationDisplayName("One Device")
            .description("Switch one light, room or device from the Lock Screen.")
            .supportedFamilies([.accessoryCircular, .accessoryRectangular])
    }
}

// MARK: Thermometer

struct MeterConfig: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Thermometer"
    static let description = IntentDescription("Temperature and humidity of a SwitchBot thermometer.")
    @Parameter(title: "Thermometer", description: "Leave empty for the first one.") var meter: MeterEntity?
}

struct MeterEntry: TimelineEntry {
    let date = Date()
    let name: String
    let status: SensorStatus?
    var unit = Keychain.decode(HomeLayout.self, HomeStore.layoutKey)?.temperatureUnit ?? TemperatureUnit()
}

struct MeterProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> MeterEntry { MeterEntry(name: "Bedroom", status: SensorStatus(temperature: 21.4, humidity: 48)) }

    func snapshot(for configuration: MeterConfig, in context: Context) async -> MeterEntry {
        let entry = await entry(configuration)
        return context.isPreview && entry.status == nil ? placeholder(in: context) : entry
    }

    func timeline(for configuration: MeterConfig, in context: Context) async -> Timeline<MeterEntry> {
        Timeline(entries: [await entry(configuration)], policy: .after(Date(timeIntervalSinceNow: 1800)))
    }

    private func entry(_ configuration: MeterConfig) async -> MeterEntry {
        let first = try? await MeterEntityQuery().suggestedEntities().first
        guard let meter = configuration.meter ?? first else { return MeterEntry(name: "No thermometer", status: nil) }
        return MeterEntry(name: meter.name, status: await MeterReading.latest(meter.id))
    }
}

struct MeterEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: MeterEntry

    private var temperature: String { entry.status?.temperature.map { entry.unit.text($0) } ?? "–" }
    private var humidity: String { entry.status?.humidity.map { "\(Int($0))%" } ?? "–" }

    var body: some View {
        Group {
            switch family {
            case .accessoryInline: Label("\(temperature) · \(humidity)", systemImage: "thermometer.medium")
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    VStack(spacing: 0) {
                        Text(temperature).font(.system(size: 17, weight: .bold)).minimumScaleFactor(0.6)
                        Text(humidity).font(.system(size: 12))
                    }
                }
            case .accessoryRectangular:
                VStack(alignment: .leading) {
                    Label(entry.name, systemImage: "thermometer.medium").font(.caption).lineLimit(1)
                    Text(temperature).font(.title2.bold())
                    Text("\(humidity) humidity").font(.caption)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            default: MeterWidgetView(name: entry.name, status: entry.status, unit: entry.unit)
            }
        }
        .containerBackground(for: .widget) { if family == .systemSmall { WidgetGround() } }
    }
}

struct MeterWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "meter", intent: MeterConfig.self, provider: MeterProvider()) { MeterEntryView(entry: $0) }
            .configurationDisplayName("Thermometer")
            .description("Temperature and humidity at a glance.")
            .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}
