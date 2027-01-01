import SwiftUI
import Observation

/// Slim slider with a small white knob and a fill that brightens towards it. At its lowest value (a light
/// that is off) only a faint bar shows. `value` is 0...100 unless `range` says otherwise.
/// While the finger is down the slider shows its own position, so only the slider redraws and a
/// refresh can't move it; `onCommit` gets the final value when the finger lifts.
struct GlassSlider: View {
    var value: Double
    var range: ClosedRange<Double> = 0...100
    /// Replaces the plain bar and its fill, e.g. with a gradient that shows what each position means.
    var track: AnyShapeStyle?
    /// The value under the finger, or nil once the drag is over.
    var onDrag: (Double?) -> Void = { _ in }
    var onCommit: (Double) -> Void

    @State private var dragged: Double?

    private static let barHeight: CGFloat = 8
    private static let knobSize: CGFloat = 16
    /// Taller than what is drawn, so the slider stays easy to grab.
    private static let touchHeight: CGFloat = 26
    private static let fill = LinearGradient(colors: [.white.opacity(0.1), .white.opacity(0.46)],
                                             startPoint: .leading, endPoint: .trailing)

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let isLit = track != nil || dragged != nil || value > range.lowerBound
            let fraction = ((dragged ?? value) - range.lowerBound) / (range.upperBound - range.lowerBound)
            let radius = Self.knobSize / 2
            let knob = min(max(w * CGFloat(fraction), radius), max(w - radius, radius))  // its centre
            ZStack(alignment: .leading) {
                ZStack(alignment: .leading) {
                    Rectangle().fill(track ?? AnyShapeStyle(isLit ? Color.black.opacity(0.18) : Color.white.opacity(0.09)))
                    if isLit && track == nil { Rectangle().fill(Self.fill).frame(width: knob) }
                }
                .frame(height: Self.barHeight)
                .clipShape(Capsule())
                if isLit {
                    Circle().fill(.white).frame(width: Self.knobSize, height: Self.knobSize)
                        .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                        .offset(x: knob - radius)
                }
            }
            .frame(width: w, height: Self.touchHeight)
            .contentShape(Rectangle())
            .overlay {
                PageTouches(claims: { _, speed in abs(speed.x) > abs(speed.y) },
                            onMove: { dragged = value(at: $0.x, width: w) },
                            onEnd: { point in
                                dragged = nil
                                Haptics.tap()
                                onCommit(value(at: point.x, width: w))
                            },
                            onCancel: { dragged = nil })
            }
        }
        .frame(height: Self.touchHeight)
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

/// Touches for a control on a scrolling page. SwiftUI's drag gesture would keep the page from scrolling, so
/// this takes a tap, and a drag only if `claims` says so; any other drag scrolls the page.
struct PageTouches: UIViewRepresentable {
    /// Given where the finger went down and how it is moving.
    let claims: (_ start: CGPoint, _ velocity: CGPoint) -> Bool
    let onMove: (CGPoint) -> Void
    let onEnd: (CGPoint) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pan))
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        view.addGestureRecognizer(pan)
        view.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap)))
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.parent = self
        view.isUserInteractionEnabled = context.environment.isEnabled
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: PageTouches
        init(_ parent: PageTouches) { self.parent = parent }

        @objc func pan(_ pan: UIPanGestureRecognizer) {
            let point = pan.location(in: pan.view)
            switch pan.state {
            case .began, .changed: parent.onMove(point)
            case .ended: parent.onEnd(point)
            case .cancelled, .failed: parent.onCancel()
            default: break
            }
        }

        @objc func tap(_ tap: UITapGestureRecognizer) { parent.onEnd(tap.location(in: tap.view)) }

        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? UIPanGestureRecognizer else { return true }
            let now = pan.location(in: pan.view), moved = pan.translation(in: pan.view)
            return parent.claims(CGPoint(x: now.x - moved.x, y: now.y - moved.y), pan.velocity(in: pan.view))
        }

        /// The page waits for the control to say no, so that a drag it takes never scrolls as well.
        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            gesture is UIPanGestureRecognizer && other.view is UIScrollView
        }
    }
}

/// A title, the value under the finger and a slider, on glass. The value is anything with a unit.
struct ValuePanel: View {
    let title: String
    let value: Double
    var unit = "%"
    var tint: Color? = nil
    var isEnabled = true
    let onCommit: (Double) -> Void

    @State private var drag = DragValue()

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text(title)
                Spacer()
                DragLabel(drag: drag, value: value, unit: unit)
            }
            .scaledFont(15, .semibold)
            GlassSlider(value: value, onDrag: { drag.value = $0 }, onCommit: onCommit)
                .accessibilityLabel(title)
        }
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.5)
        .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 18)
        .glass(tint: tint)
    }
}

/// The value under the finger. Kept apart, so that only the number redraws during a drag.
@Observable
final class DragValue { var value: Double? }

struct DragLabel: View {
    let drag: DragValue
    /// Shown when nothing is being dragged.
    var value: Double?
    var unit = "%"

