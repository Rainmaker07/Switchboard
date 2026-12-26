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
        Screen {
            ScreenTitle("Smart Life").padding(.top, 14)
            Text("Smart Life runs on the Tuya cloud. A free developer account there lets this app see your devices.")
                .scaledFont(15).foregroundStyle(Theme.secondaryText).padding(.horizontal, 6)
            Steps(steps: [
                .init(text: "Create a free account and sign in. A computer or tablet is easier for this part.",
                      link: ("Open platform.tuya.com", "https://platform.tuya.com")),
                .init(text: "Open Cloud > Project Management and tap Create Cloud Project. Choose \"Smart Home\" twice, and the data center your Smart Life account uses (Central Europe for most of Europe). Accept the suggested API services."),
                .init(text: "In the project, open Devices > Link App Account > Add App Account. A QR code appears."),
                .init(text: "In the Smart Life app, tap Me, then the scan icon at the top right, and scan that code."),
                .init(text: "Copy the Access ID and Access Secret from the project's Overview, and the UID from the Link App Account list, into the fields below."),
            ])
            VStack(alignment: .leading, spacing: 12) {
                FormField("Access ID", text: $accessID)
                FormField("Access Secret", text: $accessSecret, isSecret: true)
                FormField("Account UID", text: $uid)
                Picker("Data center", selection: $region) {
                    ForEach(TuyaRegion.allCases) { Text($0.rawValue).tag($0) }
                }
                .tint(Theme.accent)
            }
            .textInputAutocapitalization(.never)
            .card()
            if let message { Text(message).scaledFont(14).foregroundStyle(Theme.accent).padding(.horizontal, 6) }
            Button(busy ? "Connecting…" : "Connect") { Task { await connect() } }
                .buttonStyle(.primary)
                .disabled(!ready || busy)
            Button("Cancel") { dismiss() }.scaledFont(16, .semibold).frame(maxWidth: .infinity, minHeight: 44)
        }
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
