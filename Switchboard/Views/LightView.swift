import SwiftUI

struct LightView: View {
    @Environment(HomeStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let roomID: String
    let lightID: String

    private enum Mode: String { case white = "White", color = "Color" }
    @State private var mode: Mode = .color
    @State private var hue = 0.1
    @State private var sat = 0.8
    @State private var loaded = false

    private let recent: [(String, Color)] = [
        ("Amber", Color(red: 1.0, green: 0.66, blue: 0.23)),
        ("Warm white", Color(red: 1.0, green: 0.91, blue: 0.78)),
        ("Ice", Color(red: 0.61, green: 0.91, blue: 1.0)),
        ("Violet", Color(red: 0.55, green: 0.42, blue: 1.0)),
        ("Pink", Color(red: 0.94, green: 0.32, blue: 0.61)),
        ("Green", Color(red: 0.20, green: 0.78, blue: 0.35)),
    ]

    var body: some View {
        let light = store.light(lightID, in: roomID)
        ZStack {
            Backdrop(glow: light?.isOn == true ? (light?.color ?? .orange) : Color(white: 0.3))
            if let light, let room = store.findRoom(roomID) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(spacing: 10) {
                            GlassCircleButton(systemImage: "arrow.left", label: "Back") { dismiss() }
                            Spacer()
                            MasterToggle(isOn: Binding(get: { light.isOn }, set: { store.setLight(light.id, in: roomID, on: $0) }),
                                         label: light.name)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(light.name).font(.system(size: 36, weight: .bold)).tracking(-1)
                            Text("\(room.name) · \(light.online ? (light.isOn ? "\(Int(light.brightness.rounded()))%" : "Off") : "Offline")")
                                .font(.system(size: 14)).foregroundStyle(Theme.secondaryText)
                        }
                        .padding(.leading, 6)

                        if light.supportsColor && light.supportsTemperature {
                            Picker("Mode", selection: $mode) {
                                Text("White").tag(Mode.white)
                                Text("Color").tag(Mode.color)
                            }
                            .pickerStyle(.segmented)
                        }

                        if mode == .color && light.supportsColor {
                            ColorWheel(hue: hue, sat: sat) { newHue, newSat in
                                hue = newHue
                                sat = newSat
                                store.setLightColor(light.id, in: roomID, Color(hue: newHue, saturation: newSat, brightness: 1))
                            }
                                .frame(width: 236, height: 236)
                                .frame(maxWidth: .infinity)
                                .shadow(color: Color(hue: hue, saturation: sat, brightness: 1).opacity(0.45), radius: 36)
                        } else if light.supportsTemperature {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("Color temperature").font(.system(size: 15, weight: .semibold))
                                GlassSlider(
                                    value: Double(light.mirek ?? 366),
                                    range: 153...500,
                                    track: AnyShapeStyle(LinearGradient(colors: [Color(red: 0.7, green: 0.82, blue: 1.0), .white, Color(red: 1.0, green: 0.72, blue: 0.4)],
                                                                         startPoint: .leading, endPoint: .trailing)),
                                    onCommit: { store.setLightTemperature(light.id, in: roomID, mirek: Int($0)) }
                                )
                                .accessibilityLabel("Color temperature")
                            }
                            .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 18)
                            .glass()
                        }

                        if light.dimmable {
                            BrightnessPanel(value: light.isOn ? light.brightness : 0, accessibilityName: "Brightness") {
                                store.setLightBrightness(light.id, in: roomID, $0)
                            }
                        }

                        if light.supportsColor {
                            SectionLabel("Recent colors")
                            HStack {
                                ForEach(recent, id: \.0) { item in
                                    Button {
                                        mode = .color
                                        store.setLightColor(light.id, in: roomID, item.1)
                                        showColor(item.1)
                                    } label: {
                                        Circle().fill(item.1).frame(width: 44, height: 44)
                                            .overlay(Circle().strokeBorder(.white.opacity(0.55), lineWidth: 2))
                                            .shadow(color: .black.opacity(0.3), radius: 5, y: 3)
                                    }
                                    .accessibilityLabel(item.0)
                                    if item.0 != recent.last?.0 { Spacer() }
                                }
                            }
                            .padding(.horizontal, 4)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
                .scrollIndicators(.hidden)
                .onAppear {
                    guard !loaded else { return }
                    loaded = true
                    showColor(light.color)
                    mode = (light.isWhiteMode || !light.supportsColor) ? .white : .color
                }
                // Follow changes made elsewhere, such as a scene or the Hue app.
                .onChange(of: light.xy) { _, new in
                    let shown = ColorMath.xy(for: Color(hue: hue, saturation: sat, brightness: 1))
                    if !light.isWhiteMode, new != shown { showColor(light.color) }
                }
            } else {
                Color.clear.onAppear { dismiss() }  // the light is gone, e.g. after disconnecting
            }
        }
        .foregroundStyle(.white)
        .toolbar(.hidden, for: .navigationBar)
    }

    private func showColor(_ color: Color) {
        (hue, sat) = ColorMath.hueSat(of: color)
    }
}

/// Hue/saturation disc: angle is hue, distance from the centre is saturation.
/// Like the slider it follows the finger by itself, so nothing else redraws until the finger lifts.
struct ColorWheel: View {
    let hue: Double
    let sat: Double
    var onCommit: (_ hue: Double, _ sat: Double) -> Void

    private struct Spot: Equatable { var hue: Double; var sat: Double }
    @GestureState private var dragged: Spot?

    private static let spectrum = (0...12).map { Color(hue: Double($0) / 12, saturation: 1, brightness: 1) }

    var body: some View {
        GeometryReader { geo in
            let r = min(geo.size.width, geo.size.height) / 2
            let spot = dragged ?? Spot(hue: hue, sat: sat)
            let angle = spot.hue * 2 * Double.pi
            ZStack {
                Circle().fill(AngularGradient(colors: Self.spectrum, center: .center))
                Circle().fill(RadialGradient(colors: [.white, .white.opacity(0)], center: .center, startRadius: 0, endRadius: r))
                Circle().strokeBorder(.white.opacity(0.45), lineWidth: 3)
                Circle().fill(Color(hue: spot.hue, saturation: spot.sat, brightness: 1))
                    .frame(width: 34, height: 34)
                    .overlay(Circle().strokeBorder(.white, lineWidth: 4))
                    .shadow(color: .black.opacity(0.45), radius: 5, y: 2)
                    .position(x: r + CGFloat(cos(angle) * spot.sat) * r, y: r + CGFloat(sin(angle) * spot.sat) * r)
            }
            .frame(width: 2 * r, height: 2 * r)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($dragged) { g, state, _ in state = Self.spot(at: g.location, radius: r) }
                    .onEnded { g in
                        let end = Self.spot(at: g.location, radius: r)
                        onCommit(end.hue, end.sat)
                    }
            )
        }
        .accessibilityElement()
        .accessibilityLabel("Color wheel")
    }

    private static func spot(at p: CGPoint, radius r: CGFloat) -> Spot {
        let dx = Double(p.x - r), dy = Double(p.y - r)
        let turn = atan2(dy, dx) / (2 * Double.pi)
        return Spot(hue: turn < 0 ? turn + 1 : turn, sat: min(hypot(dx, dy) / Double(r), 1))
    }
}
