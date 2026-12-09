import SwiftUI

/// Thick glass slider with a white knob. `value` is 0...100 unless `range` says otherwise.
struct GlassSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...100
    var track: AnyShapeStyle = AnyShapeStyle(Color.black.opacity(0.25))
    var onCommit: () -> Void = {}

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let fraction = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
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
                    .onChanged { g in
                        let f = min(max(Double(g.location.x / w), 0), 1)
                        value = range.lowerBound + f * (range.upperBound - range.lowerBound)
                    }
                    .onEnded { _ in onCommit() }
            )
        }
        .frame(height: 26)
        .accessibilityRepresentation {
            Slider(value: $value, in: range) { editing in
                if !editing { onCommit() }
            }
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
