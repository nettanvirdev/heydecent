import SwiftUI

/// Full-screen, click-through layer: the companion cursor, its speech bubble,
/// the freehand circle stroke, and drawn annotations.
struct CursorOverlayView: View {
    private var cursor: CursorModel { CursorModel.shared }
    private var app: AppState { AppState.shared }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if cursor.stroke.count > 1 {
                InkTrail(points: cursor.stroke, color: app.cursorColor.color)
            }

            ForEach(cursor.annotations) { a in
                AnnotationView(annotation: a, color: a.color ?? app.cursorColor.color, showsNumber: cursor.showsNumbers && a.isStep)
                    .transition(.opacity)
            }

            if let pulse = cursor.clickPulse {
                ClickPulse(color: app.cursorColor.color)
                    .id(pulse.id)
                    .position(pulse.point)
            }

            if !app.hideCursor, app.phase != .onboarding {
                CompanionCursor(mode: cursor.mode, color: app.cursorColor.color, style: app.cursorStyle,
                                scale: app.cursorSize.scale, custom: app.customCursorImage)
                    .position(x: cursor.position.x + 8, y: cursor.position.y + 9)
                    .opacity(cursor.overNotch ? 0 : 1)

                if cursor.bubbleVisible, !cursor.bubble.isEmpty {
                    GeometryReader { g in
                        // Beside the cursor, on a side where it doesn't cover the drawings (or run off screen).
                        let width: CGFloat = 310
                        let drawn = cursor.annotations.filter { if case .spotlight = $0.mark { false } else { true } }
                        let origin = MarkLayout.bubbleOrigin(cursor: cursor.position,
                                                             size: MarkLayout.bubbleSize(cursor.bubble, width: width),
                                                             avoiding: drawn.map(\.mark.bounds) + drawn.compactMap(\.labelRect),
                                                             screen: g.size)
                        let flip = origin.x + width / 2 < cursor.position.x
                        SpeechBubble(text: cursor.bubble)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(width: width, alignment: flip ? .topTrailing : .topLeading)
                            .offset(x: origin.x, y: origin.y)
                            .animation(.easeOut(duration: 0.2), value: origin)
                            .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: flip ? .topTrailing : .topLeading)))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}

struct CompanionCursor: View {
    let mode: CursorMode
    let color: Color
    var style: CursorStyle = .classic
    var scale: CGFloat = 1
    var custom: NSImage?

    var body: some View {
        ZStack {
            switch mode {
            case .pointer:
                CursorGlyph(style: style, color: color, scale: scale, custom: custom)
                    .transition(.scale.combined(with: .opacity))
            // The wave stays on while the brain thinks, until the reply starts.
            case .listening, .thinking:
                TimelineView(.animation) { context in
                    let t = context.date.timeIntervalSinceReferenceDate
                    HStack(spacing: 2) {
                        ForEach(0..<4, id: \.self) { i in
                            Capsule().fill(color)
                                .frame(width: 3, height: 5 + 9 * CGFloat((sin(t * 9 + Double(i) * 1.3) + 1) / 2))
                        }
                    }
                    .frame(height: 16)
                    .shadow(color: color.opacity(0.7), radius: 4)
                }
                .scaleEffect(scale)
                .transition(.scale.combined(with: .opacity))
            }
        }
        .frame(width: 22, height: 22)
        .animation(.spring(response: 0.25, dampingFraction: 0.75), value: mode)
    }
}

struct SpeechBubble: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(hex: 0x4F86F7)))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
            .shadow(color: Color(hex: 0x4F86F7).opacity(0.55), radius: 9)
    }
}

nonisolated struct FreehandStroke: Shape {
    var points: [CGPoint]
    func path(in rect: CGRect) -> Path {
        var p = Path()
        guard let first = points.first else { return p }
        p.move(to: first)
        for i in 1..<points.count {
            let mid = CGPoint(x: (points[i - 1].x + points[i].x) / 2, y: (points[i - 1].y + points[i].y) / 2)
            p.addQuadCurve(to: mid, control: points[i - 1])
        }
        if let last = points.last { p.addLine(to: last) }
        return p
    }
}

/// Hand-drawn wobbly ellipse that overshoots its start, like a quick pen loop.
nonisolated struct WobblyEllipse: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let steps = 90
        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let angle = -.pi * 0.85 + t * 2.12 * .pi
            let wobble = 1 + 0.045 * sin(t * 11) + 0.03 * t
            let pt = CGPoint(x: r.midX + cos(angle) * r.width / 2 * wobble, y: r.midY + sin(angle) * r.height / 2 * wobble)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        return p
    }
}

