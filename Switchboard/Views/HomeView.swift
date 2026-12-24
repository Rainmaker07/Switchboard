import SwiftUI

struct LightRoute: Hashable {
    let roomID: String
    let lightID: String
}

struct HomeView: View {
    @Environment(HomeStore.self) private var store

    var body: some View {
        NavigationStack {
            ZStack {
                Backdrop()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 10) {
                            Spacer()
                            Menu {
                                Button("Refresh") { Task { await store.refreshAll() } }
                                if store.isDemo { Button("Leave demo", role: .destructive) { store.leaveDemo() } }
                            } label: {
                                Image(systemName: "ellipsis")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 48, height: 48)
                                    .glass(radius: 24)
                            }
                            .accessibilityLabel("More")
                            MasterToggle(isOn: Binding(get: { store.anyOn }, set: { store.setAll(on: $0) }),
                                         label: "All lights")
                        }
                        Text("Home")
                            .font(.system(size: 42, weight: .bold))
                            .tracking(-1.2)
                            .padding(.leading, 6)
                        ErrorBanner(message: store.lastError)
                        SectionLabel("Rooms")
                        if store.rooms.isEmpty {
                            if store.hueConnected || store.tuyaConnected {
                                EmptyCard(title: "Looking for your lights…", text: "They show up here as soon as they answer.")
                            } else {
                                EmptyCard(title: "No lights yet", text: "Connect Philips Hue or Smart Life in Settings.")
                            }
                        }
                        LazyVStack(spacing: 10) {
                            ForEach(store.rooms) { room in
                                NavigationLink(value: room.id) { RoomRow(room: room) }
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
                .scrollIndicators(.hidden)
                .refreshable { await store.refreshAll() }
            }
            .foregroundStyle(.white)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: String.self) { RoomView(roomID: $0) }
            .navigationDestination(for: LightRoute.self) { LightView(roomID: $0.roomID, lightID: $0.lightID) }
        }
    }
}

/// One room: icon, name, on/off switch and a brightness slider, tinted by its light color when on.
struct RoomRow: View {
    @Environment(HomeStore.self) private var store
    let room: HueRoom

    var body: some View {
        LightCard(
            symbol: room.symbol,
            name: room.name,
            isOn: Binding(get: { room.isOn }, set: { store.setRoom(room.id, on: $0) }),
            brightness: room.brightness,
            tint: room.isOn ? room.tint : nil,
            isOnline: room.lights.isEmpty || room.lights.contains(where: \.online),
            isDimmable: room.lights.contains(where: \.dimmable),
            onCommit: { store.setRoomBrightness(room.id, $0) }
        )
    }
}

/// Shared row layout for rooms and individual lights.
struct LightCard: View {
    let symbol: String
    let name: String
    @Binding var isOn: Bool
    let brightness: Double
    var tint: Color?
    var badge: String? = nil
    var isOnline = true
    var isDimmable = true
    var onCommit: (Double) -> Void

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 22, weight: .medium))
                    .frame(width: 32)
                Text(name)
                    .font(.system(size: 19, weight: .semibold))
                if let badge {
                    Text(badge).font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.white.opacity(0.2), in: Capsule())
                }
                Spacer()
                if !isOnline {
                    Text("Offline").font(.system(size: 13)).foregroundStyle(Theme.secondaryText)
                }
                Toggle(name, isOn: $isOn)
                    .labelsHidden()
                    .tint(.white.opacity(0.38))
                    .disabled(!isOnline)
            }
            .frame(height: 36)
            if isDimmable {
                GlassSlider(value: brightness, onCommit: onCommit)
                    .disabled(!isOnline)
                    .opacity(isOn && isOnline ? 1 : 0.45)
                    .accessibilityLabel("\(name) brightness")
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .padding(.bottom, 18)
        .glass(radius: 28, tint: tint)
        .contentShape(Rectangle())
    }
}
