import SwiftUI

/// Non-light devices: Tuya air conditioners and SwitchBot thermometers.
struct DevicesView: View {
    @Environment(HomeStore.self) private var store
    @Environment(SensorStore.self) private var sensors

    var body: some View {
        ZStack {
            Backdrop()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Devices")
                        .font(.system(size: 42, weight: .bold)).tracking(-1.2).padding(.leading, 6)
                    ErrorBanner(message: store.lastError)
                    SectionLabel("Climate")
                    if store.climate.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("No air conditioners yet").font(.system(size: 19, weight: .semibold))
                            Text("Connect your Smart Life account in Settings and your portable AC will show up here.")
                                .font(.system(size: 14)).foregroundStyle(Theme.secondaryText)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(18)
                        .glass()
                    }
                    ForEach(store.climate) { ClimateCard(device: $0) }
                    ThermometerSection()
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
            .refreshable { await store.refreshAll(); await sensors.refresh() }
        }
        .foregroundStyle(.white)
    }
}

struct ClimateCard: View {
    @Environment(HomeStore.self) private var store
    let device: ClimateDevice

    private var tint: Color? {
        guard device.isOn else { return nil }
        switch device.mode?.lowercased() {
        case "hot", "heat": return Color(hue: 0.06, saturation: 0.8, brightness: 0.78)
        case "wet", "dehumidify", "dry": return Color(hue: 0.48, saturation: 0.65, brightness: 0.62)
        default: return Color(hue: 0.58, saturation: 0.75, brightness: 0.72)
        }
    }

    private func temp(_ v: Double) -> String {
        v == v.rounded() ? "\(Int(v))°" : String(format: "%.1f°", v)
    }

    var body: some View {
        VStack(spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: "snowflake").font(.system(size: 22, weight: .medium)).frame(width: 32)
                Text(device.name).font(.system(size: 19, weight: .semibold))
                Text("Smart Life").font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.white.opacity(0.2), in: Capsule())
                Spacer()
                Toggle(device.name, isOn: Binding(get: { device.isOn }, set: { store.setClimatePower(device.id, on: $0) }))
                    .labelsHidden().tint(.white.opacity(0.38))
                    .disabled(!device.online)
            }
            .frame(height: 36)

            HStack {
                stepper("minus", "Lower temperature", -device.step)
                Spacer()
                VStack(spacing: 2) {
                    Text(temp(device.target)).font(.system(size: 56, weight: .bold)).tracking(-1.5)
                        .accessibilityIdentifier("target-temp")
                    Text(device.online ? (device.current.map { "Now \(temp($0))" } ?? "Target") : "Offline")
                        .font(.system(size: 14)).foregroundStyle(.white.opacity(0.85))
                }
                Spacer()
                stepper("plus", "Raise temperature", device.step)
            }
            .opacity(device.isOn ? 1 : 0.5)

            if device.codes.mode != nil { chips(device.modes, selected: device.mode, label: ClimateLabels.mode) { store.setClimateMode(device.id, $0) } }
            if device.codes.fan != nil { chips(device.fans, selected: device.fan, label: ClimateLabels.fan) { store.setClimateFan(device.id, $0) } }
        }
        .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 18)
        .glass(tint: tint)
    }

    private func stepper(_ symbol: String, _ label: String, _ delta: Double) -> some View {
        Button { store.setClimateTarget(device.id, device.target + delta) } label: {
            Image(systemName: symbol).font(.system(size: 20, weight: .semibold))
                .frame(width: 56, height: 56)
                .background(.white.opacity(0.2), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!device.online)
        .accessibilityLabel(label)
    }

    private func chips(_ options: [String], selected: String?, label: @escaping (String) -> String,
                       pick: @escaping (String) -> Void) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(options, id: \.self) { option in
                    Button { pick(option) } label: {
                        Text(label(option)).font(.system(size: 14, weight: .semibold))
                            .padding(.horizontal, 14).frame(height: 40)
                            .foregroundStyle(option == selected ? Color.black.opacity(0.85) : .white)
                            .background(option == selected ? Color.white.opacity(0.92) : Color.white.opacity(0.18), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(!device.online)
                    .accessibilityAddTraits(option == selected ? .isSelected : [])
                }
            }
        }
        .scrollIndicators(.hidden)
    }
}