private struct AnnotationView: View {
    let annotation: Annotation
    let color: Color
    let showsNumber: Bool

    private var stroke: StrokeStyle { StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round) }

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .topLeading) {
                shape(screen: g.size)
                label(at: labelPosition(screen: g.size), screen: g.size)
            }
        }
    }

    @ViewBuilder
    private func shape(screen: CGSize) -> some View {
        let progress = annotation.progress
        switch annotation.mark {
        case .circle(let c, let r):
            // Just the loop: the label pill names it (a flourish arrow here pointed at nothing once
            // labels started moving out of each other's way).
            WobblyEllipse()
                .trim(from: 0, to: progress)
                .stroke(color, style: stroke)
                .shadow(color: color.opacity(0.7), radius: 5)
                .frame(width: r.width * 2 + 16, height: r.height * 2 + 16)
                .position(x: c.x, y: c.y)
        case .box(let rect):
            let box = rect.insetBy(dx: -8, dy: -8)
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(color.opacity(0.10 * progress))
                .frame(width: box.width, height: box.height)
                .position(x: box.midX, y: box.midY)
            WobblyRect()
                .trim(from: 0, to: progress)
                .stroke(color, style: stroke)
                .shadow(color: color.opacity(0.7), radius: 5)
                .frame(width: box.width, height: box.height)
                .position(x: box.midX, y: box.midY)
        case .underline(let from, let to):
            ScreenPath { p in
                let length = max(1, to.x - from.x)
                let waves = max(2, Int(length / 46))
                p.move(to: from)
                for i in 1...waves {
                    let x0 = from.x + length * CGFloat(i - 1) / CGFloat(waves)
                    let x1 = from.x + length * CGFloat(i) / CGFloat(waves)
                    let y = from.y + (to.y - from.y) * CGFloat(i) / CGFloat(waves)
                    p.addQuadCurve(to: CGPoint(x: x1, y: y), control: CGPoint(x: (x0 + x1) / 2, y: y + (i.isMultiple(of: 2) ? -2.5 : 2.5)))
                }
            }
            .trim(from: 0, to: progress)
            .stroke(color, style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
            .shadow(color: color.opacity(0.7), radius: 5)
        case .arrow(let from, let to):
            ScreenPath { p in CurvedArrow.add(to: &p, from: from, to: to) }
                .trim(from: 0, to: progress)
                .stroke(color, style: stroke)
                .shadow(color: color.opacity(0.7), radius: 5)
        case .highlight(let rect):
            // A marker swipe, left to right.
            let band = rect.insetBy(dx: -4, dy: -2)
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(color.opacity(0.32))
                .frame(width: band.width * progress, height: band.height)
                .position(x: band.minX + band.width * progress / 2, y: band.midY)
        case .cross(let c, let size):
            ScreenPath { p in
                let h = size / 2
                p.move(to: CGPoint(x: c.x - h, y: c.y - h)); p.addLine(to: CGPoint(x: c.x + h, y: c.y + h))
                p.move(to: CGPoint(x: c.x + h, y: c.y - h)); p.addLine(to: CGPoint(x: c.x - h, y: c.y + h))
            }
            .trim(from: 0, to: progress)
            .stroke(color, style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
            .shadow(color: color.opacity(0.7), radius: 5)
        case .check(let c, let size):
            ScreenPath { p in
                let h = size / 2
                p.move(to: CGPoint(x: c.x - h, y: c.y))
                p.addLine(to: CGPoint(x: c.x - h * 0.25, y: c.y + h * 0.7))
                p.addLine(to: CGPoint(x: c.x + h, y: c.y - h * 0.8))
            }
            .trim(from: 0, to: progress)
            .stroke(color, style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round))
            .shadow(color: color.opacity(0.7), radius: 5)
        case .tap(let p):
            TapRipple(color: color)
                .opacity(progress)
                .position(x: p.x, y: p.y)
        case .spotlight(let rect):
            let hole = rect.insetBy(dx: -10, dy: -10)
            ScreenPath { p in
                p.addRect(CGRect(x: -50, y: -50, width: 10_000, height: 10_000))
                p.addRoundedRect(in: hole, cornerSize: CGSize(width: 14, height: 14), style: .continuous)
            }
            .fill(Color.black.opacity(0.5 * progress), style: FillStyle(eoFill: true))
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(color.opacity(0.9 * progress), lineWidth: 2)
                .frame(width: hole.width, height: hole.height)
                .position(x: hole.midX, y: hole.midY)
        case .note:
            EmptyView()
        case .path(let points):
            ScreenPath { p in SmoothPath.add(to: &p, points) }
                .trim(from: 0, to: progress)
                .stroke(color, style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
                .shadow(color: color.opacity(0.7), radius: 5)
        }
    }

    /// Center of the label pill, kept on screen.
    private func labelPosition(screen: CGSize) -> CGPoint {
        if let placed = annotation.labelCenter { return placed }
        let p: CGPoint
        switch annotation.mark {
        case .circle(let c, let r): p = CGPoint(x: c.x, y: c.y - r.height - 30)
        case .box(let rect): p = CGPoint(x: rect.minX + labelHalfWidth, y: rect.minY - 28)
        case .underline(let from, let to): p = CGPoint(x: (from.x + to.x) / 2, y: max(from.y, to.y) + 26)
        case .arrow(let from, let to):
            // At the tail, pushed away from the arrow's direction.
            let dx = from.x - to.x, dy = from.y - to.y
            let len = max(1, hypot(dx, dy))
            p = CGPoint(x: from.x + dx / len * (labelHalfWidth + 6), y: from.y + dy / len * 22)
        case .highlight(let rect): p = CGPoint(x: rect.minX + labelHalfWidth, y: rect.minY - 24)
        case .spotlight(let rect): p = CGPoint(x: rect.minX + labelHalfWidth, y: rect.minY - 36)
        case .cross(let c, let size), .check(let c, let size): p = CGPoint(x: c.x, y: c.y - size / 2 - 26)
        case .tap(let pt): p = CGPoint(x: pt.x, y: pt.y - 40)
        case .note(let pt): p = pt
        case .path(let points):
            let first = points.first ?? .zero
            p = CGPoint(x: first.x, y: first.y - 26)
        }
        return CGPoint(x: min(max(p.x, labelHalfWidth + 8), screen.width - labelHalfWidth - 8),
                       y: min(max(p.y, 22), screen.height - 22))
    }

    /// The pill matches the mark: the default blue for the cursor color, else the mark's color, deepened for white text.
    private var pillColor: Color {
        annotation.color.map { $0.mix(with: .black, by: 0.18) } ?? Color(hex: 0x4F86F7)
    }

    private var labelHalfWidth: CGFloat {
        CGFloat(annotation.label.count) * 4.2 + 14 + (showsNumber ? 13 : 0)
    }

    @ViewBuilder
    private func label(at point: CGPoint, screen: CGSize) -> some View {
        if case .note = annotation.mark {
            NoteCard(text: annotation.label, color: color, shown: annotation.progress > 0.3, anchor: point, screen: screen)
        } else if !annotation.label.isEmpty || showsNumber {
            pill(at: point)
        }
    }

    private func pill(at point: CGPoint) -> some View {
        let shown = annotation.progress > 0.5
        return HStack(spacing: 7) {
            if showsNumber {
                Text("\(annotation.number)")
                    .font(.system(size: 11.5, weight: .heavy))
                    .foregroundStyle(pillColor)
                    .frame(width: 19, height: 19)
                    .background(Circle().fill(.white))
            }
            if !annotation.label.isEmpty {
                Text(annotation.label)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .padding(.leading, showsNumber ? 5 : 12)
        .padding(.trailing, 12)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(pillColor))
        .shadow(color: color.opacity(0.6), radius: 8)
        .scaleEffect(shown ? 1 : 0.6)
        .opacity(shown ? 1 : 0)
        .fixedSize()
        .position(x: point.x, y: point.y)
        .animation(.spring(response: 0.35, dampingFraction: 0.7), value: shown)
    }
}

/// A path in overlay coordinates (ignores the layout rect), so it can be trimmed like a shape.
nonisolated struct ScreenPath: Shape {
    let build: @Sendable (inout Path) -> Void
    init(_ build: @escaping @Sendable (inout Path) -> Void) { self.build = build }
    func path(in r: CGRect) -> Path {
        var p = Path()
        build(&p)
        return p
    }
}

/// A slightly hand-drawn rounded rectangle, starting at the top-left and overshooting a touch.
nonisolated struct WobblyRect: Shape {
    func path(in r: CGRect) -> Path {
        let c = min(14, min(r.width, r.height) / 3)
        var p = Path()
        p.move(to: CGPoint(x: r.minX + c, y: r.minY + 1))
        p.addQuadCurve(to: CGPoint(x: r.maxX - c, y: r.minY), control: CGPoint(x: r.midX, y: r.minY - 2))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY + c), control: CGPoint(x: r.maxX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.maxX + 1, y: r.maxY - c), control: CGPoint(x: r.maxX + 2, y: r.midY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - c, y: r.maxY), control: CGPoint(x: r.maxX, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.minX + c, y: r.maxY + 1), control: CGPoint(x: r.midX, y: r.maxY + 2))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.maxY - c), control: CGPoint(x: r.minX, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.minX - 1, y: r.minY + c), control: CGPoint(x: r.minX - 2, y: r.midY))
        p.addQuadCurve(to: CGPoint(x: r.minX + c + 6, y: r.minY - 1), control: CGPoint(x: r.minX, y: r.minY))
        return p
    }
}

