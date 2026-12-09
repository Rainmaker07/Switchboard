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

/// Frosted, tinted "liquid glass" surface with a specular edge.
struct GlassSurface: ViewModifier {
    var radius: CGFloat = 28
    var tint: Color? = nil

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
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
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.08), .white.opacity(0.22)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 1)
            }
            .clipShape(shape)
            .shadow(color: .black.opacity(0.28), radius: 14, y: 8)
    }
}

extension View {
    func glass(radius: CGFloat = 28, tint: Color? = nil) -> some View {
        modifier(GlassSurface(radius: radius, tint: tint))
    }
}
