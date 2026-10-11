import SwiftUI

// MARK: - Cloud palette

enum CloudPalette: String, CaseIterable, Identifiable {
    case blue, pink, peach, green, coral
    var id: String { rawValue }

    var light: Color {
        switch self {
        case .blue: Color(hex: 0xC4E8F3)
        case .pink: Color(hex: 0xF7CFDB)
        case .peach: Color(hex: 0xFBE1CC)
        case .green: Color(hex: 0xD3F0D1)
        case .coral: Color(hex: 0xF9C6BC)
        }
    }

    var body: Color {
        switch self {
        case .blue: Color(hex: 0x95CBEB)
        case .pink: Color(hex: 0xEBA4B9)
        case .peach: Color(hex: 0xF0BE9C)
        case .green: Color(hex: 0x9FD6A0)
        case .coral: Color(hex: 0xEE9C92)
        }
    }

    var shade: Color {
        switch self {
        case .blue: Color(hex: 0x7DB8E3)
        case .pink: Color(hex: 0xDE8BA4)
        case .peach: Color(hex: 0xE6A784)
        case .green: Color(hex: 0x86C68C)
        case .coral: Color(hex: 0xE2857B)
        }
    }

    var glow: Color {
        switch self {
        case .blue: Color(hex: 0x8FD3FF)
        case .pink: Color(hex: 0xFFB3CB)
        case .peach: Color(hex: 0xFFC9A3)
        case .green: Color(hex: 0xA9F0B4)
        case .coral: Color(hex: 0xFFAD9F)
        }
    }
}

// MARK: - Cloud shape

/// A soft, slightly lumpy cloud silhouette. Unit coordinates scale to any rect.
nonisolated struct CloudShape: Shape {
    func path(in r: CGRect) -> Path {
        let w = r.width, h = r.height
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * w, y: r.minY + y * h) }
        var p = Path()
        // Base body: a wide rounded blob.
        p.addRoundedRect(in: CGRect(x: r.minX + 0.02 * w, y: r.minY + 0.22 * h, width: 0.96 * w, height: 0.74 * h),
                         cornerSize: CGSize(width: 0.36 * w, height: 0.40 * h), style: .continuous)
        // Top lumps.
        let lumps: [(CGFloat, CGFloat, CGFloat)] = [
            (0.26, 0.30, 0.20), (0.46, 0.20, 0.22), (0.66, 0.24, 0.20), (0.80, 0.38, 0.17), (0.14, 0.44, 0.15),
        ]
        for (x, y, rad) in lumps {
            let c = pt(x, y)
            p.addEllipse(in: CGRect(x: c.x - rad * w, y: c.y - rad * h * 1.15, width: rad * 2 * w, height: rad * 2 * h * 1.15))
        }
        return p
    }
}

/// Happy "^ ^" eyes.
nonisolated struct HappyEye: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.midX, y: r.minY), control: CGPoint(x: r.minX + r.width * 0.22, y: r.minY + r.height * 0.1))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY), control: CGPoint(x: r.maxX - r.width * 0.22, y: r.minY + r.height * 0.1))
        return p
    }
}

struct CloudMascot: View {
    var palette: CloudPalette = .blue
    var width: CGFloat = 160
    var showPaws = false
    var glow = true
    var bob = false

    @State private var blink = false

    var body: some View {
        let h = width * 0.72
        ZStack {
            CloudShape()
                .fill(
                    LinearGradient(colors: [palette.light, palette.body, palette.shade],
                                   startPoint: UnitPoint(x: 0.05, y: 0.3), endPoint: UnitPoint(x: 1, y: 0.8))
                )
                .overlay(
                    CloudShape()
                        .fill(RadialGradient(colors: [.white.opacity(0.35), .clear], center: UnitPoint(x: 0.3, y: 0.35), startRadius: 0, endRadius: width * 0.45))
                )
                .blur(radius: width * 0.004)
                .shadow(color: glow ? palette.glow.opacity(0.75) : .clear, radius: width * 0.09)

            // Eyes
            HStack(spacing: width * 0.12) {
                eye
                eye
            }
            .offset(y: h * 0.10)
            .scaleEffect(y: blink ? 0.2 : 1, anchor: .center)

            if showPaws {
                HStack(spacing: width * 0.38) {
                    paw
                    paw
                }
                .offset(y: h * 0.5)
            }
        }
        .frame(width: width, height: h)
        .modifier(BobModifier(enabled: bob, amplitude: width * 0.025))
        .onAppear {
            guard bob else { return }
            scheduleBlink()
        }
    }

    private var eye: some View {
        HappyEye()
            .stroke(Color.white, style: StrokeStyle(lineWidth: max(2, width * 0.05), lineCap: .round, lineJoin: .round))
            .frame(width: width * 0.15, height: width * 0.06)
    }

    private var paw: some View {
        Ellipse()
            .fill(LinearGradient(colors: [palette.light, palette.body], startPoint: .top, endPoint: .bottom))
            .frame(width: width * 0.16, height: width * 0.09)
            .shadow(color: .black.opacity(0.18), radius: 1, y: 1)
    }

    private func scheduleBlink() {
        DispatchQueue.main.asyncAfter(deadline: .now() + Double.random(in: 2.5...5)) {
            withAnimation(.easeInOut(duration: 0.08)) { blink = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                withAnimation(.easeInOut(duration: 0.1)) { blink = false }
                scheduleBlink()
            }
        }
    }
}

// MARK: - Pointer triangle (the floating cursor and hero mark)

