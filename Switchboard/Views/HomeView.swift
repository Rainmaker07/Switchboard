import SwiftUI

struct LightRoute: Hashable {
    let roomID: String
    let lightID: String
}

struct HomeView: View {
    @Environment(HomeStore.self) private var store
    @Environment(SensorStore.self) private var sensors
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var isAddingRoom = false
    @State private var isAddingScene = false
    @State private var isReordering = false

    var body: some View {
        NavigationStack {
            Screen {
                HStack(spacing: 10) {
                    Spacer()
                    Menu {
                        Button { isAddingScene = true } label: { Label("New scene", systemImage: "sparkles") }
                        Button { isAddingRoom = true } label: { Label("New room", systemImage: "plus.square") }
                        Button { isReordering = true } label: { Label("Reorder", systemImage: "arrow.up.arrow.down") }
                        Button { Task { await store.refreshAll() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                        if store.isDemo { Button("Leave demo", role: .destructive) { store.leaveDemo() } }
                    } label: { CircleIcon(systemImage: "ellipsis") }
                        .accessibilityLabel("More")
                    MasterToggle(isOn: Binding(get: { store.anyOn }, set: { store.setAll(on: $0) }), label: "All lights")
                }
                VStack(alignment: .leading, spacing: 4) {
                    ScreenTitle("Home")
                    if !summary.isEmpty {
                        Text(summary).scaledFont(15).foregroundStyle(Theme.secondaryText).padding(.leading, 6)
                            .accessibilityIdentifier("summary")
                    }
                }
                ErrorBanner(message: store.lastError)
                ForEach(store.timers) { TimerRow(timer: $0) }
                favorites
                scenes
                SectionLabel("Rooms")
                if store.realRooms.isEmpty {
                    if store.hueConnected || store.tuyaConnected {
                        EmptyCard(title: "Looking for your lights…", text: "They show up here as soon as they answer.")
                    } else {
                        EmptyCard(title: "No lights yet", text: "Connect Philips Hue or Smart Life in Settings.")
                    }
                }
                rows(store.realRooms)
                if !store.zones.isEmpty {
                    SectionLabel("Zones")
                    rows(store.zones)
                }
            }
            .refreshable { await store.refreshAll() }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: String.self) { RoomView(roomID: $0) }
            .navigationDestination(for: LightRoute.self) { LightView(roomID: $0.roomID, lightID: $0.lightID) }
            .sheet(isPresented: $isAddingRoom) { RoomEditor() }
            .sheet(isPresented: $isAddingScene) { SceneEditor() }
            .sheet(isPresented: $isReordering) { ReorderView() }
            .sheet(item: Binding(get: { store.editingScene }, set: { store.editingScene = $0 })) { SceneEditor(editing: $0) }
        }
    }

    /// "5 lights on · 21.4° · Cool · 22°"
    private var summary: String {
        let lit = store.allLights.filter { $0.isOn && $0.kind == .lamp }.count
        var parts: [String] = []
        if !store.realRooms.isEmpty { parts.append(lit == 0 ? "All lights off" : "\(lit) light\(lit == 1 ? "" : "s") on") }
        let temperatures = sensors.thermometers.compactMap { sensors.statuses[$0.id]?.temperature }
        if let low = temperatures.min(), let high = temperatures.max() {
            let unit = store.layout.temperatureUnit
            parts.append(low == high ? unit.text(low) : "\(unit.text(low).dropLast())–\(unit.text(high))")
        }
        for d in store.climate where d.isOn { parts.append("\(d.name): \(d.modeTitle.lowercased())") }
        return parts.joined(separator: " · ")
    }

    private func rows(_ rooms: [Room]) -> some View {
        LazyVStack(spacing: 10) {
            ForEach(rooms) { room in
                NavigationLink(value: room.id) { RoomRow(room: room) }
                    .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder private var favorites: some View {
        let items = store.layout.favorites.compactMap { id in store.item(id).map { ($0, nil) } ?? meterItem(id) }
        if !items.isEmpty {
            SectionLabel("Favorites")
            // One wide column when the text is very large, so that names aren't cut off.
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: textSize.isAccessibilitySize ? 1 : 2), spacing: 10) {
                ForEach(items, id: \.0.id) { item, meter in ItemTile(item: item, meter: meter) }
            }
        }
    }

    private func meterItem(_ id: String) -> (HomeItem, Thermometer?)? {
        guard let meter = sensors.thermometers.first(where: { $0.id == id }) else { return nil }
        let status = sensors.statuses[id]
        let detail = status?.temperature.map { store.layout.temperatureUnit.text($0) } ?? "–"
        return (HomeItem(id: id, name: store.layout.names[id] ?? meter.name, detail: detail, symbol: "thermometer.medium", kind: .accessory), meter)
    }

    @ViewBuilder private var scenes: some View {
        if !store.layout.scenes.isEmpty {
            SectionLabel("My scenes")
            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(store.layout.scenes) { scene in
                        let isActive = store.isActive(scene)
                        Button { Haptics.success(); store.run(scene) } label: {
                            SceneTile(name: scene.name, symbol: scene.symbol, gradient: [.indigo, .purple], isActive: isActive)
                        }
                        .buttonStyle(.plain)
                        .itemMenu(scene.id, name: scene.name, symbol: scene.symbol)
                        .accessibilityAddTraits(isActive ? .isSelected : [])
                    }
                    Button { isAddingScene = true } label: {
                        SceneTile(name: "New", symbol: "plus", gradient: [.white.opacity(0.25), .white.opacity(0.1)])
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("New scene")
                }
                .padding(.trailing, 16)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .padding(.trailing, -16)
        }
    }
}

/// A favorite: tap to switch it, or to open it if it can't be switched.
struct ItemTile: View {
    @Environment(HomeStore.self) private var store
    let item: HomeItem
    var meter: Thermometer?
    @State private var isOpen = false

    var body: some View {
        Button {
            Haptics.tap()
            if let isOn = item.isOn { store.setPower(item.id, on: !isOn) }
            else if let scene = store.layout.scenes.first(where: { $0.id == item.id }) { store.run(scene) }
            else { isOpen = true }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: item.symbol).scaledFont(20, .medium).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).scaledFont(15, .semibold).lineLimit(1).minimumScaleFactor(0.8)
                    Text(item.online ? item.detail : "Offline").scaledFont(13).lineLimit(1)
                        .foregroundStyle(item.tint == nil ? Theme.secondaryText : .white)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(minHeight: 64)
            .glass(radius: 22, tint: item.tint)
            .opacity(item.online ? 1 : 0.6)
        }
        .buttonStyle(.plain)
        .disabled(!item.online && item.isOn != nil)
        .itemMenu(item.id, name: item.name, symbol: item.symbol)
        .accessibilityIdentifier("favorite-\(item.name)")
        .accessibilityLabel(item.name)
        .accessibilityValue(item.detail)
        .sheet(isPresented: $isOpen) {
            if let meter { ThermometerDetail(meter: meter) } else if let accessory = store.findAccessory(item.id) {
                Screen {
                    SheetHeader(title: item.name) { isOpen = false }
                    AccessoryCard(accessory: accessory)
                }
                .presentationDetents([.medium, .large])
            }
        }
    }
}