/// A sticky note: a short sentence on a card, pinned with a small dot.
private struct NoteCard: View {
    let text: String
    let color: Color
    let shown: Bool
    let anchor: CGPoint
    let screen: CGSize

    var body: some View {
        let width: CGFloat = 220
        // Hang to the right of the pin, or to the left near the edge; keep it on screen.
        let flip = anchor.x + width + 24 > screen.width
        let x = flip ? anchor.x - width / 2 - 14 : anchor.x + width / 2 + 14
        let y = min(max(anchor.y + 10, 40), screen.height - 60)
        ZStack {
            Circle().fill(color).frame(width: 9, height: 9)
                .shadow(color: color.opacity(0.8), radius: 4)
                .position(x: anchor.x, y: anchor.y)
            Text(text)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(hex: 0x16141C))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(width: width, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(hex: 0xFFF6C9)))
                .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                .scaleEffect(shown ? 1 : 0.7, anchor: flip ? .trailing : .leading)
                .opacity(shown ? 1 : 0)
                .position(x: x, y: y)
                .animation(.spring(response: 0.35, dampingFraction: 0.75), value: shown)
        }
    }
}

/// Decent clicked here: one ring that grows and fades.
private struct ClickPulse: View {
    let color: Color
    @State private var grown = false

    var body: some View {
        ZStack {
            Circle().stroke(color, lineWidth: 3)
                .frame(width: grown ? 54 : 12, height: grown ? 54 : 12)
                .opacity(grown ? 0 : 1)
            Circle().fill(color).frame(width: 10, height: 10)
                .opacity(grown ? 0 : 0.9)
        }
        .shadow(color: color.opacity(0.8), radius: 6)
        .onAppear { withAnimation(.easeOut(duration: 0.6)) { grown = true } }
    }
}

