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

/// The capsule behind selected chips and "on" toggles: flat, no gloss or rim.
struct CandyCapsule: View {
    var tint: CandyTint = .blue
    var enabled = true
    var pressed = false
    var outerRing = true
    @Environment(\.accent) private var accent

    var body: some View {
        Capsule()
            .fill(enabled ? (tint == .blue ? accent : tint.stops[1]) : CandyTint.disabledStops[1].opacity(0.5))
            .brightness(pressed ? -0.07 : 0)
    }
}

/// The main button: a flat white pill, like the setup and notch cards. Muted when disabled.
struct CandyButtonStyle: ButtonStyle {
    var tint: CandyTint = .blue
    var height: CGFloat = 40
    var fontSize: CGFloat = 15
    var horizontalPadding: CGFloat = 22
    var fullWidth = false

    func makeBody(configuration: Configuration) -> some View {
        FlatPill(configuration: configuration, height: height, fontSize: fontSize,
                 horizontalPadding: horizontalPadding, fullWidth: fullWidth, fill: tint == .mint ? tint.stops[1] : .white)
    }
}

/// Flat pill body shared by the light buttons: hover brightens, press shrinks a touch.
struct FlatPill: View {
    let configuration: ButtonStyleConfiguration
    var height: CGFloat
    var fontSize: CGFloat
    var horizontalPadding: CGFloat
    var fullWidth = false
    var fill: Color = .white
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        configuration.label
            .font(.system(size: fontSize, weight: .semibold))
            .foregroundStyle(isEnabled ? Color(hex: 0x111114) : Color.white.opacity(0.35))
            .lineLimit(1)
            .padding(.horizontal, horizontalPadding)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .frame(height: height)
            .background(Capsule().fill(isEnabled ? fill.opacity(hovering ? 1 : 0.92) : Color.white.opacity(0.1)))
            .contentShape(Capsule())
            .onHover { hovering = $0 }
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.15), value: hovering)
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
                .contentShape(Capsule())
                .onHover { hovering = $0 }
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.spring(response: 0.22, dampingFraction: 0.7), value: configuration.isPressed)
        }
    }
}

/// Small white pill ("Check for updates", "Change", "Open").
struct WhitePillButtonStyle: ButtonStyle {
    var height: CGFloat = 26
    var fontSize: CGFloat = 12
    var horizontalPadding: CGFloat = 12

    func makeBody(configuration: Configuration) -> some View {
        FlatPill(configuration: configuration, height: height, fontSize: fontSize, horizontalPadding: horizontalPadding)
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
