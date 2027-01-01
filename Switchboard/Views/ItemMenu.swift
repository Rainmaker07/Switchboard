import SwiftUI

/// What can be done with a room, light, device or scene besides switching it. Used by the long-press menu
/// and by the "..." button.
struct ItemMenu: View {
    @Environment(HomeStore.self) private var store
    let id: String
    let rename: () -> Void
    var edit: () -> Void = {}

    private static let quickColors: [(name: String, xy: XY)] = [
        ("Amber", ColorMath.rgbToXY(r: 1.0, g: 0.66, b: 0.23)), ("Red", ColorMath.rgbToXY(r: 1.0, g: 0.2, b: 0.15)),
        ("Pink", ColorMath.rgbToXY(r: 0.94, g: 0.32, b: 0.61)), ("Violet", ColorMath.rgbToXY(r: 0.55, g: 0.42, b: 1.0)),
        ("Blue", ColorMath.rgbToXY(r: 0.2, g: 0.4, b: 1.0)), ("Green", ColorMath.rgbToXY(r: 0.2, g: 0.78, b: 0.35)),
    ]

    var body: some View {
        let room = store.findRoom(id)
        let light = room == nil ? store.light(id) : nil
        let item = store.item(id)

        Button { store.toggleFavorite(id) } label: {
            store.isFavorite(id) ? Label("Remove from Favorites", systemImage: "star.slash") : Label("Add to Favorites", systemImage: "star")
        }
        if item?.isOn == true {
            Menu {
                ForEach(HomeStore.timerMinutes, id: \.self) { minutes in
                    Button(Self.title(minutes)) { Task { await store.setTimer(for: id, minutes: minutes) } }
                }
            } label: { Label("Turn off in…", systemImage: "timer") }
        }
        if light?.supportsColor == true || room?.lamps.contains(where: \.supportsColor) == true {
            Menu {
                ForEach(Self.quickColors, id: \.name) { color in
                    Button { store.setColor(id, color.xy) } label: { Label { Text(color.name) } icon: { Self.dot(color.xy) } }
                }
            } label: { Label("Color", systemImage: "paintpalette") }
        }
        if let room, !room.scenes.isEmpty {
            Menu {
                ForEach(room.scenes) { scene in
                    Button { store.recall(scene, in: id) } label: { Label(scene.name, systemImage: scene.isActive ? "checkmark" : scene.symbol) }
                }
            } label: { Label("Scenes", systemImage: "sparkles") }
        }
        if room == nil, item?.kind != .scene, light.map(store.canMove) ?? true, !store.placeableRooms.isEmpty {
            Menu {
                ForEach(store.placeableRooms) { target in
                    Button { store.place(id, in: target.id) } label: {
                        Label(target.name, systemImage: store.isPlaced(id, in: target.id) ? "checkmark" : target.symbol)
                    }
                }
                if !store.isUnplaced(id) {
                    Divider()
                    Button("Take out of room") { store.place(id, in: nil) }
                }
            } label: { Label("Move to room", systemImage: "arrow.right.square") }
        }
        if item?.kind == .scene {
            Button(action: edit) { Label("Edit scene", systemImage: "slider.horizontal.3") }
        }
        Button(action: rename) { Label("Rename", systemImage: "pencil") }
        if room?.kind == .custom {
            Button(role: .destructive) { store.deleteRoom(id) } label: { Label("Delete room", systemImage: "trash") }
        }
        if item?.kind == .scene {
            Button(role: .destructive) { store.deleteScene(id) } label: { Label("Delete scene", systemImage: "trash") }
        }
    }

    static func title(_ minutes: Int) -> String {
        minutes < 60 ? "\(minutes) minutes" : (minutes == 60 ? "1 hour" : "\(minutes / 60) hours")
    }

    /// Menus only show colors that are part of an image.
    private static func dot(_ xy: XY) -> Image {
        let color = UIColor(ColorMath.xyToColor(x: xy.x, y: xy.y))
        let image = UIImage(systemName: "circle.fill")?.withTintColor(color, renderingMode: .alwaysOriginal)
        return Image(uiImage: image ?? UIImage())
    }
}

/// Asks for a new name.
private struct RenameAlert: ViewModifier {
    @Environment(HomeStore.self) private var store
    let id: String
    let name: String
    @Binding var isShown: Bool
    @State private var text = ""

    func body(content: Content) -> some View {
        content
            .onChange(of: isShown) { _, shown in if shown { text = name } }
            .alert("Rename", isPresented: $isShown) {
                TextField("Name", text: $text)
                Button("Save") { store.rename(id, to: text) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The name is only used in this app. Leave it empty for the original name.")
            }
    }
}

/// Long-press menu for a card.
private struct ItemContextMenu: ViewModifier {
    @Environment(HomeStore.self) private var store
    @State private var editing: CustomScene?
    let id: String
    let name: String
    let symbol: String
    @State private var isRenaming = false

    func body(content: Content) -> some View {
        content
            .contextMenu {
                ItemMenu(id: id, rename: { isRenaming = true }, edit: { editing = store.layout.scenes.first { $0.id == id } })
            } preview: {
                Label(name, systemImage: symbol).font(.title3.weight(.semibold)).padding(24)
            }
            .modifier(RenameAlert(id: id, name: name, isShown: $isRenaming))
            .sheet(item: $editing) { SceneEditor(editing: $0) }
    }
}

extension View {
    func itemMenu(_ id: String, name: String, symbol: String) -> some View {
        modifier(ItemContextMenu(id: id, name: name, symbol: symbol))
    }
}

/// The same menu behind a round "..." button.
struct ItemMenuButton: View {
    let id: String
    let name: String
    @State private var isRenaming = false

    var body: some View {
        Menu { ItemMenu(id: id) { isRenaming = true } } label: { CircleIcon(systemImage: "ellipsis") }
            .accessibilityLabel("More")
            .modifier(RenameAlert(id: id, name: name, isShown: $isRenaming))
    }
}

struct CircleIcon: View {
    let systemImage: String

    var body: some View {
        Image(systemName: systemImage)
            .scaledFont(18, .semibold)
            .foregroundStyle(.white)
            .frame(width: 48, height: 48)
            .glass(radius: 24)
    }
}
