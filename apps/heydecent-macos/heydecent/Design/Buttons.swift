import SwiftUI

enum CandyTint {
    case blue, mint, white

    var stops: [Color] {
        switch self {
        case .blue: [Theme.candy0, Theme.candy1, Theme.candy2, Theme.candy3]
        case .mint: [Color(hex: 0xEFFCF2), Color(hex: 0xD3F2DB), Color(hex: 0xB7E7C5), Color(hex: 0xA2DAB2)]
        case .white: [Color(hex: 0xFFFFFF), Color(hex: 0xF4F4F6), Color(hex: 0xE4E5E9), Color(hex: 0xD3D4DA)]
        }
    }

    var border: Color {
        switch self {
        case .blue: Theme.candyBorder
        case .mint: Color(hex: 0x5E9D72)
        case .white: Color(hex: 0x8D8E94)
        }
    }

    static let disabledStops: [Color] = [Color(hex: 0xA9B2C6), Color(hex: 0x939DB3), Color(hex: 0x838EA6), Color(hex: 0x76809A)]
}

/// The glossy "aqua" capsule that is the signature control of the product.
struct CandyCapsule: View {
    var tint: CandyTint = .blue
    var enabled = true
    var pressed = false
    var outerRing = true
    @Environment(\.candyGlass) private var glass

    var body: some View {
        if glass {
            glassBody
        } else {
            solidBody
        }
    }