struct TimerRow: View {
    @Environment(HomeStore.self) private var store
    let timer: OffTimer

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "timer").scaledFont(20, .medium).frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(timer.name) off in \(Text(timer.date, style: .timer))").scaledFont(15, .semibold).monospacedDigit()
                if !timer.needsPhone.isEmpty {
                    Text(timer.silent == true ? "Works only while the app is open. Allow notifications to get a reminder."
                                              : "Works while the app is open. Otherwise you get a reminder.")
                        .scaledFont(13).foregroundStyle(timer.silent == true ? Theme.accent : Theme.secondaryText)
                }
            }
            Spacer()
            Button { Task { await store.cancelTimer(timer.id) } } label: {
                Image(systemName: "xmark").scaledFont(14, .bold).frame(width: 36, height: 36).background(.white.opacity(0.18), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel timer for \(timer.name)")
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .glass()
    }
}

/// One room: icon, name, on/off switch and a brightness slider, tinted by its light color when on.
struct RoomRow: View {
    @Environment(HomeStore.self) private var store
    let room: Room

    var body: some View {
        LightCard(
            id: room.id,
            symbol: room.symbol,
            name: room.name,
            isOn: Binding(get: { room.isOn }, set: { store.setRoom(room.id, on: $0) }),
            brightness: room.brightness,
            tint: room.isOn ? room.tint : nil,
            isOnline: room.lamps.isEmpty || room.lamps.contains(where: \.online),
            hasSwitch: !room.lamps.isEmpty,
            isDimmable: room.lamps.contains(where: \.dimmable),
            onCommit: { store.setRoomBrightness(room.id, $0) }
        )
    }
}

