import SwiftUI

/// Connects a Tuya (Smart Life) account through a Tuya IoT Cloud project.
struct TuyaSetupView: View {
    @Environment(HomeStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var accessID = ""
    @State private var accessSecret = ""
    @State private var uid = ""
    @State private var region: TuyaRegion = .eu
    @State private var busy = false
    @State private var message: String?

    private var ready: Bool {
        ![accessID, accessSecret, uid].contains { $0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    var body: some View {
        ZStack {
            Backdrop()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Smart Life").font(.system(size: 42, weight: .bold)).padding(.leading, 6)
                    Text("Create a free Cloud project at iot.tuya.com, link your Smart Life app account to it (Smart Life runs on the Tuya cloud) (Devices > Link App Account), then copy the project's Access ID and Access Secret and your account's UID here.")
                        .font(.system(size: 15)).foregroundStyle(Theme.secondaryText).padding(.horizontal, 6)

                    VStack(alignment: .leading, spacing: 12) {
                        field("Access ID", text: $accessID)
                        SecureField("Access Secret", text: $accessSecret)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .padding(14)
                            .background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .accessibilityLabel("Access Secret")
                        field("Account UID", text: $uid)
                        Picker("Data center", selection: $region) {
                            ForEach(TuyaRegion.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .tint(Theme.accent)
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
                    .disabled(!ready || busy)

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
        TextField(title, text: text)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .padding(14)
            .background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .accessibilityLabel(title)
    }

    private func connect() async {
        busy = true
        defer { busy = false }
        let trim = { (s: String) in s.trimmingCharacters(in: .whitespacesAndNewlines) }
        do {
            try await store.connectTuya(TuyaConfig(accessID: trim(accessID), accessSecret: trim(accessSecret),
                                                   region: region, uid: trim(uid)))
            dismiss()
        } catch {
            message = error.localizedDescription
        }
    }
}