nonisolated struct PointerTriangle: Shape {
    var cornerRadius: CGFloat = 3

    func path(in r: CGRect) -> Path {
        let a = CGPoint(x: r.minX, y: r.minY)
        let b = CGPoint(x: r.maxX, y: r.midY)
        let c = CGPoint(x: r.minX, y: r.maxY)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.midY))
        p.addArc(tangent1End: a, tangent2End: b, radius: cornerRadius)
        p.addArc(tangent1End: b, tangent2End: c, radius: cornerRadius)
        p.addArc(tangent1End: c, tangent2End: a, radius: cornerRadius)
        p.closeSubpath()
        return p
    }
}

/// The big glowing triangle on the welcome screens.
struct HeroTriangle: View {
    var size: CGFloat = 64
    var glowRadius: CGFloat = 70

    var body: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [Theme.heroBlue.opacity(0.55), Theme.heroBlue.opacity(0.0)], center: .center, startRadius: 0, endRadius: glowRadius))
                .frame(width: glowRadius * 2, height: glowRadius * 2)
            PointerTriangle(cornerRadius: size * 0.09)
                .fill(LinearGradient(colors: [Color(hex: 0x3F7CFA), Color(hex: 0x2A62EE)], startPoint: .top, endPoint: .bottom))
                .frame(width: size * 0.9, height: size)
                .offset(x: size * 0.08)
                .shadow(color: Theme.heroBlue.opacity(0.8), radius: size * 0.18)
        }
    }
}

// MARK: - Avatars

struct AgentAvatar: View {
    let agent: Agent
    var size: CGFloat = 44
    var ring = false

    var body: some View {
        ZStack {
            if agent.isSuggestions {
                Circle().fill(LinearGradient(colors: [Color(hex: 0xF69BC7), Color(hex: 0xB689EE), Color(hex: 0x8D8EF0)], startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: "sparkles")
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .white.opacity(0.6), radius: 3)
            } else {
                Circle().fill(agent.background)
                CloudMascot(palette: agent.palette, width: size * 0.74, glow: false)
                    .offset(y: size * 0.02)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay {
            if ring {
                Circle().strokeBorder(Color.white.opacity(0.92), lineWidth: max(2, size * 0.07))
            }
        }
        .shadow(color: ring ? agent.palette.glow.opacity(0.85) : .clear, radius: ring ? size * 0.22 : 0)
    }
}

// MARK: - Logo

/// Brand mark: a little zig-zag wave with a caret.
nonisolated struct BrandLogoShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let w = r.width, h = r.height
        p.move(to: CGPoint(x: r.minX, y: r.minY + h * 0.62))
        p.addLine(to: CGPoint(x: r.minX + w * 0.24, y: r.minY + h * 0.22))
        p.addLine(to: CGPoint(x: r.minX + w * 0.52, y: r.minY + h * 0.82))
        p.addLine(to: CGPoint(x: r.minX + w * 0.70, y: r.minY + h * 0.82))
        p.move(to: CGPoint(x: r.minX + w * 0.66, y: r.minY + h * 0.42))
        p.addLine(to: CGPoint(x: r.minX + w * 0.83, y: r.minY + h * 0.14))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + h * 0.42))
        return p
    }
}

struct BrandLogo: View {
    var size: CGFloat = 22
    var body: some View {
        BrandLogoShape()
            .stroke(Theme.textPrimary, style: StrokeStyle(lineWidth: size * 0.12, lineCap: .round, lineJoin: .round))
            .frame(width: size * 1.3, height: size * 0.8)
    }
}

// MARK: - Puff Pals (original characters for the second style)

struct PuffPal: View {
    var color: Color
    var tuft: Color
    var size: CGFloat = 70

    var body: some View {
        ZStack {
            // Fluffy outline from overlapping circles.
            ForEach(0..<9, id: \.self) { i in
                let angle = Double(i) / 9 * 2 * .pi
                Circle()
                    .fill(tuft)
                    .frame(width: size * 0.36, height: size * 0.36)
                    .offset(x: cos(angle) * size * 0.34, y: sin(angle) * size * 0.34)
            }
            Circle()
                .fill(RadialGradient(colors: [color.opacity(0.85), color], center: UnitPoint(x: 0.35, y: 0.3), startRadius: 0, endRadius: size * 0.5))
                .frame(width: size * 0.78, height: size * 0.78)
            HStack(spacing: size * 0.08) {
                puffEye
                puffEye
            }
            .offset(y: -size * 0.02)
            Capsule()
                .fill(Color(hex: 0x5A2E2E).opacity(0.75))
                .frame(width: size * 0.12, height: size * 0.035)
                .offset(y: size * 0.2)
        }
        .frame(width: size, height: size)
    }

    private var puffEye: some View {
        ZStack {
            Ellipse().fill(.white).frame(width: size * 0.22, height: size * 0.26)
            Circle().fill(Color(hex: 0x1B1B2A)).frame(width: size * 0.14, height: size * 0.14).offset(y: size * 0.02)
            Circle().fill(.white).frame(width: size * 0.05, height: size * 0.05).offset(x: -size * 0.03, y: -size * 0.02)
        }
    }
}


/// Gentle up/down float driven by time, so it never leaks into layout animations.
private struct BobModifier: ViewModifier {
    let enabled: Bool
    let amplitude: CGFloat

    func body(content: Content) -> some View {
        if enabled {
            TimelineView(.animation) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                content.offset(y: -amplitude * CGFloat((sin(t * 2 * .pi / 3.2) + 1) / 2))
            }
        } else {
            content
        }
    }
}
