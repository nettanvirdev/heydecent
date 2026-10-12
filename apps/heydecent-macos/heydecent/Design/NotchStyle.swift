import SwiftUI

// The look of the notch setup cards, shared by Settings, the peek and the dialogs:
// black surfaces, a soft colored glow bleeding in from the left edge, an accent ring,
// tracked uppercase labels and white pills. No borders.

enum Accent {
    static let lavender = Color(hex: 0xB49BEE)
    static let amber = Color(hex: 0xF7B955)
    static let pink = Color(hex: 0xF58DC4)
    static let blue = Color(hex: 0x7FB2FF)
    static let mint = Color(hex: 0x7EE0A6)
    static let teal = Color(hex: 0x6FD6E0)
    static let peach = Color(hex: 0xF59C7A)
}

/// The accent of the surface a view sits on (a settings page, a dialog). Toggles and rings pick it up.
private struct AccentKey: EnvironmentKey {
    static let defaultValue: Color = Accent.blue
}

extension EnvironmentValues {
    var accent: Color {
        get { self[AccentKey.self] }
        set { self[AccentKey.self] = newValue }
    }
}

/// Light bleeding in from the left edge. `reach` scales it for bigger surfaces.
struct EdgeGlow: View {
    let color: Color
    var reach: CGFloat = 1
    var anchor: CGFloat = 0.28
    var intensity: Double = 1
    /// The small white hotspot at the edge. Off for big, calm surfaces.
    var hotspot = true

    var body: some View {
        GeometryReader { g in
            ZStack {
                Ellipse()
                    .fill(color)
                    .frame(width: 150 * reach, height: g.size.height * 1.15)
                    .offset(x: -g.size.width / 2 - 20 * reach, y: g.size.height * anchor)
                    .blur(radius: 34 * reach)
                    .opacity(0.75 * intensity)
                Ellipse()
                    .fill(Color.white)
                    .frame(width: 40 * reach, height: g.size.height * 0.55)
                    .offset(x: -g.size.width / 2 - 6 * reach, y: g.size.height * (anchor + 0.08))
                    .blur(radius: 16 * reach)
                    .opacity(hotspot ? 0.35 * intensity : 0)
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .allowsHitTesting(false)
    }
}

/// Ring with a symbol, like an activity gauge.
struct StepRing: View {
    let symbol: String
    let accent: Color
    var progress: CGFloat = 1
    var size: CGFloat = 42

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.12), lineWidth: size / 8.4)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(accent, style: StrokeStyle(lineWidth: size / 8.4, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: accent.opacity(0.6), radius: 5)
            Image(systemName: symbol)
                .font(.system(size: size / 3, weight: .semibold))
                .foregroundStyle(accent)
        }
        .frame(width: size, height: size)
        .animation(.spring(response: 0.6, dampingFraction: 0.8), value: progress)
    }
}

/// Tracked uppercase label ("STEP 1 OF 3 · MICROPHONE").
struct NotchLabel: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10.5, weight: .semibold))
            .tracking(1.6)
            .foregroundStyle(Color.white.opacity(0.5))
    }
}

/// White pill for the notch cards.
struct NotchPillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        FlatPill(configuration: configuration, height: 34, fontSize: 14, horizontalPadding: 20)
            .fixedSize()
    }
}

/// The surface everything sits on: black with the accent glow on the left.
struct NotchSurface: View {
    var accent: Color
    var reach: CGFloat = 1
    var anchor: CGFloat = 0.28
    var intensity: Double = 1
    var hotspot = true

    var body: some View {
        ZStack {
            Color.black
            EdgeGlow(color: accent, reach: reach, anchor: anchor, intensity: intensity, hotspot: hotspot)
        }
        .animation(.easeInOut(duration: 0.4), value: accent)
    }
}
