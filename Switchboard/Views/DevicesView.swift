import SwiftUI

/// Everything that isn't a light: air conditioners, fans, plugs, SwitchBot devices and thermometers.
struct DevicesView: View {
    @Environment(HomeStore.self) private var store
    @Environment(SensorStore.self) private var sensors

    var body: some View {
        let plugs = store.allLights.filter { $0.kind == .plug }
        NavigationStack {
            Screen {
                ScreenTitle("Devices")
                ErrorBanner(message: store.lastError)
                if store.climate.isEmpty && store.fans.isEmpty && plugs.isEmpty && store.accessories.isEmpty && sensors.thermometers.isEmpty {
                    EmptyCard(title: "No devices yet",
                              text: "Connect Smart Life or SwitchBot in Settings, and your air conditioners, fans, plugs and thermometers show up here.")
                }
                if !store.climate.isEmpty {
                    SectionLabel("Climate")
                    ForEach(store.climate) { ClimateCard(device: $0) }
                }
                if !store.fans.isEmpty {
                    SectionLabel("Fans")
                    ForEach(store.fans) { FanCard(fan: $0) }
                }
                ThermometerSection()
                if !plugs.isEmpty {
                    SectionLabel("Plugs")
                    ForEach(plugs) { plug in
                        LightCard(id: plug.id, symbol: plug.symbol, name: plug.name,
                                  isOn: Binding(get: { plug.isOn }, set: { store.setLight(plug.id, on: $0) }), brightness: 0,
                                  tint: plug.isOn ? .teal : nil, badge: plug.source.badge, isOnline: plug.online, isDimmable: false,
                                  onCommit: { _ in })
                    }
                }
                if !store.accessories.isEmpty {
                    SectionLabel("SwitchBot")
                    ForEach(store.accessories) { AccessoryCard(accessory: $0) }
                }
            }
            .refreshable { await store.refreshAll(); await sensors.refresh() }
            .toolbar(.hidden, for: .navigationBar)
        }
    }
}

/// Symbol, name, tag and on/off switch at the top of a device card. A long press opens the menu.
struct DeviceHeader: View {
    let id: String
    let symbol: String
    let name: String
    var badge: String?
    var isOnline = true
    /// Nil hides the switch.
    var isOn: Binding<Bool>?

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).scaledFont(22, .medium).frame(width: 32)
            // The tag moves under a name that leaves it too little room.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    Text(name).scaledFont(19, .semibold).lineLimit(1)
                    if let badge { Badge(text: badge) }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(name).scaledFont(19, .semibold)
                    if let badge { Badge(text: badge) }
                }
            }
            .layoutPriority(1)
            Spacer()
            if !isOnline { Text("Offline").scaledFont(13).foregroundStyle(Theme.secondaryText) }
            if let isOn {
                Toggle(name, isOn: Binding(get: { isOn.wrappedValue }, set: { Haptics.tap(); isOn.wrappedValue = $0 }))
                    .labelsHidden().tint(.white.opacity(0.38))
                    .disabled(!isOnline)
            }
        }
        .frame(minHeight: 36)
        .contentShape(Rectangle())
        .itemMenu(id, name: name, symbol: symbol)
    }
}

struct ClimateCard: View {
    @Environment(HomeStore.self) private var store
    let device: ClimateDevice

    var body: some View {
        VStack(spacing: 18) {
            DeviceHeader(id: device.id, symbol: "snowflake", name: device.name, badge: "Smart Life", isOnline: device.online,
                         isOn: Binding(get: { device.isOn }, set: { store.setClimatePower(device.id, on: $0) }))
            HStack {
                stepper("minus", "Lower temperature", -device.step)
                Spacer()
                VStack(spacing: 2) {
                    Text(ClimateDevice.degrees(device.target)).scaledFont(56, .bold).tracking(-1.5)
                        .contentTransition(.numericText(value: device.target))
                        .accessibilityIdentifier("target-temp")
                    Text(device.online ? (device.current.map { "Now \(ClimateDevice.degrees($0))" } ?? "Target") : "Offline")
                        .scaledFont(14).foregroundStyle(.white.opacity(0.85))
                }
                Spacer()
                stepper("plus", "Raise temperature", device.step)
            }
            .opacity(device.isOn ? 1 : 0.5)
            Group {
                if device.codes.mode != nil {
                    ChipRow(options: device.modes, selected: device.mode, label: ClimateLabels.mode) { store.setClimateMode(device.id, $0) }
                }
                if device.codes.fan != nil {
                    ChipRow(options: device.fans, selected: device.fan, label: ClimateLabels.fan) { store.setClimateFan(device.id, $0) }
                }
            }
            .disabled(!device.online)
        }
        .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 18)
        .glass(tint: device.tint)
    }

    private func stepper(_ symbol: String, _ label: String, _ delta: Double) -> some View {
        Button { Haptics.tick(); store.setClimateTarget(device.id, device.target + delta) } label: {
            Image(systemName: symbol).scaledFont(20, .semibold)
                .frame(width: 56, height: 56)
                .background(.white.opacity(0.2), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!device.online)
        .accessibilityLabel(label)
    }
}

