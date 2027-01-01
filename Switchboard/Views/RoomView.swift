import SwiftUI

struct RoomView: View {
    @Environment(HomeStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let roomID: String
    @State private var isAdding = false

    var body: some View {
        if let room = store.findRoom(roomID) {
            Screen {
                HStack(spacing: 10) {
                    GlassCircleButton(systemImage: "arrow.left", label: "Back") { dismiss() }
                    Spacer()
                    if room.kind == .hue || room.kind == .custom {
                        GlassCircleButton(systemImage: "plus", label: "Add devices") { isAdding = true }
                    }
                    ItemMenuButton(id: room.id, name: room.name)
                    if !room.lamps.isEmpty {
                        MasterToggle(isOn: Binding(get: { room.isOn }, set: { store.setRoom(room.id, on: $0) }), label: "\(room.name) lights")
                            .disabled(!room.lamps.contains(where: \.online))
                    }
                }
                Text(room.name).scaledFont(36, .bold).tracking(-1).padding(.leading, 6)

                if room.lamps.contains(where: \.dimmable) {
                    ValuePanel(title: "Room brightness", value: room.brightness, tint: room.isOn ? room.tint : nil,
                               isEnabled: room.lamps.contains(where: \.online)) { store.setRoomBrightness(room.id, $0) }
                }
                if !room.scenes.isEmpty { scenes(room) }
                if !room.lights.isEmpty {
                    SectionLabel("Lights")
                    LazyVStack(spacing: 10) {
                        ForEach(room.lights) { LightRow(light: $0, roomID: room.id) }
                    }
                }
                RoomDevices(roomID: room.id)
                if room.kind == .custom && !store.layout.placement.values.contains(room.id) {
                    EmptyCard(title: "Fill this room", text: "Tap + to add lights and devices of any brand.")
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $isAdding) { RoomContentsView(roomID: room.id, roomName: room.name) }
        } else {
            Color.clear.onAppear { dismiss() }  // the room is gone, e.g. after disconnecting
        }
    }

    @ViewBuilder private func scenes(_ room: Room) -> some View {
        SectionLabel("Hue scenes")
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(room.scenes) { scene in
                    Button { Haptics.tap(); store.recall(scene, in: room.id) } label: {
                        SceneTile(name: scene.name, symbol: scene.symbol, gradient: scene.gradient, isActive: scene.isActive)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(scene.isActive ? .isSelected : [])
                }
            }
            .padding(.trailing, 16)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .padding(.trailing, -16)
    }
}

/// A light or plug that opens its own page when tapped.
struct LightRow: View {
    @Environment(HomeStore.self) private var store
    let light: Light
    let roomID: String

    var body: some View {
        NavigationLink(value: LightRoute(roomID: roomID, lightID: light.id)) {
            LightCard(
                id: light.id,
                symbol: light.symbol,
                name: light.name,
                isOn: Binding(get: { light.isOn }, set: { store.setLight(light.id, on: $0) }),
                brightness: light.isOn ? light.brightness : 0,
                tint: light.isOn ? ColorMath.glassTint(for: light.color) : nil,
                badge: light.source.badge,
                isOnline: light.online,
                isDimmable: light.dimmable,
                onCommit: { store.setLightBrightness(light.id, $0) }
            )
        }
        .buttonStyle(.plain)
    }
}

/// Everything in a room that isn't a light.
private struct RoomDevices: View {
    @Environment(HomeStore.self) private var store
    @Environment(SensorStore.self) private var sensors
    let roomID: String

    var body: some View {
        let climate = store.climate.filter { store.isPlaced($0.id, in: roomID) }
        let fans = store.fans.filter { store.isPlaced($0.id, in: roomID) }
        let accessories = store.accessories.filter { store.isPlaced($0.id, in: roomID) }
        let meters = sensors.thermometers.filter { store.isPlaced($0.id, in: roomID) }
        if !(climate.isEmpty && fans.isEmpty && accessories.isEmpty && meters.isEmpty) {
            SectionLabel("Devices")
            ForEach(climate) { ClimateCard(device: $0) }
            ForEach(fans) { FanCard(fan: $0) }
            ForEach(accessories) { AccessoryCard(accessory: $0) }
            ForEach(meters) { ThermometerRow(meter: $0) }
        }
    }
}

struct SceneTile: View {
    let name: String
    let symbol: String
    let gradient: [Color]
    var isActive = false
    /// Grows with the text, so that names still fit.
    @ScaledMetric private var width: CGFloat = 104

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).scaledFont(22, .semibold)
                .frame(width: 52, height: 52)
                .background(LinearGradient(colors: gradient, startPoint: .topLeading, endPoint: .bottomTrailing), in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 1))
            Text(name).scaledFont(14, .semibold).lineLimit(2).multilineTextAlignment(.center)
        }
        .padding(10)
        .frame(width: width)
        .frame(minHeight: 116, maxHeight: .infinity)
        .glass(tint: isActive ? gradient.first : nil)
        .overlay(alignment: .topTrailing) {
            if isActive { Image(systemName: "checkmark.circle.fill").scaledFont(16, .semibold).padding(10) }
        }
    }
}

/// Chooses which lights and devices belong to a room.
struct RoomContentsView: View {
    @Environment(HomeStore.self) private var store
    @Environment(SensorStore.self) private var sensors
    @Environment(\.dismiss) private var dismiss
    let roomID: String
    let roomName: String

    private var choices: [(id: String, name: String, symbol: String)] {
        store.allLights.filter(store.canMove).map { ($0.id, $0.name, $0.symbol) }
            + store.climate.map { ($0.id, $0.name, "snowflake") }
            + store.fans.map { ($0.id, $0.name, "fan.fill") }
            + store.accessories.map { ($0.id, $0.name, $0.symbol) }
            + sensors.thermometers.map { ($0.id, store.layout.names[$0.id] ?? $0.name, "thermometer.medium") }
    }

    var body: some View {
        Screen {
            SheetHeader(title: roomName) { dismiss() }
            Text("Choose what belongs in this room. Hue lights that already have a room are arranged in the Hue app.")
                .scaledFont(15).foregroundStyle(Theme.secondaryText).padding(.horizontal, 6)
            if choices.isEmpty { EmptyCard(title: "Nothing to add yet", text: "Connect Smart Life or SwitchBot in Settings first.") }
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(choices, id: \.id) { choice in
                    let isHere = store.isPlaced(choice.id, in: roomID)
                    CheckRow(title: choice.name, detail: isHere ? nil : store.layout.placement[choice.id].flatMap(store.findRoom)?.name,
                             symbol: choice.symbol, isOn: isHere) { store.place(choice.id, in: isHere ? nil : roomID) }
                }
            }
        }
    }
}

struct SheetHeader: View {
    let title: String
    let close: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).scaledFont(32, .bold)
            Spacer()
            Button("Done", action: close).scaledFont(17, .semibold)
        }
        .padding(.horizontal, 6).padding(.top, 14)
    }
}

struct CheckRow: View {
    let title: String
    var detail: String?
    let symbol: String
    let isOn: Bool
    let toggle: () -> Void

    var body: some View {
        Button { Haptics.tick(); toggle() } label: {
            HStack(spacing: 14) {
                Image(systemName: symbol).scaledFont(20, .medium).frame(width: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).scaledFont(17, .semibold)
                    if let detail { Text(detail).scaledFont(13).foregroundStyle(Theme.secondaryText) }
                }
                Spacer()
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle").scaledFont(22, .medium)
                    .foregroundStyle(isOn ? Theme.accent : Theme.secondaryText)
            }
            .card()
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