/// Shared row layout for rooms and individual lights.
struct LightCard: View {
    let id: String
    let symbol: String
    let name: String
    @Binding var isOn: Bool
    let brightness: Double
    var tint: Color?
    var badge: String? = nil
    var isOnline = true
    var hasSwitch = true
    var isDimmable = true
    var onCommit: (Double) -> Void

    @State private var drag = DragValue()

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                Image(systemName: symbol).scaledFont(22, .medium).frame(width: 32)
                NameWithBadge(name: name, badge: badge).layoutPriority(1)
                Spacer()
                DragLabel(drag: drag).scaledFont(15, .semibold)
                if !isOnline { Text("Offline").scaledFont(13).foregroundStyle(Theme.secondaryText) }
                if hasSwitch {
                    Toggle(name, isOn: Binding(get: { isOn }, set: { Haptics.tap(); isOn = $0 }))
                        .labelsHidden()
                        .tint(.white.opacity(0.38))
                        .disabled(!isOnline)
                }
            }
            .frame(minHeight: 36)
            .contentShape(Rectangle())
            // Only here, so that holding the slider doesn't open the menu.
            .itemMenu(id, name: name, symbol: symbol)
            if isDimmable {
                GlassSlider(value: brightness, onDrag: { drag.value = $0 }, onCommit: onCommit)
                    .disabled(!isOnline)
                    .opacity(isOnline ? 1 : 0.45)
                    .accessibilityLabel("\(name) brightness")
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .padding(.bottom, isDimmable ? 18 : 14)
        .glass(radius: 28, tint: tint)
    }
}