struct FanCard: View {
    @Environment(HomeStore.self) private var store
    let fan: Fan

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            DeviceHeader(id: fan.id, symbol: "fan.fill", name: fan.name, badge: "Smart Life", isOnline: fan.online,
                         isOn: Binding(get: { fan.isOn }, set: { store.setFan(fan.id, on: $0) }))
            Group {
                if !fan.speeds.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Speed").scaledFont(13, .semibold)
                        ChipRow(options: fan.speeds, selected: fan.isOn ? nearestSpeed : nil, label: Fan.title) { store.setFanSpeed(fan.id, $0) }
                    }
                }
                if fan.direction != nil {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Direction").scaledFont(13, .semibold)
                        ChipRow(options: ["forward", "reverse"], selected: fan.direction, label: { $0 == "forward" ? "Summer" : "Winter" }) {
                            store.setFanDirection(fan.id, $0)
                        }
                    }
                }
            }
            .disabled(!fan.online)
        }
        .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 18)
        .glass(tint: fan.isOn && fan.online ? .teal : nil)
    }

    /// A fan with 100 speeds is offered in steps, so its real speed may lie between two of them.
    private var nearestSpeed: String? {
        guard let speed = fan.speed, !fan.speeds.contains(speed), let value = Int(speed) else { return fan.speed }
        return fan.speeds.min { abs((Int($0) ?? 0) - value) < abs((Int($1) ?? 0) - value) }
    }
}

struct AccessoryCard: View {
    @Environment(HomeStore.self) private var store
    let accessory: Accessory
    @State private var asking: Accessory.Action?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DeviceHeader(id: accessory.id, symbol: accessory.symbol, name: accessory.name, isOnline: accessory.online,
                         isOn: accessory.hasPower ? Binding(get: { accessory.isOn ?? false }, set: { store.setAccessory(accessory.id, on: $0) }) : nil)
            if !accessory.details.isEmpty {
                Text(accessory.details.joined(separator: " · ")).scaledFont(14).foregroundStyle(Theme.secondaryText)
            }
            Group {
                if let title = accessory.levelTitle, let level = accessory.level { LevelRow(title: title, level: level) { store.setAccessoryLevel(accessory.id, $0) } }
                if !accessory.actions.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(accessory.actions) { action in
                            Button {
                                Haptics.tap()
                                if action.confirm { asking = action } else { store.run(action, on: accessory.id) }
                            } label: { Label(action.title, systemImage: action.symbol).lineLimit(1).minimumScaleFactor(0.7) }
                                .buttonStyle(.soft)
                        }
                    }
                }
            }
            .disabled(!accessory.online)
        }
        .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 18)
        .glass(tint: accessory.hasPower && accessory.isOn == true ? .teal : nil)
        .confirmationDialog("\(asking?.title ?? "") \(accessory.name)?", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }),
                            titleVisibility: .visible, presenting: asking) { action in
            Button(action.title, role: .destructive) { store.run(action, on: accessory.id) }
        }
    }
}

private struct LevelRow: View {
    let title: String
    let level: Int
    let onCommit: (Int) -> Void
    @State private var drag = DragValue()

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text(title)
                Spacer()
                DragLabel(drag: drag, value: Double(level))
            }
            .scaledFont(13, .semibold)
            GlassSlider(value: Double(level), onDrag: { drag.value = $0 }, onCommit: { onCommit(Int($0.rounded())) })
                .accessibilityLabel(title)
        }
    }
}
