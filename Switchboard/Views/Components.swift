import SwiftUI

/// Thick glass slider with a white knob. `value` is 0...100 unless `range` says otherwise.
/// While the finger is down the slider shows its own position, so only the slider redraws and a
/// refresh can't move it; `onCommit` gets the final value when the finger lifts.
struct GlassSlider: View {
    var value: Double
    var range: ClosedRange<Double> = 0...100
    var track: AnyShapeStyle = AnyShapeStyle(Color.black.opacity(0.25))
    /// The value under the finger, or nil once the drag is over.
    var onDrag: (Double?) -> Void = { _ in }
    var onCommit: (Double) -> Void

    @GestureState private var dragged: Double?

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let fraction = ((dragged ?? value) - range.lowerBound) / (range.upperBound - range.lowerBound)
            let pos = w * CGFloat(min(max(fraction, 0), 1))
            ZStack(alignment: .leading) {
                Capsule().fill(track).frame(height: 10)
                    .overlay(Capsule().strokeBorder(.white.opacity(0.08), lineWidth: 1))
                Capsule().fill(.white.opacity(0.9)).frame(width: max(pos, 0), height: 10)
                Circle().fill(.white).frame(width: 26, height: 26)
                    .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
                    .offset(x: min(max(pos - 13, -2), w - 24))
            }
            .frame(width: w, height: 26)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($dragged) { g, state, _ in state = value(at: g.location.x, width: w) }
                    .onEnded { g in onCommit(value(at: g.location.x, width: w)) }
            )
        }
        .frame(height: 26)
        .onChange(of: dragged) { _, new in onDrag(new) }
        .accessibilityRepresentation {
            Slider(value: Binding(get: { value }, set: { onCommit($0) }), in: range)
        }
    }

    private func value(at x: CGFloat, width: CGFloat) -> Double {
        let f = min(max(Double(x / max(width, 1)), 0), 1)
        return range.lowerBound + f * (range.upperBound - range.lowerBound)
    }
}

/// "Brightness 72%" with its slider, on glass.
struct BrightnessPanel: View {
    let value: Double
    let accessibilityName: String
    var tint: Color? = nil
    let onCommit: (Double) -> Void

    @State private var dragged: Double?

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Brightness").font(.system(size: 15, weight: .semibold))
                Spacer()
                Text("\(Int((dragged ?? value).rounded()))%").font(.system(size: 15, weight: .semibold))
            }
            GlassSlider(value: value, onDrag: { dragged = $0 }, onCommit: onCommit)
                .accessibilityLabel(accessibilityName)
        }
        .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 18)
        .glass(tint: tint)
    }
}

/// The last thing that went wrong, if anything.
struct ErrorBanner: View {
    let message: String?

    var body: some View {
        if let message {
            Text(message).font(.system(size: 13)).foregroundStyle(Theme.accent)
                .padding(.horizontal, 6)
                .accessibilityIdentifier("store-error")
        }
    }
}

struct GlassCircleButton: View {
    let systemImage: String
    let label: String
    var action: () -> Void = {}

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 48, height: 48)
                .glass(radius: 24)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 13, weight: .semibold))
            .tracking(1.8)
            .foregroundStyle(Theme.secondaryText)
            .padding(.leading, 6)
    }
}

/// The amber on/off switch used in screen headers.
struct MasterToggle: View {
    @Binding var isOn: Bool
    let label: String

    var body: some View {
        Toggle(label, isOn: $isOn)
            .labelsHidden()
            .tint(Theme.accent)
            .scaleEffect(1.15)
            .frame(width: 64, height: 40)
            .accessibilityLabel(label)
    }
}
