import SwiftUI

struct RootView: View {
    @Environment(HomeStore.self) private var store
    @Environment(SensorStore.self) private var sensors
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        content
            .onChange(of: scenePhase) { _, phase in
                // Nothing runs in the background; coming back fetches fresh data.
                if phase == .active { Task { await store.activate() }; sensors.start() }
                if phase == .background { store.suspend(); sensors.stop() }
            }
            .onChange(of: store.isDemo) { _, demo in
                if demo { sensors.useDemo() } else { sensors.leaveDemo() }
            }
            .task { sensors.start() }
    }

    @ViewBuilder private var content: some View {
        if store.state == .needsSetup && !sensors.connected {
            SetupView()
        } else {
            TabView {
                HomeView()
                    .tabItem { Label("Home", systemImage: "house.fill") }
                PlaceholderView(title: "Automations", systemImage: "bolt.fill",
                                message: "Schedules and routines across all your devices are coming soon.")
                    .tabItem { Label("Automations", systemImage: "bolt.fill") }
                DevicesView()
                    .tabItem { Label("Devices", systemImage: "square.grid.2x2.fill") }
                SettingsView()
                    .tabItem { Label("Settings", systemImage: "slider.horizontal.3") }
            }
            .tint(.white)
        }
    }
}

struct PlaceholderView: View {
    let title: String
    let systemImage: String
    let message: String

    var body: some View {
        ZStack {
            Backdrop()
            VStack(spacing: 14) {
                Image(systemName: systemImage).font(.system(size: 34, weight: .medium))
                Text(title).font(.system(size: 28, weight: .bold))
                Text(message).font(.system(size: 15)).multilineTextAlignment(.center)
                    .foregroundStyle(Theme.secondaryText)
            }
            .padding(28)
            .glass()
            .padding(24)
        }
    }
}

struct SettingsView: View {
    @Environment(HomeStore.self) private var store
    @State private var showTuya = false
    @State private var showHue = false
    @State private var showSwitchBot = false
    @Environment(SensorStore.self) private var sensors

    private static var versionString: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "?"
        let b = info?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }

    var body: some View {
        ZStack {
            Backdrop()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Settings").font(.system(size: 42, weight: .bold)).padding(.leading, 6)
                    SectionLabel("Services")
                    serviceCard(title: "Philips Hue",
                                detail: store.isDemo ? "Demo Bridge" : (store.bridgeHost ?? "Not connected"),
                                note: store.isDemo ? "Demo data, no bridge connected" : nil)
                    if store.isDemo {
                        action("Leave demo") { store.leaveDemo() }
                    } else if store.hueConnected {
                        action("Disconnect Hue bridge") { store.disconnectHue() }
                    } else {
                        action("Connect Hue bridge") { showHue = true }
                    }
                    serviceCard(title: "Smart Life",
                                detail: store.tuyaAccount.map { "Account \($0)" } ?? "Not connected",
                                note: store.tuyaConnected ? localNote : nil)
                    if store.tuyaConnected {
                        action("Disconnect Smart Life") { store.disconnectTuya() }
                    } else {
                        action("Connect Smart Life") { showTuya = true }
                    }
                    serviceCard(title: "SwitchBot",
                                detail: sensors.connected ? "\(sensors.thermometers.count) thermometer\(sensors.thermometers.count == 1 ? "" : "s")" : (sensors.isDemo ? "Demo thermometers" : "Not connected"),
                                note: nil)
                    if sensors.connected {
                        action("Disconnect SwitchBot") { sensors.disconnect() }
                    } else {
                        action("Connect SwitchBot") { showSwitchBot = true }
                    }
                    SectionLabel("App icon")
                    IconPicker()
                    Text("Switchboard \(Self.versionString)").font(.footnote).foregroundStyle(Theme.secondaryText)
                        .frame(maxWidth: .infinity).padding(.top, 8)
                }
                .padding(16)
                .foregroundStyle(.white)
            }
            .scrollIndicators(.hidden)
        }
        .sheet(isPresented: $showTuya) { TuyaSetupView() }
        .sheet(isPresented: $showHue) { HuePairingSheet() }
        .sheet(isPresented: $showSwitchBot) { SwitchBotSetupView() }
    }

    /// Explains whether Smart Life devices are controlled over the home network (fast, no cloud limits).
    private var localNote: String {
        let control = store.localCapableCount > 0
            ? "Home network control: \(store.localDeviceCount) of \(store.localCapableCount) devices"
            : "Using the Smart Life cloud"
        return control + (store.tuyaError.map { "\n\n\($0)" } ?? "")
    }

    private func serviceCard(title: String, detail: String, note: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 13, weight: .semibold)).tracking(1.2).foregroundStyle(Theme.secondaryText)
            Text(detail).font(.system(size: 19, weight: .semibold))
            if let note { Text(note).font(.system(size: 14)).foregroundStyle(Theme.secondaryText) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .glass()
    }

    private func action(_ title: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 52)
                .glass(radius: 26)
        }
        .buttonStyle(.plain)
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
                            Text(option.title).font(.system(size: 11, weight: .semibold))
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Icon \(option.title)")
                    .accessibilityAddTraits(current == option.alternateName ? .isSelected : [])
                    if option.id != AppIconOption.all.last?.id { Spacer(minLength: 0) }
                }
            }
            if let error {
                Text(error).font(.system(size: 13)).foregroundStyle(Theme.accent)
                    .accessibilityIdentifier("icon-error")
            }
        }
        .padding(18)
        .glass()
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
