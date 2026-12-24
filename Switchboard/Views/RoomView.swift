import SwiftUI

struct RoomView: View {
    @Environment(HomeStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let roomID: String

    var body: some View {
        ZStack {
            Backdrop()
            if let room = store.findRoom(roomID) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 10) {
                            GlassCircleButton(systemImage: "arrow.left", label: "Back") { dismiss() }
                            Spacer()
                            MasterToggle(isOn: Binding(get: { room.isOn }, set: { store.setRoom(room.id, on: $0) }),
                                         label: "\(room.name) lights")
                        }
                        Text(room.name)
                            .font(.system(size: 36, weight: .bold))
                            .tracking(-1)
                            .padding(.leading, 6)

                        if room.lights.contains(where: \.dimmable) {
                            BrightnessPanel(value: room.brightness, accessibilityName: "Room brightness",
                                            tint: room.isOn ? room.tint : nil) { store.setRoomBrightness(room.id, $0) }
                        }

                        if !room.scenes.isEmpty {
                            SectionLabel("My scenes")
                            ScrollView(.horizontal) {
                                HStack(spacing: 10) {
                                    ForEach(room.scenes) { scene in
                                        Button { store.recall(scene, in: room.id) } label: { SceneTile(scene: scene) }
                                            .buttonStyle(.plain)
                                    }
                                }
                                .padding(.trailing, 16)
                            }
                            .scrollIndicators(.hidden)
                            .padding(.trailing, -16)
                        }

                        SectionLabel("Lights")
                        LazyVStack(spacing: 10) {
                            ForEach(room.lights) { light in
                                NavigationLink(value: LightRoute(roomID: room.id, lightID: light.id)) {
                                    LightCard(
                                        symbol: "lightbulb.fill",
                                        name: light.name,
                                        isOn: Binding(get: { light.isOn }, set: { store.setLight(light.id, in: room.id, on: $0) }),
                                        brightness: light.isOn ? light.brightness : 0,
                                        tint: light.isOn ? ColorMath.glassTint(for: light.color) : nil,
                                        badge: light.source == .tuya ? "Smart Life" : nil,
                                        isOnline: light.online,
                                        isDimmable: light.dimmable,
                                        onCommit: { store.setLightBrightness(light.id, in: room.id, $0) }
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
                .scrollIndicators(.hidden)
            } else {
                Color.clear.onAppear { dismiss() }  // the room is gone, e.g. after disconnecting
            }
        }
        .foregroundStyle(.white)
        .toolbar(.hidden, for: .navigationBar)
    }
}

struct SceneTile: View {
    let scene: HueScene

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle().fill(LinearGradient(colors: scene.gradient, startPoint: .topLeading, endPoint: .bottomTrailing))
                Circle().strokeBorder(.white.opacity(0.35), lineWidth: 1)
                Image(systemName: scene.symbol).font(.system(size: 22, weight: .semibold)).foregroundStyle(.white)
            }
            .frame(width: 52, height: 52)
            .shadow(color: .black.opacity(0.35), radius: 6, y: 4)
            Text(scene.name).font(.system(size: 14, weight: .semibold))
        }
        .frame(width: 104, height: 116)
        .glass()
    }
}