    var body: some View {
        if let shown = drag.value ?? value { Text("\(Int(shown.rounded()))\(unit)").monospacedDigit() }
    }
}

/// A small tag, such as the brand of a device.
struct Badge: View {
    let text: String

    var body: some View {
        Text(text).scaledFont(11, .semibold).lineLimit(1)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(.white.opacity(0.2), in: Capsule())
    }
}

/// A name and its tag. The tag moves under a name that leaves it too little room.
struct NameWithBadge: View {
    let name: String
    let badge: String?

    var body: some View {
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
    }
}

/// Glass cards that sit close together are drawn in one pass on iOS 26.
struct GlassGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: 0) { content }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// One choice out of several, side by side.
struct ChipRow: View {
    let options: [String]
    let selected: String?
    var label: (String) -> String = { $0 }
    let pick: (String) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(options, id: \.self) { option in
                    let isSelected = option == selected
                    Button { Haptics.tick(); pick(option) } label: {
                        Text(label(option)).scaledFont(14, .semibold)
                            .padding(.horizontal, 14).frame(minWidth: 44, minHeight: 40)
                            .foregroundStyle(isSelected ? Color.black.opacity(0.85) : .white)
                            .background(isSelected ? Color.white.opacity(0.92) : Color.white.opacity(0.18), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
        .scrollIndicators(.hidden)
    }
}

/// A text field on a dark rounded ground.
struct FormField: View {
    let title: String
    @Binding var text: String
    var isSecret = false

    init(_ title: String, text: Binding<String>, isSecret: Bool = false) {
        self.title = title
        _text = text
        self.isSecret = isSecret
    }

    var body: some View {
        Group {
            if isSecret { SecureField(title, text: $text) } else { TextField(title, text: $text) }
        }
        .autocorrectionDisabled()
        .padding(14)
        .background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityLabel(title)
    }
}

/// The big title at the top of a screen.
struct ScreenTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).scaledFont(42, .bold).tracking(-1.2).padding(.leading, 6)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The ground, scrolling and margins that every screen shares.
struct Screen<Content: View>: View {
    var glow = Color(red: 1.0, green: 0.59, blue: 0.24)
    @ViewBuilder let content: Content

    var body: some View {
        ZStack {
            Backdrop(glow: glow)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) { content }
                    .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .modifier(StatusBarShade())
        }
        .foregroundStyle(.white)
    }
}

/// Keeps scrolled content from running into the clock and battery. On iOS 18 it appears only once scrolled.
private struct StatusBarShade: ViewModifier {
    @State private var isScrolled = false

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content
                .onScrollGeometryChange(for: Bool.self, of: { $0.contentOffset.y + $0.contentInsets.top > 4 }) { _, scrolled in
                    isScrolled = scrolled
                }
                .overlay(alignment: .top) { shade.opacity(isScrolled ? 1 : 0).animation(.easeOut(duration: 0.15), value: isScrolled) }
        } else {
            content.overlay(alignment: .top) { shade }
        }
    }

    /// Of no height itself; its ground reaches up over the status bar.
    private var shade: some View {
        Color.clear.frame(height: 0)
            .background(Theme.ground.opacity(0.92), ignoresSafeAreaEdges: .top)
            .allowsHitTesting(false)
    }
}

/// Numbered instructions, each with an optional link.
struct Steps: View {
    struct Step { var text: String; var link: (title: String, url: String)? = nil }
    let steps: [Step]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .top, spacing: 12) {
                    Text("\(index + 1)").scaledFont(13, .bold)
                        .frame(minWidth: 26, minHeight: 26)
                        .background(.white.opacity(0.2), in: Circle())
                    VStack(alignment: .leading, spacing: 6) {
                        Text(step.text).scaledFont(15).fixedSize(horizontal: false, vertical: true)
                        if let link = step.link, let url = URL(string: link.url) {
                            Link(destination: url) { Label(link.title, systemImage: "arrow.up.right.square").scaledFont(15, .semibold) }
                                .foregroundStyle(Theme.accent)
                        }
                    }
                }
            }
        }
        .card()
    }
}

/// Says what is missing when a list is empty.
struct EmptyCard: View {
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).scaledFont(19, .semibold)
            Text(text).scaledFont(14).foregroundStyle(Theme.secondaryText)
        }
        .card()
    }
}

/// The last thing that went wrong, if anything.
struct ErrorBanner: View {
    let message: String?

    var body: some View {
        if let message {
            Text(message).scaledFont(13).foregroundStyle(Theme.accent)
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
            CircleIcon(systemImage: systemImage)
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
            .scaledFont(13, .semibold)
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
        Toggle(label, isOn: Binding(get: { isOn }, set: { Haptics.tap(); isOn = $0 }))
            .labelsHidden()
            .tint(Theme.accent)
            .scaleEffect(1.15)
            .frame(width: 64, height: 40)
            .accessibilityLabel(label)
    }
}