    /// Translucent glass: frosts what's under it, keeps the candy tint, white rim and specular shine.
    private var glassBody: some View {
        let colors = enabled ? tint.stops : CandyTint.disabledStops
        return GeometryReader { g in
            let h = g.size.height
            ZStack {
                Capsule().fill(.ultraThinMaterial)
                Capsule().fill(
                    LinearGradient(
                        stops: [
                            .init(color: colors[0].opacity(0.88), location: 0),
                            .init(color: colors[1].opacity(0.76), location: 0.30),
                            .init(color: colors[2].opacity(0.68), location: 0.65),
                            .init(color: colors[3].opacity(0.80), location: 1),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                Capsule()
                    .fill(LinearGradient(colors: [.white.opacity(enabled ? 0.75 : 0.3), .white.opacity(0)], startPoint: .top, endPoint: .bottom))
                    .frame(width: max(0, g.size.width - h * 0.55), height: h * 0.42)
                    .position(x: g.size.width / 2, y: 2 + h * 0.21)
                Capsule().strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.85), .white.opacity(0.25), .white.opacity(0.55)], startPoint: .top, endPoint: .bottom),
                    lineWidth: 1
                )
                Capsule().strokeBorder(tint.border.opacity(enabled ? 0.45 : 0.2), lineWidth: 1).padding(1)
            }
        }
        .background(
            Capsule()
                .stroke(Color.black.opacity(outerRing ? 0.3 : 0), lineWidth: 1)
                .padding(-1.5)
        )
        .brightness(pressed ? -0.07 : 0)
    }

    private var solidBody: some View {
        let colors = enabled ? tint.stops : CandyTint.disabledStops
        return GeometryReader { g in
            let h = g.size.height
            ZStack {
                Capsule().fill(
                    LinearGradient(
                        stops: [
                            .init(color: colors[0], location: 0),
                            .init(color: colors[1], location: 0.28),
                            .init(color: colors[2], location: 0.62),
                            .init(color: colors[3], location: 1),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                // Top specular band.
                Capsule()
                    .fill(LinearGradient(colors: [.white.opacity(enabled ? 0.9 : 0.35), .white.opacity(0)], startPoint: .top, endPoint: .bottom))
                    .frame(width: max(0, g.size.width - h * 0.55), height: h * 0.42)
                    .position(x: g.size.width / 2, y: 2 + h * 0.21)
                // Bottom reflection line.
                Capsule()
                    .fill(Color.white.opacity(enabled ? 0.6 : 0.2))
                    .frame(width: max(0, g.size.width - h * 1.0), height: 1.5)
                    .position(x: g.size.width / 2, y: h - 3.5)
                Capsule().strokeBorder(tint.border.opacity(enabled ? 1 : 0.35), lineWidth: 1)
            }
        }
        .background(
            Capsule()
                .stroke(Color.black.opacity(outerRing ? 0.45 : 0), lineWidth: 1)
                .padding(-1.5)
        )
        .brightness(pressed ? -0.07 : 0)
    }
}

struct CandyButtonStyle: ButtonStyle {
    var tint: CandyTint = .blue
    var height: CGFloat = 40
    var fontSize: CGFloat = 15
    var horizontalPadding: CGFloat = 22
    var fullWidth = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: fontSize, weight: .semibold))
            .foregroundStyle(isEnabled ? Color.black : Color.black.opacity(0.45))
            .shadow(color: .white.opacity(isEnabled ? 0.65 : 0), radius: 0, x: 0, y: 1)
            .lineLimit(1)
            .padding(.horizontal, horizontalPadding)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .frame(height: height)
            .background(CandyCapsule(tint: tint, enabled: isEnabled, pressed: configuration.isPressed))
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// Dark capsule used for secondary actions ("Type…", chips, "Apps +").
struct DarkCapsuleButtonStyle: ButtonStyle {
    var height: CGFloat = 36
    var fontSize: CGFloat = 13
    var horizontalPadding: CGFloat = 14
    var foreground: Color = Theme.textPrimary
    var fill: Color = Color(hex: 0x26272B)

    func makeBody(configuration: Configuration) -> some View {
        DarkCapsuleBody(configuration: configuration, height: height, fontSize: fontSize, horizontalPadding: horizontalPadding, foreground: foreground, fill: fill)
    }

    private struct DarkCapsuleBody: View {
        let configuration: Configuration
        let height: CGFloat
        let fontSize: CGFloat
        let horizontalPadding: CGFloat
        let foreground: Color
        let fill: Color
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: fontSize, weight: .semibold))
                .foregroundStyle(foreground)
                .lineLimit(1)
                .padding(.horizontal, horizontalPadding)
                .frame(height: height)
                .background(
                    Capsule()
                        .fill(fill.opacity(configuration.isPressed ? 0.7 : 1))
                        .brightness(hovering ? 0.04 : 0)
                )
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
                .contentShape(Capsule())
                .onHover { hovering = $0 }
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.spring(response: 0.22, dampingFraction: 0.7), value: configuration.isPressed)
        }
    }
}

/// Small white glossy pill ("Check for updates", "Change", "Open").
struct WhitePillButtonStyle: ButtonStyle {
    var height: CGFloat = 26
    var fontSize: CGFloat = 12
    var horizontalPadding: CGFloat = 12

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: fontSize, weight: .semibold))
            .foregroundStyle(Color.black)
            .lineLimit(1)
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .background(CandyCapsule(tint: .white, pressed: configuration.isPressed, outerRing: false))
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}

/// Borderless icon button with hover background.
struct IconButton: View {
    let systemName: String
    var size: CGFloat = 14
    var frame: CGFloat = 28
    var color: Color = Theme.textSecondary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(color)
                .frame(width: frame, height: frame)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight(cornerRadius: frame / 2, opacity: 0.08)
    }
}

/// Plain text button with hover dim ("‹ Back", "Skip demo").
struct TextLinkButton: View {
    let title: String
    var systemImage: String?
    var color: Color = Theme.textSecondary
    var fontSize: CGFloat = 13
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.lightSurface) private var light

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage {
                    Image(systemName: systemImage).font(.system(size: fontSize - 2, weight: .semibold))
                }
                Text(title).font(.system(size: fontSize, weight: .medium))
            }
            .foregroundStyle(light ? (hovering ? Ink.primary : Ink.secondary) : (hovering ? Theme.textPrimary : color))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
