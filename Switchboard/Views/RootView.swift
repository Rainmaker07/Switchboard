import SwiftUI

struct RootView: View {
    @Environment(HueStore.self) private var store

    var body: some View {
        switch store.state {
        case .needsSetup:
            SetupView()
        case .connected:
            TabView {
                HomeView()
                    .tabItem { Label("Home", systemImage: "house.fill") }
                PlaceholderView(title: "Automations", systemImage: "bolt.fill",
                                message: "Schedules and routines across all your devices are coming soon.")
                    .tabItem { Label("Automations", systemImage: "bolt.fill") }
                PlaceholderView(title: "Devices", systemImage: "square.grid.2x2.fill",
                                message: "Plugs, locks, sensors and more will join your Hue lights here.")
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
    @Environment(HueStore.self) private var store

    var body: some View {
        ZStack {
            Backdrop()
            VStack(alignment: .leading, spacing: 14) {
                Text("Settings").font(.system(size: 42, weight: .bold)).padding(.leading, 6)
                SectionLabel("Bridge")
                VStack(alignment: .leading, spacing: 6) {
                    Text(store.bridgeHost ?? "—").font(.system(size: 19, weight: .semibold))
                    Text(store.isDemo ? "Demo data — no bridge connected" : "Philips Hue Bridge")
                        .font(.system(size: 14)).foregroundStyle(Theme.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18)
                .glass()
                Button {
                    store.disconnect()
                } label: {
                    Text(store.isDemo ? "Leave demo" : "Disconnect bridge")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .glass(radius: 26)
                }
                .buttonStyle(.plain)
                Spacer()
                Text("Switchboard 0.1.0").font(.footnote).foregroundStyle(Theme.secondaryText)
                    .frame(maxWidth: .infinity)
            }
            .padding(16)
            .foregroundStyle(.white)
        }
    }
}
