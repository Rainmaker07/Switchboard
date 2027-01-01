import SwiftUI
import WidgetKit

struct RootView: View {
    @Environment(HomeStore.self) private var store
    @Environment(SensorStore.self) private var sensors
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        content
            // Beyond this size the controls no longer fit next to their names.
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .onChange(of: scenePhase) { _, phase in
                // Nothing keeps running in the background; coming back fetches fresh data.
                if phase == .active { Task { await store.activate() }; sensors.start() }
                if phase == .background {
                    store.suspend()
                    sensors.stop()
                    AlertCheck.schedule(sensors)
                    if !store.isDemo { SwitchboardShortcuts.updateAppShortcutParameters() }  // the names Siri knows
                    WidgetCenter.shared.reloadAllTimelines()
                    if #available(iOS 18, *) { ControlCenter.shared.reloadAllControls() }
                }
            }
            .onChange(of: store.isDemo) { _, demo in
                if demo { sensors.useDemo() } else { sensors.leaveDemo() }
            }
            .task { store.startPolling(); sensors.start() }
    }

    @ViewBuilder private var content: some View {
        if store.state == .needsSetup && !sensors.connected {
            SetupView()
        } else {
            TabView {
                HomeView().tabItem { Label("Home", systemImage: "house.fill") }
                DevicesView().tabItem { Label("Devices", systemImage: "square.grid.2x2.fill") }
                SettingsView().tabItem { Label("Settings", systemImage: "slider.horizontal.3") }
            }
            .tint(.white)
        }
    }
}

struct SettingsView: View {
    @Environment(HomeStore.self) private var store
    @Environment(SensorStore.self) private var sensors
    @State private var connecting: Service?
    @State private var disconnecting: Service?

    private static var versionString: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "?"
        let b = info?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }

    var body: some View {
        Screen {
            ScreenTitle("Settings")
            SectionLabel("Services")
            ForEach(Service.allCases) { card($0) }
            if store.isDemo { Button("Leave demo") { store.leaveDemo() }.buttonStyle(.glassWide) }
            SectionLabel("Temperature")
            Picker("Temperature", selection: Binding(get: { store.layout.fahrenheit }, set: { store.layout.fahrenheit = $0 })) {
                Text("Celsius").tag(false)
                Text("Fahrenheit").tag(true)
            }
            .pickerStyle(.segmented)
            SectionLabel("Widgets and Siri")
            Steps(steps: [
                .init(text: "Home Screen: hold an empty spot, tap Edit > Add Widget and choose Switchboard. It shows your favorites; hold a card in this app to add one."),
                .init(text: "Lock Screen: hold it, tap Customize, then tap below the clock."),
                .init(text: "Control Center (iOS 18): open it, hold an empty spot, tap Add a Control and search for Switchboard."),
                .init(text: "Siri: say \"Turn off all lights in Switchboard\", or build your own in the Shortcuts app."),
            ])
            SectionLabel("App icon")
            IconPicker()
            Text("Switchboard \(Self.versionString)").font(.footnote).foregroundStyle(Theme.secondaryText)
                .frame(maxWidth: .infinity).padding(.top, 8)
        }
        .sheet(item: $connecting) { $0.setup }
        .confirmationDialog("Disconnect \(disconnecting?.title ?? "")?",
                            isPresented: Binding(get: { disconnecting != nil }, set: { if !$0 { disconnecting = nil } }),
                            titleVisibility: .visible, presenting: disconnecting) { service in
            Button("Disconnect", role: .destructive) { disconnect(service) }
        } message: { _ in
            Text("Its devices disappear from this app until you connect it again. Your rooms, scenes and history are kept.")
        }
    }

    private func isConnected(_ service: Service) -> Bool {
        switch service {
        case .hue: return store.hueConnected
        case .smartLife: return store.tuyaConnected
        case .switchBot: return sensors.connected
        }
    }

    private func detail(_ service: Service) -> String {
        if store.isDemo || (service == .switchBot && sensors.isDemo) { return "Demo" }
        guard isConnected(service) else { return "Not connected" }
        switch service {
        case .hue: return "Bridge \(store.bridgeHost ?? "")"
        case .smartLife:
            return store.localCapableCount > 0
                ? "\(store.localDeviceCount) of \(store.localCapableCount) devices controlled over your Wi-Fi" : "Controlled through the cloud"
        case .switchBot:
            let count = sensors.thermometers.count + store.accessories.count + store.allLights.filter { $0.source == .switchBot }.count
            return "\(count) device\(count == 1 ? "" : "s")"
        }
    }

    private func card(_ service: Service) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Image(systemName: service.symbol).scaledFont(22, .medium).frame(width: 32)
                VStack(alignment: .leading, spacing: 3) {
                    Text(service.title).scaledFont(19, .semibold)
                    Text(detail(service)).scaledFont(14).foregroundStyle(Theme.secondaryText)
                }
                Spacer()
                if isConnected(service) { Image(systemName: "checkmark.circle.fill").scaledFont(20, .medium).foregroundStyle(.green) }
            }
            if service == .smartLife { ErrorBanner(message: store.tuyaError) }
            if isConnected(service) {
                Button("Disconnect \(service.title)") { disconnecting = service }.buttonStyle(.soft)
            } else {
                Button("Connect \(service.title)") { connecting = service }.buttonStyle(.soft)
            }
        }
        .card()
    }

    private func disconnect(_ service: Service) {
        switch service {
        case .hue: store.disconnectHue()
        case .smartLife: store.disconnectTuya()
        case .switchBot: sensors.disconnect()
        }
    }
}