/// "Click here": a dot with rings rippling out.
private struct TapRipple: View {
    let color: Color

    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            ZStack {
                ForEach(0..<2, id: \.self) { i in
                    let phase = (t / 1.4 + Double(i) * 0.5).truncatingRemainder(dividingBy: 1)
                    Circle()
                        .stroke(color, lineWidth: 2.5)
                        .frame(width: 14 + 46 * phase, height: 14 + 46 * phase)
                        .opacity(1 - phase)
                }
                Circle().fill(color).frame(width: 14, height: 14)
                    .shadow(color: color.opacity(0.8), radius: 6)
            }
            .frame(width: 70, height: 70)
        }
    }
}

/// A smooth line through points (Catmull-Rom), open-ended.
enum SmoothPath {
    static func add(to p: inout Path, _ pts: [CGPoint]) {
        guard let first = pts.first else { return }
        p.move(to: first)
        guard pts.count > 2 else {
            pts.dropFirst().forEach { p.addLine(to: $0) }
            return
        }
        for i in 0..<(pts.count - 1) {
            let p0 = pts[max(0, i - 1)], p1 = pts[i], p2 = pts[i + 1], p3 = pts[min(pts.count - 1, i + 2)]
            p.addCurve(to: p2,
                       control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
                       control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6))
        }
    }
}

/// A gently curved arrow with an open head.
enum CurvedArrow {
    static func add(to p: inout Path, from: CGPoint, to: CGPoint) {
        let dx = to.x - from.x, dy = to.y - from.y
        let len = max(1, hypot(dx, dy))
        // Bow the shaft sideways by ~12% of its length.
        let bow = CGPoint(x: (from.x + to.x) / 2 - dy / len * len * 0.12, y: (from.y + to.y) / 2 + dx / len * len * 0.12)
        p.move(to: from)
        p.addQuadCurve(to: to, control: bow)
        // Head along the curve's final direction.
        let ex = to.x - bow.x, ey = to.y - bow.y
        let el = max(1, hypot(ex, ey))
        let ux = ex / el, uy = ey / el
        let head: CGFloat = min(16, len * 0.3)
        for side: CGFloat in [-1, 1] {
            p.move(to: to)
            p.addLine(to: CGPoint(x: to.x - ux * head - uy * head * 0.6 * side, y: to.y - uy * head + ux * head * 0.6 * side))
        }
    }
}

