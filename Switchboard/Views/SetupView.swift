import SwiftUI

struct SetupView: View {
    @Environment(HomeStore.self) private var store
    @State private var host = ""
    @State private var found: [String] = []
    @State private var busy = false
    @State private var message: String?
    @State private var showTuya = false

    var body: some View {
        ZStack {
            Backdrop()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Switchboard").font(.system(size: 42, weight: .bold)).padding(.leading, 6)
                    Text("Connect your Philips Hue Bridge to see and control your lights.")
                        .font(.system(size: 16)).foregroundStyle(Theme.secondaryText).padding(.leading, 6)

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
                                if found.isEmpty { message = "No bridge found automatically. Enter its IP address (see the Hue app › Settings › Bridges)." }
                                busy = false
                            }
                        } label: {
                            Label("Find my bridge", systemImage: "dot.radiowaves.left.and.right")
                                .font(.system(size: 16, weight: .semibold))
                        }
                        .foregroundStyle(.white)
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
                                do { try await store.pair(host: host.trimmingCharacters(in: .whitespaces)); message = nil }
                                catch { message = error.localizedDescription }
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
    }
}
