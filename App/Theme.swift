import SwiftUI

enum Theme {
    static let blush = Color(hex: 0xFADADD)
    static let pink = Color(hex: 0xF8C8DC)
    static let accent = Color(hex: 0xFF69B4)
    static let silver = Color(hex: 0xC0C0C0)
    static let silverLight = Color(hex: 0xE8E8E8)
    static let radius: CGFloat = 24

    static var background: LinearGradient {
        LinearGradient(colors: [blush, silverLight], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

/// Carte arrondie, ombre douce.
struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.85), in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .shadow(color: Theme.accent.opacity(0.15), radius: 12, y: 6)
    }
}

/// Bouton principal rose, cible tactile ≥ 44 pt, petite animation au tap.
struct PinkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(
                LinearGradient(colors: [Theme.accent, Theme.pink], startPoint: .leading, endPoint: .trailing),
                in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
            )
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

struct ScreenBackground: ViewModifier {
    func body(content: Content) -> some View {
        content.scrollContentBackground(.hidden).background(Theme.background.ignoresSafeArea())
    }
}

extension View {
    func girlyBackground() -> some View { modifier(ScreenBackground()) }
}
