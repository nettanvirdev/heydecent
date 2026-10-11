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

            if let a = cursor.annotation {
                AnnotationView(annotation: a, color: app.cursorColor.color)
                    .transition(.opacity)
            }

            if !app.hideCursor, app.phase != .onboarding {
                CompanionCursor(mode: cursor.mode, color: app.cursorColor.color)
                    .position(x: cursor.position.x + 8, y: cursor.position.y + 9)

                if let question = cursor.thinkingAbout, !cursor.bubbleVisible {
                    GeometryReader { g in
                        let width: CGFloat = 260
                        let flip = cursor.position.x + 10 + width > g.size.width - 8
                        ThinkingBubble(question: question)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(width: width, alignment: flip ? .topTrailing : .topLeading)
                            .offset(x: flip ? max(8, cursor.position.x - width + 4) : cursor.position.x + 10,
                                    y: min(cursor.position.y + 24, g.size.height - 90))
                            .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: flip ? .topTrailing : .topLeading)))
                    }
                }

                if cursor.bubbleVisible, !cursor.bubble.isEmpty {
                    GeometryReader { g in
                        // Near the right edge the bubble hangs to the left of the cursor instead of running off screen.
                        let width: CGFloat = 310
                        let flip = cursor.position.x + 10 + width > g.size.width - 8
                        let y = min(cursor.position.y + 24, g.size.height - 120)
                        SpeechBubble(text: cursor.bubble)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(width: width, alignment: flip ? .topTrailing : .topLeading)
                            .offset(x: flip ? max(8, cursor.position.x - width + 4) : cursor.position.x + 10, y: y)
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

    var body: some View {
        ZStack {
            switch mode {
            case .pointer:
                PointerTriangle(cornerRadius: 2.5)
                    .fill(color)
                    .frame(width: 14, height: 16)
                    .shadow(color: color.opacity(0.75), radius: 5)
                    .transition(.scale.combined(with: .opacity))
            case .listening:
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
                .transition(.scale.combined(with: .opacity))
            case .thinking:
                TimelineView(.animation) { context in
                    let t = context.date.timeIntervalSinceReferenceDate
                    Circle()
                        .trim(from: 0, to: 0.72)
                        .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .frame(width: 13, height: 13)
                        .rotationEffect(.radians(t * 7))
                        .shadow(color: color.opacity(0.7), radius: 4)
                }
                .transition(.scale.combined(with: .opacity))
            }
        }
        .frame(width: 22, height: 22)
        .animation(.spring(response: 0.25, dampingFraction: 0.75), value: mode)
    }
}

/// What the user asked, shown with animated dots while the brain thinks.
struct ThinkingBubble: View {
    let question: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(question)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.78))
                .lineLimit(2)
                .truncationMode(.tail)
            TimelineView(.animation) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                HStack(spacing: 4) {
                    ForEach(0..<3, id: \.self) { i in
                        Circle()
                            .fill(.white)
                            .frame(width: 5, height: 5)
                            .opacity(0.35 + 0.65 * max(0, sin(t * 6 - Double(i) * 0.9)))
                    }
                }
            }
            .frame(height: 6)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(hex: 0x2F4E8F).opacity(0.92)))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
        .shadow(color: Color(hex: 0x4F86F7).opacity(0.4), radius: 8)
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

nonisolated struct ArrowStroke: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let start = CGPoint(x: r.maxX, y: r.minY)
        let end = CGPoint(x: r.minX, y: r.maxY)
        p.move(to: start)
        p.addQuadCurve(to: end, control: CGPoint(x: r.midX + r.width * 0.15, y: r.midY + r.height * 0.25))
        // Arrow head
        p.move(to: CGPoint(x: end.x + 13, y: end.y - 1))
        p.addLine(to: end)
        p.addLine(to: CGPoint(x: end.x + 3, y: end.y - 13))
        return p
    }
}

private struct AnnotationView: View {
    let annotation: Annotation
    let color: Color

    var body: some View {
        GeometryReader { g in
            content(screen: g.size)
        }
    }

    private func content(screen: CGSize) -> some View {
        let c = annotation.center
        let r = annotation.radius
        // Mirror the arrow to the left when there's no room on the right; keep the label on screen.
        let flip = c.x + r.width + 110 > screen.width
        let labelHalf = CGFloat(annotation.label.count) * 4.2 + 14
        let labelX = min(max(c.x, labelHalf + 8), screen.width - labelHalf - 8)
        let labelY = max(c.y - r.height - 30, 14 + 8)
        return ZStack(alignment: .topLeading) {
            WobblyEllipse()
                .trim(from: 0, to: annotation.progress)
                .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                .shadow(color: color.opacity(0.7), radius: 5)
                .frame(width: r.width * 2 + 16, height: r.height * 2 + 16)
                .position(x: c.x, y: c.y)

            ArrowStroke()
                .trim(from: 0, to: max(0, annotation.progress * 1.6 - 0.6))
                .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                .shadow(color: color.opacity(0.7), radius: 5)
                .frame(width: 70, height: 34)
                .scaleEffect(x: flip ? -1 : 1, y: 1)
                .position(x: flip ? c.x - r.width - 48 : c.x + r.width + 48, y: c.y - r.height - 6)

            Text(annotation.label)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color(hex: 0x4F86F7)))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.white.opacity(0.35), lineWidth: 1))
                .shadow(color: color.opacity(0.6), radius: 8)
                .scaleEffect(annotation.progress > 0.5 ? 1 : 0.6)
                .opacity(annotation.progress > 0.5 ? 1 : 0)
                .fixedSize()
                .position(x: labelX, y: labelY)
                .animation(.spring(response: 0.35, dampingFraction: 0.7), value: annotation.progress > 0.5)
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
