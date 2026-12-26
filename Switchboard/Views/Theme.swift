import SwiftUI

enum Theme {
    static let ground = Color(red: 0.043, green: 0.039, blue: 0.071)
    static let accent = Color(red: 1.0, green: 0.71, blue: 0.28)
    static let secondaryText = Color(red: 0.84, green: 0.82, blue: 0.89)
}

/// Dark ground with soft colored glows that the glass surfaces refract.
struct Backdrop: View {
    var glow: Color = Color(red: 1.0, green: 0.59, blue: 0.24)

    var body: some View {
        ZStack {
            Theme.ground
            RadialGradient(colors: [glow.opacity(0.50), .clear], center: UnitPoint(x: 0.12, y: 0.05), startRadius: 0, endRadius: 330)
            RadialGradient(colors: [Color(red: 0.49, green: 0.37, blue: 1.0).opacity(0.50), .clear], center: UnitPoint(x: 1.0, y: 0.35), startRadius: 0, endRadius: 330)
            RadialGradient(colors: [Color(red: 0.16, green: 0.59, blue: 0.82).opacity(0.45), .clear], center: UnitPoint(x: 0.2, y: 1.0), startRadius: 0, endRadius: 380)
        }
        .ignoresSafeArea()
    }
}

/// Tinted glass. iOS 26 has the real thing; older versions get a frosted look-alike.
struct GlassSurface: ViewModifier {
    var radius: CGFloat = 28
    var tint: Color? = nil

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            content
                .contentShape(shape)
                .glassEffect(tint.map { Glass.regular.tint($0.opacity(0.62)) } ?? .regular, in: shape)
        } else {
            frosted(content, shape)
        }
        #else
        frosted(content, shape)
        #endif
    }

    private func frosted(_ content: Content, _ shape: RoundedRectangle) -> some View {
        content
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    if let tint { shape.fill(tint.opacity(0.58)) }
                    shape.fill(LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0)],
                                              startPoint: .topLeading, endPoint: UnitPoint(x: 0.6, y: 0.6)))
                    if tint != nil {
                        shape.fill(LinearGradient(colors: [.clear, .black.opacity(0.14)], startPoint: .top, endPoint: .bottom))
                    }
                }
                // Only the shape casts the shadow, so it isn't worked out again for every change on the card.
                .background { shape.fill(.black.opacity(0.2)).shadow(color: .black.opacity(0.28), radius: 14, y: 8) }
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.08), .white.opacity(0.22)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 1)
            }
            .contentShape(shape)
    }
}

/// A font size that grows and shrinks with the text size chosen in iOS Settings.
private struct ScaledFont: ViewModifier {
    @ScaledMetric private var size: CGFloat
    private let weight: Font.Weight

    init(size: CGFloat, weight: Font.Weight) {
        // Large titles grow less than body text.
        _size = ScaledMetric(wrappedValue: size, relativeTo: size > 26 ? .largeTitle : .body)
        self.weight = weight
    }

    func body(content: Content) -> some View { content.font(.system(size: size, weight: weight)) }
}

extension View {
    func glass(radius: CGFloat = 28, tint: Color? = nil) -> some View {
        modifier(GlassSurface(radius: radius, tint: tint))
    }

    func scaledFont(_ size: CGFloat, _ weight: Font.Weight = .regular) -> some View {
        modifier(ScaledFont(size: size, weight: weight))
    }

    /// The padding inside every card, and its glass.
    func card(tint: Color? = nil) -> some View {
        padding(18).frame(maxWidth: .infinity, alignment: .leading).glass(tint: tint)
    }
}

/// Light taps that confirm what the finger did.
@MainActor
enum Haptics {
    private static let impact = UIImpactFeedbackGenerator(style: .light)
    private static let selection = UISelectionFeedbackGenerator()

    static func tap() { impact.impactOccurred() }
    static func tick() { selection.selectionChanged() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
}

// MARK: Buttons

/// The one amber button that completes a screen.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaledFont(17, .semibold)
            .foregroundStyle(Color(red: 0.17, green: 0.11, blue: 0.02))
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(Theme.accent, in: Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
    }
}

/// A full-width glass button.
struct GlassButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaledFont(17, .semibold)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 52)
            .glass(radius: 26)
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// A button inside a card.
struct SoftButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaledFont(15, .semibold)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(.white.opacity(0.18), in: Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
    }
}

extension ButtonStyle where Self == PrimaryButtonStyle { static var primary: PrimaryButtonStyle { .init() } }
extension ButtonStyle where Self == GlassButtonStyle { static var glassWide: GlassButtonStyle { .init() } }
extension ButtonStyle where Self == SoftButtonStyle { static var soft: SoftButtonStyle { .init() } }
