import SwiftUI

/// The first screen: pick a service to start with.
struct SetupView: View {
    @Environment(HomeStore.self) private var store
    @State private var service: Service?

    var body: some View {
        Screen {
            ScreenTitle("Switchboard").padding(.top, 24)
            Text("All your smart devices in one app. Start with one service; you can add the others later in Settings.")
                .scaledFont(16).foregroundStyle(Theme.secondaryText).padding(.horizontal, 6)
            ForEach(Service.allCases) { option in
                Button { service = option } label: {
                    HStack(spacing: 14) {
                        Image(systemName: option.symbol).scaledFont(24, .medium).frame(width: 36)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(option.title).scaledFont(19, .semibold)
                            Text(option.about).scaledFont(14).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.leading)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").scaledFont(14, .semibold).foregroundStyle(Theme.secondaryText)
                    }
                    .card()
                }
                .buttonStyle(.plain)
            }
            Button("Try the demo") { store.useDemo() }.buttonStyle(.glassWide).padding(.top, 10)
        }
        .sheet(item: $service) { $0.setup }
    }
}

/// The services that can be connected.
enum Service: String, CaseIterable, Identifiable {
    case hue, smartLife, switchBot
    var id: String { rawValue }

    var title: String {
        switch self {
        case .hue: return "Philips Hue"
        case .smartLife: return "Smart Life"
        case .switchBot: return "SwitchBot"
        }
    }

    var symbol: String {
        switch self {
        case .hue: return "lightbulb.fill"
        case .smartLife: return "snowflake"
        case .switchBot: return "thermometer.medium"
        }
    }

    var about: String {
        switch self {
        case .hue: return "Lights, rooms, zones and scenes. Needs your Hue Bridge and one minute."
        case .smartLife: return "Lights, plugs, fans and air conditioners. Needs a free Tuya account and about 15 minutes."
        case .switchBot: return "Thermometers, lights, curtains, locks and more. Needs two codes from the SwitchBot app."
        }
    }

    @ViewBuilder var setup: some View {
        switch self {
        case .hue: HuePairingView()
        case .smartLife: TuyaSetupView()
        case .switchBot: SwitchBotSetupView()
        }
    }
}

/// Finds the Hue Bridge and pairs with it.
struct HuePairingView: View {
    @Environment(HomeStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var host = ""
    @State private var found: [String] = []
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        Screen {
            ScreenTitle("Philips Hue").padding(.top, 14)
            Steps(steps: [
                .init(text: "Connect your phone to the same Wi-Fi as your Hue Bridge."),
                .init(text: "Tap \"Find my bridge\", or type its address. The Hue app shows it under Settings > My Hue System."),
                .init(text: "Press the round button on top of the bridge."),
                .init(text: "Tap Pair within 30 seconds."),
            ])
            VStack(alignment: .leading, spacing: 12) {
                FormField("Bridge address, e.g. 192.168.1.20", text: $host)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.numbersAndPunctuation)
                if found.count > 1 {
                    ForEach(found, id: \.self) { ip in
                        Button(ip) { host = ip }.scaledFont(15, .semibold).foregroundStyle(Theme.accent)
                    }
                }
                Button { Task { await find() } } label: { Label("Find my bridge", systemImage: "dot.radiowaves.left.and.right") }
                    .buttonStyle(.soft)
                    .disabled(busy)
            }
            .card()
            if let message { Text(message).scaledFont(14).foregroundStyle(Theme.accent).padding(.horizontal, 6) }
            Button(busy ? "Working…" : "Pair") { Task { await pair() } }
                .buttonStyle(.primary)
                .disabled(host.trimmingCharacters(in: .whitespaces).isEmpty || busy)
            Button("Cancel") { dismiss() }.scaledFont(16, .semibold).frame(maxWidth: .infinity, minHeight: 44)
        }
    }

    private func find() async {
        busy = true
        defer { busy = false }
        found = await store.discoverBridges()
        if let first = found.first, host.isEmpty { host = first }
        message = found.isEmpty ? "No bridge found automatically. Type its address instead." : nil
    }

    private func pair() async {
        busy = true
        defer { busy = false }
        do {
            try await store.pair(host: host)
            Haptics.success()
            dismiss()
        } catch { message = error.localizedDescription }
    }
}
