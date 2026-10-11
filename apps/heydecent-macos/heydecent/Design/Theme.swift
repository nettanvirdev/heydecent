import SwiftUI

/// Product naming lives here so the brand can be swapped in one place.
enum Brand {
    static let name = "HeyDecent"
    static let agent = "Buddy"
    static let agents = "Buddies"
    static let version = "1.0.0 (1)"
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha
        )
    }
}

/// Colors sampled from the reference captures (see apps/docs/heydecent-teardown.md).
enum Theme {
    // Text
    static let textPrimary = Color(hex: 0xEDEDEF)
    static let textSecondary = Color(hex: 0x8E8E96)
    static let textTertiary = Color(hex: 0x5E5E66)

    // Onboarding card
    static let cardTop = Color(hex: 0x1F2032)
    static let cardMid = Color(hex: 0x13151F)
    static let cardBottom = Color(hex: 0x0D0F19)
    static let rim = Color.white.opacity(0.13)

    // Graphite surfaces (home, settings, peek, toast)
    static let sidebar = Color(hex: 0x1F1F1F)
    static let content = Color(hex: 0x1C1C1C)
    static let group = Color(hex: 0x2A2A2A)
    static let groupRim = Color.white.opacity(0.07)
    static let sidebarSelected = Color(hex: 0x3A3A39)
    static let field = Color(hex: 0x2A2A2C)
    static let suggestionCard = Color(hex: 0x3A3A3C)
    static let toast = Color(hex: 0x2B2B2D)

    // Candy blue
    static let candy0 = Color(hex: 0xEFF4FD)
    static let candy1 = Color(hex: 0xCCE2FE)
    static let candy2 = Color(hex: 0xAFD3FF)
    static let candy3 = Color(hex: 0x9ECAEE)
    static let candyBorder = Color(hex: 0x2A2C9C)

    // Cursor
    static let cursorBlue = Color(hex: 0x5894F8)
    static let cursorRed = Color(hex: 0xF17266)
    static let cursorYellow = Color(hex: 0xD6B04C)
    static let cursorGreen = Color(hex: 0x6DC797)
    static let heroBlue = Color(hex: 0x2E6AF3)

    // Peach chat bubbles
    static let peachTop = Color(hex: 0xFDF0E3)
    static let peachBottom = Color(hex: 0xF5C9A2)
    static let peachBorder = Color(hex: 0x8C6A4E)
    static let peachText = Color(hex: 0x24170C)

    // Notch voice states
    static let listening = Color(hex: 0x5FD3B0)
    static let listeningBars = Color(hex: 0xA8F2D8)
    static let thinking = Color(hex: 0xC83CD8)
    static let thinkingDots = Color(hex: 0xFF9BD6)
    static let speaking = Color(hex: 0xF28A3C)
    static let speakingBars = Color(hex: 0xF5B879)

    // Misc
    static let unreadDot = Color(hex: 0x3D8BF7)
    static let meterBlue = Color(hex: 0x4A7AF5)
    static let meterIdle = Color(hex: 0x34353F)
    static let toggleOff = Color(hex: 0x48484C)
    static let destructive = Color(hex: 0xF0695E)
    static let doneDot = Color(hex: 0xF0B08A)
}

enum CursorColor: String, CaseIterable, Identifiable {
    case red, blue, yellow, green
    var id: String { rawValue }
    var color: Color {
        switch self {
        case .red: Theme.cursorRed
        case .blue: Theme.cursorBlue
        case .yellow: Theme.cursorYellow
        case .green: Theme.cursorGreen
        }
    }
}

/// The dark navy "glass" card used by the onboarding window and tour.
struct GlassCardBackground: View {
    var cornerRadius: CGFloat = 14
    /// When true the card is real frosted glass: whatever is behind the window shows through, blurred.
    var frosted = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            if frosted {
                OutsideShadow(shape: shape, color: .black.opacity(0.45), radius: 28, y: 18)
                BehindWindowBlur(cornerRadius: cornerRadius, material: .hudWindow)
            }
            shape.fill(
                LinearGradient(
                    stops: [
                        .init(color: Theme.cardTop.opacity(frosted ? 0.50 : 1), location: 0),
                        .init(color: Theme.cardMid.opacity(frosted ? 0.58 : 1), location: 0.45),
                        .init(color: Theme.cardBottom.opacity(frosted ? 0.66 : 1), location: 1),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            // Soft diagonal sheen that sells the glass feel.
            shape.fill(
                LinearGradient(
                    stops: [
                        .init(color: .white.opacity(0), location: 0.30),
                        .init(color: .white.opacity(frosted ? 0 : 0.035), location: 0.48),
                        .init(color: .white.opacity(0), location: 0.62),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            shape.strokeBorder(
                LinearGradient(
                    colors: [.white.opacity(frosted ? 0.30 : 0.20), .white.opacity(frosted ? 0.10 : 0.07), .white.opacity(frosted ? 0.18 : 0.12)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 1
            )
        }
        .modifier(SolidCardShadow(enabled: !frosted))
    }
}

private struct SolidCardShadow: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled {
            content.compositingGroup().shadow(color: .black.opacity(0.55), radius: 30, y: 18)
        } else {
            content
        }
    }
}

/// Graphite group used for settings rows.
struct GroupBackground: View {
    var cornerRadius: CGFloat = 12
    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Theme.group)
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Theme.groupRim, lineWidth: 1)
            )
    }
}

extension View {
    /// Applies a hover highlight used by list rows and icon buttons.
    func hoverHighlight(cornerRadius: CGFloat = 8, opacity: Double = 0.06) -> some View {
        modifier(HoverHighlight(cornerRadius: cornerRadius, opacity: opacity))
    }
}

private struct HoverHighlight: ViewModifier {
    var cornerRadius: CGFloat
    var opacity: Double
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.white.opacity(hovering ? opacity : 0))
            )
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}
