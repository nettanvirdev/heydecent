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
/// The HeyDecent bird as a one-color mark (white by default), with the eye cut out.
struct BrandLogo: View {
    var size: CGFloat = 22
    var color: Color = .white

    var body: some View {
        ZStack {
            BirdMarkShape().fill(color)
            BirdEyeShape().fill(Color.black).blendMode(.destinationOut)
        }
        .compositingGroup()
        .frame(width: size * BirdMarkShape.aspect, height: size)
    }
}

/// The bird from the app icon (drawn in its 256-px source space), as one silhouette:
/// crown tufts, round body and beak. See apps/docs/assets/render-bird-icon.swift.
nonisolated struct BirdMarkShape: Shape {
    /// Bounds of the bird in the source space.
    static let bounds = CGRect(x: 35.9, y: 5.6, width: 210.1, height: 226)
    static var aspect: CGFloat { bounds.width / bounds.height }

    func path(in r: CGRect) -> Path {
        var p = Path()
        p.addPath(Self.smooth(Self.tuftLeft))
        p.addPath(Self.smooth(Self.tuftRight))
        p.addEllipse(in: CGRect(x: 123.5 - 87.6, y: 144 - 87.6, width: 175.2, height: 175.2))
        p.addPath(Self.smooth(Self.beak))
        return p.applying(Self.fit(r))
    }

    static func fit(_ r: CGRect) -> CGAffineTransform {
        let k = min(r.width / bounds.width, r.height / bounds.height)
        let dx = r.midX - bounds.midX * k, dy = r.midY - bounds.midY * k
        return CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: dx, ty: dy)
    }

    /// Smooth closed path through points (Catmull-Rom → cubic Béziers).
    static func smooth(_ pts: [CGPoint]) -> Path {
        var p = Path()
        let n = pts.count
        p.move(to: pts[0])
        for i in 0..<n {
            let p0 = pts[(i - 1 + n) % n], p1 = pts[i], p2 = pts[(i + 1) % n], p3 = pts[(i + 2) % n]
            p.addCurve(to: p2,
                       control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
                       control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6))
        }
        p.closeSubpath()
        return p
    }

    static let tuftLeft: [CGPoint] = [
        CGPoint(x: 130.6, y: 5.6), CGPoint(x: 122.6, y: 8.4), CGPoint(x: 113.9, y: 12.5), CGPoint(x: 106.8, y: 18.5),
        CGPoint(x: 101.3, y: 26.5), CGPoint(x: 98.4, y: 34.5), CGPoint(x: 97.6, y: 42.5), CGPoint(x: 98.2, y: 50.5),
        CGPoint(x: 100.4, y: 58.5), CGPoint(x: 104, y: 72), CGPoint(x: 116, y: 80), CGPoint(x: 127.4, y: 70),
        CGPoint(x: 127.2, y: 50), CGPoint(x: 126.3, y: 36), CGPoint(x: 126.7, y: 24), CGPoint(x: 128.3, y: 13),
    ]
    static let tuftRight: [CGPoint] = [
        CGPoint(x: 177.3, y: 25.4), CGPoint(x: 172.3, y: 28.5), CGPoint(x: 167.2, y: 32.5), CGPoint(x: 161.2, y: 38.5),
        CGPoint(x: 157.1, y: 44.5), CGPoint(x: 154.1, y: 50.5), CGPoint(x: 151.7, y: 56.5), CGPoint(x: 149, y: 76),
        CGPoint(x: 137, y: 78), CGPoint(x: 131.2, y: 58), CGPoint(x: 131.5, y: 48.5), CGPoint(x: 134.7, y: 42.5),
        CGPoint(x: 139.6, y: 36.5), CGPoint(x: 144.6, y: 32.5), CGPoint(x: 150.9, y: 28.5), CGPoint(x: 158, y: 25.6),
        CGPoint(x: 167.5, y: 23.6),
    ]
    static let beak: [CGPoint] = [
        CGPoint(x: 203.5, y: 136.6), CGPoint(x: 214, y: 137.3), CGPoint(x: 222.1, y: 138.5), CGPoint(x: 229.1, y: 140.5),
        CGPoint(x: 235.0, y: 142.5), CGPoint(x: 239.0, y: 144.5), CGPoint(x: 242.1, y: 146.5), CGPoint(x: 244.6, y: 148.6),
        CGPoint(x: 246.0, y: 151.5), CGPoint(x: 245.4, y: 154.6), CGPoint(x: 243.4, y: 156.6), CGPoint(x: 240.3, y: 158.5),
        CGPoint(x: 237.1, y: 160.5), CGPoint(x: 232.1, y: 162.5), CGPoint(x: 226.1, y: 164.5), CGPoint(x: 217.1, y: 166.3),
        CGPoint(x: 204.5, y: 167.2), CGPoint(x: 203.8, y: 162.5), CGPoint(x: 206.4, y: 156.5), CGPoint(x: 207.2, y: 151.5),
        CGPoint(x: 206.4, y: 145.5), CGPoint(x: 204.6, y: 140.5),
    ]
}

/// The bird's eye, cut out of the mark.
nonisolated struct BirdEyeShape: Shape {
    func path(in r: CGRect) -> Path {
        Path(ellipseIn: CGRect(x: 163.8 - 18.3, y: 124.1 - 18.3, width: 36.6, height: 36.6))
            .applying(BirdMarkShape.fit(r))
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