/// Makes a room that exists only in this app.
struct RoomEditor: View {
    @Environment(HomeStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var archetype = "living_room"

    var body: some View {
        Screen {
            Text("New room").scaledFont(32, .bold).padding(.leading, 6).padding(.top, 14)
            Text("A room can hold Smart Life and SwitchBot lights, air conditioners, thermometers and other devices together. Your Hue rooms can hold them too: open one and tap +.")
                .scaledFont(15).foregroundStyle(Theme.secondaryText).padding(.horizontal, 6)
            FormField("Name", text: $name).card()
            VStack(alignment: .leading, spacing: 12) {
                ChipRow(options: Room.archetypes.map(\.id), selected: archetype,
                        label: { id in Room.archetypes.first { $0.id == id }?.title ?? id }) { archetype = $0 }
            }
            .card()
            Button("Create room") {
                store.addRoom(name: name.trimmingCharacters(in: .whitespaces), archetype: archetype)
                dismiss()
            }
            .buttonStyle(.primary)
            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Cancel") { dismiss() }.scaledFont(16, .semibold).frame(maxWidth: .infinity, minHeight: 44)
        }
    }
}

/// Saves how lights and air conditioners are set right now as a scene, or changes a saved one.
struct SceneEditor: View {
    @Environment(HomeStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// Nil for a new scene.
    var editing: CustomScene?
    @State private var name = ""
    @State private var symbol = CustomScene.symbols[0]
    @State private var lights: Set<String> = []
    @State private var climate: Set<String> = []
    @State private var takesCurrent = false

    var body: some View {
        Screen {
            Text(editing == nil ? "New scene" : "Edit scene").scaledFont(32, .bold).padding(.leading, 6).padding(.top, 14)
            Text(editing == nil ? "Set your lights the way you like them first. The scene remembers how everything you pick here is set right now, whatever its brand."
                                : "Change the name, symbol or what belongs to the scene. Devices you add are remembered as they are set now.")
                .scaledFont(15).foregroundStyle(Theme.secondaryText).padding(.horizontal, 6)
            VStack(alignment: .leading, spacing: 14) {
                FormField("Name", text: $name)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), spacing: 10) {
                    ForEach(CustomScene.symbols, id: \.self) { option in
                        Button { Haptics.tick(); symbol = option } label: {
                            Image(systemName: option).scaledFont(18, .semibold).frame(width: 44, height: 44)
                                .foregroundStyle(symbol == option ? Color.black.opacity(0.85) : .white)
                                .background(symbol == option ? Color.white.opacity(0.92) : .white.opacity(0.18), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Symbol \(option.replacingOccurrences(of: ".fill", with: "").replacingOccurrences(of: ".", with: " "))")
                        .accessibilityAddTraits(symbol == option ? .isSelected : [])
                    }
                }
            }
            .card()
            if editing != nil {
                Toggle("Update every setting to how things are now", isOn: $takesCurrent)
                    .scaledFont(15, .semibold).tint(Theme.accent)
                    .card()
            }
            // Lazy, so that rows off screen cost nothing: each one is its own sheet of glass.
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(store.realRooms.filter { !$0.lights.isEmpty }) { room in
                    SectionLabel(room.name)
                    ForEach(room.lights) { light in
                        CheckRow(title: light.name, detail: light.stateText, symbol: light.symbol, isOn: lights.contains(light.id)) {
                            lights.formSymmetricDifference([light.id])
                        }
                    }
                }
                if !store.climate.isEmpty {
                    SectionLabel("Climate")
                    ForEach(store.climate) { d in
                        CheckRow(title: d.name, detail: d.stateText(store.layout.temperatureUnit), symbol: "snowflake", isOn: climate.contains(d.id)) {
                            climate.formSymmetricDifference([d.id])
                        }
                    }
                }
            }
            Button("Save scene") {
                store.saveScene(id: editing?.id, name: name.trimmingCharacters(in: .whitespaces), symbol: symbol,
                                lights: lights, climate: climate, keepingSettings: !takesCurrent)
                Haptics.success()
                dismiss()
            }
            .buttonStyle(.primary)
            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || (lights.isEmpty && climate.isEmpty))
            Button("Cancel") { dismiss() }.scaledFont(16, .semibold).frame(maxWidth: .infinity, minHeight: 44)
        }
        .onAppear {
            if let editing {
                (name, symbol) = (editing.name, editing.symbol)
                (lights, climate) = (Set(editing.lights.keys), Set(editing.climate.keys))
            } else if lights.isEmpty {
                lights = Set(store.allLights.filter { $0.isOn && $0.kind == .lamp }.map(\.id))
            }
        }
    }
}

/// Puts favorites, own scenes and rooms in the order the user wants.
struct ReorderView: View {
    @Environment(HomeStore.self) private var store
    @Environment(SensorStore.self) private var sensors
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                let favorites = store.layout.favorites.compactMap { id -> (id: String, name: String)? in
                    if let item = store.item(id) { return (id, item.name) }
                    return sensors.thermometers.first { $0.id == id }.map { (id, store.layout.names[id] ?? $0.name) }
                }
                section("Favorites", favorites) { store.setFavoriteOrder($0) }
                section("My scenes", store.layout.scenes.map { ($0.id, $0.name) }) { store.setSceneOrder($0) }
                section("Rooms", store.realRooms.map { ($0.id, $0.name) }) { store.setRoomOrder($0 + store.zones.map(\.id)) }
                section("Zones", store.zones.map { ($0.id, $0.name) }) { store.setRoomOrder(store.realRooms.map(\.id) + $0) }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Reorder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }

    @ViewBuilder private func section(_ title: String, _ rows: [(id: String, name: String)],
                                      save: @escaping ([String]) -> Void) -> some View {
        if !rows.isEmpty {
            Section(title) {
                ForEach(rows, id: \.id) { Text($0.name) }
                    .onMove { from, to in
                        var ids = rows.map(\.id)
                        ids.move(fromOffsets: from, toOffset: to)
                        save(ids)
                    }
            }
        }
    }
}