struct AppIconOption: Identifiable {
    let title: String
    /// Name passed to `setAlternateIconName`; nil selects the primary icon.
    let alternateName: String?
    let preview: String
    var id: String { title }

    static let all: [AppIconOption] = [
        AppIconOption(title: "Dial", alternateName: nil, preview: "PreviewDial"),
        AppIconOption(title: "Tiles", alternateName: "Tiles", preview: "PreviewTiles"),
        AppIconOption(title: "Faders", alternateName: "Faders", preview: "PreviewFaders"),
        AppIconOption(title: "Hub", alternateName: "Hub", preview: "PreviewHub"),
        AppIconOption(title: "Gauge", alternateName: "Gauge", preview: "PreviewGauge"),
    ]
}

/// Lets the user switch the home-screen icon between the five bundled designs.
struct IconPicker: View {
    @State private var current: String? = UIApplication.shared.alternateIconName
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                ForEach(AppIconOption.all) { option in
                    Button { select(option) } label: {
                        VStack(spacing: 6) {
                            Image(option.preview)
                                .resizable()
                                .frame(width: 52, height: 52)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(.white, lineWidth: current == option.alternateName ? 3 : 0)
                                )
                                .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
                            Text(option.title).scaledFont(11, .semibold)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Icon \(option.title)")
                    .accessibilityAddTraits(current == option.alternateName ? .isSelected : [])
                    if option.id != AppIconOption.all.last?.id { Spacer(minLength: 0) }
                }
            }
            if let error {
                Text(error).scaledFont(13).foregroundStyle(Theme.accent)
                    .accessibilityIdentifier("icon-error")
            }
        }
        .card()
    }

    private static func message(for err: Error) -> String {
        #if targetEnvironment(simulator)
        // Headless simulators can't load the system's "icon changed" alert (POSIX error 5).
        let ns = err as NSError
        if ns.domain == NSPOSIXErrorDomain && ns.code == 5 {
            return "Icon switching isn't available in the iOS Simulator. Try it on an iPhone."
        }
        #endif
        return err.localizedDescription
    }

    private func select(_ option: AppIconOption) {
        guard UIApplication.shared.supportsAlternateIcons else {
            error = "This device doesn't support alternate icons."
            return
        }
        UIApplication.shared.setAlternateIconName(option.alternateName) { err in
            DispatchQueue.main.async {
                if let err {
                    error = Self.message(for: err)
                } else {
                    error = nil
                    current = option.alternateName
                }
            }
        }
    }
}
