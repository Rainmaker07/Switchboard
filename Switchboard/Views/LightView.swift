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

    private static let coldToWarm = LinearGradient(
        colors: [Color(red: 0.7, green: 0.82, blue: 1.0), .white, Color(red: 1.0, green: 0.72, blue: 0.4)],
        startPoint: .leading, endPoint: .trailing)

    var body: some View {
        if let light = store.light(lightID, in: roomID) ?? store.light(lightID), let room = store.findRoom(roomID) {
            Screen(glow: light.isOn ? light.color : Color(white: 0.3)) {
                HStack(spacing: 10) {
                    GlassCircleButton(systemImage: "arrow.left", label: "Back") { dismiss() }
                    Spacer()
                    ItemMenuButton(id: light.id, name: light.name)
                    MasterToggle(isOn: Binding(get: { light.isOn }, set: { store.setLight(light.id, on: $0) }), label: light.name)
                        .disabled(!light.online)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(light.name).scaledFont(36, .bold).tracking(-1)
                    Text("\(room.name) · \(light.stateText)").scaledFont(14).foregroundStyle(Theme.secondaryText)
                }
                .padding(.leading, 6)
                if !light.online {
                    EmptyCard(title: "Can't reach this light", text: "It may be switched off at the wall. You can use it again as soon as it answers.")
                }
                controls(light)
                    .disabled(!light.online)
                    .opacity(light.online ? 1 : 0.45)
            }
            .toolbar(.hidden, for: .navigationBar)
            .onAppear {
                showColor(light.color)
                showMode(of: light)
            }
            // Follow changes made elsewhere, such as a scene or the Hue app.
            .onChange(of: light.xy) { _, new in
                let shown = ColorMath.xy(for: Color(hue: hue, saturation: sat, brightness: 1))
                if !light.isWhiteMode, new != shown { showColor(light.color) }
            }
            .onChange(of: light.isWhiteMode) { showMode(of: light) }
        } else {
            Color.clear.onAppear { dismiss() }  // the light is gone, e.g. after disconnecting
        }
    }

    @ViewBuilder private func controls(_ light: Light) -> some View {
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
                store.setLightColor(light.id, Color(hue: newHue, saturation: newSat, brightness: 1))
            }
            .frame(width: 236, height: 236)
            .frame(maxWidth: .infinity)
            .shadow(color: Color(hue: hue, saturation: sat, brightness: 1).opacity(0.45), radius: 36)
            .padding(.vertical, 6)
        } else if light.supportsTemperature {
            VStack(alignment: .leading, spacing: 12) {
                Text("Color temperature").scaledFont(15, .semibold)
                GlassSlider(
                    value: Double(light.mirek ?? 366),
                    range: Double(light.mirekRange.lowerBound)...Double(light.mirekRange.upperBound),
                    track: AnyShapeStyle(Self.coldToWarm),
                    onCommit: { store.setLightTemperature(light.id, mirek: Int($0)) }
                )
                .accessibilityLabel("Color temperature")
            }
            .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 18)
            .glass()
        }
        if light.dimmable {
            ValuePanel(title: "Brightness", value: light.isOn ? light.brightness : 0) { store.setLightBrightness(light.id, $0) }
        }
        if light.supportsColor, !store.layout.recentColors.isEmpty {
            SectionLabel("Recent colors")
            HStack(spacing: 14) {
                ForEach(store.layout.recentColors, id: \.self) { xy in
                    let color = ColorMath.xyToColor(x: xy.x, y: xy.y)
                    Button {
                        Haptics.tap()
                        mode = .color
                        showColor(color)
                        store.setColor(light.id, xy)
                    } label: {
                        Circle().fill(color).frame(width: 44, height: 44)
                            .overlay(Circle().strokeBorder(.white.opacity(0.55), lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Recent color")
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private func showColor(_ color: Color) {
        (hue, sat) = ColorMath.hueSat(of: color)
    }

    private func showMode(of light: Light) {
        mode = light.isWhiteMode || !light.supportsColor ? .white : .color
    }
}

/// Hue/saturation disc: angle is hue, distance from the centre is saturation.
/// Like the slider it follows the finger by itself, so nothing else redraws until the finger lifts.
/// A tap picks a color. A drag picks one if it starts on the knob or goes sideways; otherwise the page scrolls.
struct ColorWheel: View {
    let hue: Double
    let sat: Double
    var onCommit: (_ hue: Double, _ sat: Double) -> Void

    private struct Spot: Equatable { var hue: Double; var sat: Double }
    @State private var dragged: Spot?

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
            .overlay {
                PageTouches(
                    claims: { start, speed in
                        let knob = CGPoint(x: r + CGFloat(cos(angle) * spot.sat) * r, y: r + CGFloat(sin(angle) * spot.sat) * r)
                        return hypot(start.x - knob.x, start.y - knob.y) < 34 || abs(speed.x) > abs(speed.y)
                    },
                    onMove: { dragged = Self.spot(at: $0, radius: r) },
                    onEnd: { point in
                        let end = Self.spot(at: point, radius: r)
                        dragged = nil
                        // The corners of the square around the disc aren't part of it.
                        guard hypot(point.x - r, point.y - r) <= r * 1.15 else { return }
                        Haptics.tap()
                        onCommit(end.hue, end.sat)
                    },
                    onCancel: { dragged = nil })
            }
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
