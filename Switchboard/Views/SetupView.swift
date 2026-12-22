import SwiftUI

struct SetupView: View {
    @Environment(HomeStore.self) private var store
    @State private var showTuya = false
    @State private var showSwitchBot = false

    var body: some View {
        ZStack {
            Backdrop()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Control Center").font(.system(size: 42, weight: .bold)).padding(.leading, 6)
                    Text("Connect your Philips Hue Bridge to see and control your lights.")
                        .font(.system(size: 16)).foregroundStyle(Theme.secondaryText).padding(.leading, 6)

                    HuePairingForm()

                    Button {
                        showTuya = true
                    } label: {
                        Text("Connect Smart Life lights instead")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .glass(radius: 26)
                    }
                    .buttonStyle(.plain)

                    Button {
                        showSwitchBot = true
                    } label: {
                        Text("Connect SwitchBot thermometers")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .glass(radius: 26)
                    }
                    .buttonStyle(.plain)

                    Button {
                        store.useDemo()
                    } label: {
                        Text("Try the demo")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .glass(radius: 26)
                    }
                    .buttonStyle(.plain)
                }
                .padding(16)
                .foregroundStyle(.white)
            }
        }
        .sheet(isPresented: $showTuya) { TuyaSetupView() }
        .sheet(isPresented: $showSwitchBot) { SwitchBotSetupView() }
    }
}

/// Pairing from Settings, e.g. after connecting Smart Life first.
struct HuePairingSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Backdrop()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Philips Hue").font(.system(size: 42, weight: .bold)).padding(.leading, 6)
                    HuePairingForm(onPaired: { dismiss() })
                    Button("Cancel") { dismiss() }
                        .font(.system(size: 16, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .padding(16)
                .foregroundStyle(.white)
            }
        }
    }
}

/// Bridge address, "find my bridge" and the Pair button.
struct HuePairingForm: View {
    @Environment(HomeStore.self) private var store
    var onPaired: () -> Void = {}
    @State private var host = ""
    @State private var found: [String] = []
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionLabel("Bridge address")
            VStack(alignment: .leading, spacing: 12) {
                TextField("e.g. 192.168.1.20", text: $host)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.numbersAndPunctuation)
                    .padding(14)
                    .background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .accessibilityLabel("Bridge address")
                ForEach(found, id: \.self) { ip in
                    Button(ip) { host = ip }.font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.accent)
                }
                Button {
                    Task {
                        busy = true
                        found = await store.discoverBridges()
                        if let first = found.first, host.isEmpty { host = first }
                        message = found.isEmpty ? "No bridge found automatically. Enter its IP address (see the Hue app › Settings › Bridges)." : nil
                        busy = false
                    }
                } label: {
                    Label("Find my bridge", systemImage: "dot.radiowaves.left.and.right")
                        .font(.system(size: 16, weight: .semibold))
                }
                .foregroundStyle(.white)
                .disabled(busy)
            }
            .padding(18)
            .glass()

            SectionLabel("Then")
            VStack(alignment: .leading, spacing: 12) {
                Text("1. Press the round link button on top of your bridge.\n2. Tap Pair within 30 seconds.")
                    .font(.system(size: 15)).foregroundStyle(Theme.secondaryText)
                Button {
                    Task {
                        busy = true
                        do {
                            try await store.pair(host: host)
                            message = nil
                            onPaired()
                        } catch { message = error.localizedDescription }
                        busy = false
                    }
                } label: {
                    Text(busy ? "Working…" : "Pair")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color(red: 0.17, green: 0.11, blue: 0.02))
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(Theme.accent, in: Capsule())
                }
                .disabled(host.trimmingCharacters(in: .whitespaces).isEmpty || busy)
            }
            .padding(18)
            .glass()

            if let message {
                Text(message).font(.system(size: 14)).foregroundStyle(Theme.accent).padding(.horizontal, 6)
            }
        }
    }
}