/// Smooth ink: one continuous tapered ribbon (no per-segment caps, so no beading).
/// Newest part is full width at the pointer; it thins to nothing as it ages out.
private struct InkTrail: View {
    let points: [InkPoint]
    let color: Color

    var body: some View {
        TimelineView(.animation) { context in
            let now = ProcessInfo.processInfo.systemUptime
            let _ = context.date
            Canvas { ctx, _ in
                let samples = InkTrail.smooth(points, now: now)
                guard samples.count > 1 else { return }
                // Soft glow underneath.
                ctx.drawLayer { glow in
                    glow.addFilter(.blur(radius: 4))
                    glow.fill(InkTrail.ribbon(samples, halfWidth: 4.5), with: .color(color.opacity(0.4)))
                }
                // Crisp core.
                ctx.fill(InkTrail.ribbon(samples, halfWidth: 1.7), with: .color(color))
            }
        }
        .allowsHitTesting(false)
    }

    /// Catmull-Rom smoothing; returns points with their remaining life (1 = new, 0 = expired).
    static func smooth(_ pts: [InkPoint], now: TimeInterval) -> [(p: CGPoint, life: CGFloat)] {
        let live = pts.filter { now - $0.time < CursorModel.inkLifetime }
        guard live.count > 1 else { return [] }
        func life(_ t: TimeInterval) -> CGFloat { CGFloat(max(0, 1 - (now - t) / CursorModel.inkLifetime)) }
        var out: [(CGPoint, CGFloat)] = []
        let n = live.count
        for i in 0..<(n - 1) {
            let p0 = live[max(0, i - 1)].point, p1 = live[i].point, p2 = live[i + 1].point, p3 = live[min(n - 1, i + 2)].point
            let l1 = life(live[i].time), l2 = life(live[i + 1].time)
            let steps = 4
            for s in 0..<steps {
                let t = CGFloat(s) / CGFloat(steps)
                let t2 = t * t, t3 = t2 * t
                let x = 0.5 * ((2 * p1.x) + (-p0.x + p2.x) * t + (2 * p0.x - 5 * p1.x + 4 * p2.x - p3.x) * t2 + (-p0.x + 3 * p1.x - 3 * p2.x + p3.x) * t3)
                let y = 0.5 * ((2 * p1.y) + (-p0.y + p2.y) * t + (2 * p0.y - 5 * p1.y + 4 * p2.y - p3.y) * t2 + (-p0.y + 3 * p1.y - 3 * p2.y + p3.y) * t3)
                out.append((CGPoint(x: x, y: y), l1 + (l2 - l1) * t))
            }
        }
        out.append((live[n - 1].point, life(live[n - 1].time)))
        return out
    }

    /// Filled outline of a stroke whose width follows each sample's life, with a round head.
    static func ribbon(_ s: [(p: CGPoint, life: CGFloat)], halfWidth: CGFloat) -> Path {
        var left: [CGPoint] = [], right: [CGPoint] = []
        for i in s.indices {
            let prev = s[max(0, i - 1)].p, next = s[min(s.count - 1, i + 1)].p
            var dx = next.x - prev.x, dy = next.y - prev.y
            let len = max(hypot(dx, dy), 0.0001)
            dx /= len; dy /= len
            let w = halfWidth * (0.15 + 0.85 * s[i].life)
            left.append(CGPoint(x: s[i].p.x - dy * w, y: s[i].p.y + dx * w))
            right.append(CGPoint(x: s[i].p.x + dy * w, y: s[i].p.y - dx * w))
        }
        var path = Path()
        path.move(to: left[0])
        for pt in left.dropFirst() { path.addLine(to: pt) }
        for pt in right.reversed() { path.addLine(to: pt) }
        path.closeSubpath()
        if let head = s.last {
            let r = halfWidth * (0.15 + 0.85 * head.life)
            path.addEllipse(in: CGRect(x: head.p.x - r, y: head.p.y - r, width: r * 2, height: r * 2))
        }
        return path
    }
}
