import AppKit
import SwiftUI

enum CursorMode: Equatable {
    case pointer, listening, thinking
}

/// What the companion can draw on screen (overlay points, top-left origin).
enum Mark: Equatable {
    /// A hand-drawn loop around one thing.
    case circle(center: CGPoint, radius: CGSize)
    /// A rounded box around a region: a panel, a row of buttons, a paragraph.
    case box(CGRect)
    /// A hand-drawn line under a word or a line of text.
    case underline(from: CGPoint, to: CGPoint)
    /// An arrow from one place to another ("drag this here").
    case arrow(from: CGPoint, to: CGPoint)
    /// A see-through marker over text.
    case highlight(CGRect)
    /// An ✗ over something ("not this one").
    case cross(center: CGPoint, size: CGFloat)
    /// A ✓ beside something ("this one").
    case check(center: CGPoint, size: CGFloat)
    /// A pulsing ripple where to click.
    case tap(CGPoint)
    /// Dims everything except a region.
    case spotlight(CGRect)
    /// A sticky note with a short sentence (the label), pinned at a point.
    case note(CGPoint)
    /// A freehand line through points: a route, an outline, a gesture.
    case path([CGPoint])

    /// Where the companion hovers while drawing it.
    func perch(screenWidth: CGFloat) -> CGPoint {
        switch self {
        case .circle(let c, let r):
            let flip = c.x + r.width + 110 > screenWidth
            return CGPoint(x: flip ? c.x - r.width - 40 : c.x + r.width + 18, y: c.y + 6)
        case .box(let rect):
            let flip = rect.maxX + 110 > screenWidth
            return CGPoint(x: flip ? rect.minX - 30 : rect.maxX + 14, y: rect.midY)
        case .underline(_, let to):
            return CGPoint(x: to.x + 8, y: to.y + 4)
        case .arrow(_, let to):
            return CGPoint(x: to.x + 6, y: to.y + 4)
        case .highlight(let rect), .spotlight(let rect):
            let flip = rect.maxX + 110 > screenWidth
            return CGPoint(x: flip ? rect.minX - 30 : rect.maxX + 12, y: rect.maxY)
        case .cross(let c, let size), .check(let c, let size):
            return CGPoint(x: c.x + size / 2 + 12, y: c.y + size / 2)
        case .tap(let p), .note(let p):
            return CGPoint(x: p.x + 18, y: p.y + 16)
        case .path(let points):
            let end = points.last ?? .zero
            return CGPoint(x: end.x + 8, y: end.y + 6)
        }
    }
}

/// One drawn mark with its label pill. `number` shows when an answer draws several.
struct Annotation: Equatable, Identifiable {
    let id: Int
    var mark: Mark
    var label: String
    var number: Int
    /// Overrides the cursor color for this mark.
    var color: Color?
    /// Where the label pill sits, chosen to stay clear of other marks.
    var labelCenter: CGPoint?
    /// Screen space the label takes, for laying out later labels.
    var labelRect: CGRect? {
        guard let c = labelCenter, !label.isEmpty || isStep else { return nil }
        let size = MarkLayout.labelSize(label, numbered: isStep)
        return CGRect(x: c.x - size.width / 2, y: c.y - size.height / 2, width: size.width, height: size.height)
    }
    var progress: CGFloat = 0

    /// Spotlights and notes frame the steps rather than being one, so they get no number.
    var isStep: Bool {
        switch mark {
        case .spotlight, .note: false
        default: true
        }
    }
}

/// State for the floating companion cursor. Coordinates are local to the overlay
/// panel (top-left origin, points). Kept separate from AppState because it changes at 60 Hz.
@Observable
final class CursorModel {
    static let shared = CursorModel()

    var position = CGPoint(x: -100, y: -100)
    var mode: CursorMode = .pointer
    /// The pointer is over an open notch panel; the companion steps aside.
    var overNotch = false
    var bubble = ""
    var bubbleVisible = false
    var flightTarget: CGPoint?
    /// Freehand ink trail: each point remembers when it was drawn so it can fade out.
    var stroke: [InkPoint] = []
    /// How long a piece of the trail stays visible.
    static let inkLifetime: TimeInterval = 0.6
    /// Marks on screen for the current answer, in the order they were drawn.
    var annotations: [Annotation] = []
    var showsNumbers: Bool { numberedCount > 1 }
    private var numberedCount: Int { annotations.filter(\.isStep).count }

    /// Offset of the companion from the system pointer.
    let followOffset = CGPoint(x: 26, y: 24)

    private var recordingStroke = false
    private var strokeLength: CGFloat = 0
    /// Every point drawn while the talk keys are held (the visible ink fades, this doesn't).
    private var drawnPath: [CGPoint] = []
    /// After drawing, the cursor glides back to the pointer a little slower than it normally follows.
    private var returning = false
    private var drawnAt: TimeInterval = 0
    private var lastMouse = CGPoint.zero
    private var annotationGeneration = 0
    private var sayGeneration = 0

    // MARK: Following

    func update(mouse local: CGPoint) {
        lastMouse = local
        let target = flightTarget ?? CGPoint(x: local.x + followOffset.x, y: local.y + followOffset.y)
        if position.x < -50 {
            position = target
            return
        }
        let k: CGFloat = flightTarget != nil ? 0.12 : returning ? 0.09 : 0.22
        let dx = target.x - position.x, dy = target.y - position.y
        if returning, hypot(dx, dy) < 3 { returning = false }
        // Skip the write (and the redraw it triggers) once the cursor has caught up.
        if abs(dx) > 0.05 || abs(dy) > 0.05 {
            position = CGPoint(x: position.x + dx * k, y: position.y + dy * k)
        }
        let now = ProcessInfo.processInfo.systemUptime
        if recordingStroke {
            if let last = stroke.last {
                let d = hypot(local.x - last.point.x, local.y - last.point.y)
                if d > 2 {
                    stroke.append(InkPoint(point: local, time: now))
                    drawnPath.append(local)
                    strokeLength += d
                }
            } else {
                stroke.append(InkPoint(point: local, time: now))
                drawnPath.append(local)
            }
        }
        // The trail fades behind the pointer; drop expired points.
        if let first = stroke.first, now - first.time > Self.inkLifetime {
            stroke.removeAll { now - $0.time > Self.inkLifetime }
        }
    }

    // MARK: Speech bubble

    /// Streams the text word by word. Returns how long streaming takes.
    @discardableResult
    func say(_ text: String, hold: Double = 3) -> Double {
        sayGeneration += 1
        let gen = sayGeneration
        let words = text.split(separator: " ").map(String.init)
        bubble = ""
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { bubbleVisible = true }
        let step = 0.11
        for (i, _) in words.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * step) { [self] in
                guard gen == sayGeneration else { return }
                bubble = words[0...i].joined(separator: " ")
            }
        }
        let duration = Double(words.count) * step
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + hold) { [self] in
            guard gen == sayGeneration else { return }
            withAnimation(.easeOut(duration: 0.3)) { bubbleVisible = false }
        }
        return duration
    }

    // MARK: Streaming reply bubble

    /// Shows (or updates) the bubble with a reply that's still being spoken.
    func showReply(_ text: String) {
        sayGeneration += 1
        if bubble != text { bubble = text }
        if !bubbleVisible {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { bubbleVisible = true }
        }
    }

    /// Hides the bubble after `hold` seconds unless something new is shown first.
    func hideReply(after hold: Double) {
        let gen = sayGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + hold) { [self] in
            guard gen == sayGeneration else { return }
            withAnimation(.easeOut(duration: 0.3)) { bubbleVisible = false }
        }
    }

    func hideBubble() {
        sayGeneration += 1
        guard bubbleVisible else { return }
        withAnimation(.easeOut(duration: 0.2)) { bubbleVisible = false }
    }

    // MARK: Freehand stroke (circle-to-ask)

    func beginStroke() {
        stroke = []
        drawnPath = []
        strokeLength = 0
        recordingStroke = true
    }

    /// The full path drawn during the last hold, in overlay coordinates.
    var lastDrawnPath: [CGPoint] { drawnPath }

    /// Stops recording; the remaining trail fades out on its own. Returns the drawn length in points.
    func endStroke() -> CGFloat {
        recordingStroke = false
        return strokeLength
    }

    // MARK: Annotation (draw on screen)

    /// Circle `radius` around `center` (tour and demo drawings).
    func draw(around center: CGPoint, radius: CGSize, label: String, holdUntilReleased: Bool = false) {
        draw(.circle(center: center, radius: radius), label: label, holdUntilReleased: holdUntilReleased)
    }

    /// Flies over, draws the mark, then glides back to the pointer. Marks stay while the pointer
    /// moves (the overlay is click-through): until `releaseAnnotation` when `holdUntilReleased`
    /// (a spoken answer), otherwise for a few seconds. Several marks are drawn one after another.
    func draw(_ mark: Mark, label: String, color: Color? = nil, holdUntilReleased: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        let wait = max(0, drawQueueFreeAt - now)
        drawQueueFreeAt = now + wait + Self.drawDuration
        let cleared = clearGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [self] in
            guard cleared == clearGeneration else { return }
            perform(mark, label: label, color: color, holdUntilReleased: holdUntilReleased)
        }
    }

    /// How long one mark takes: fly in, draw, linger.
    static let drawDuration: TimeInterval = 1.6
    private var drawQueueFreeAt: TimeInterval = 0
    private var nextAnnotationID = 0
    /// Bumped by `clearAnnotation`, so marks still queued from an old answer are dropped.
    private var clearGeneration = 0

    private func perform(_ mark: Mark, label: String, color: Color?, holdUntilReleased: Bool) {
        annotationGeneration += 1
        nextAnnotationID += 1
        let id = nextAnnotationID
        let screen = WindowRegistry.shared.metrics.screen.frame.size
        // What's already on screen (a spotlight is a backdrop, not something to avoid).
        let earlier = annotations.filter { if case .spotlight = $0.mark { false } else { true } }
        let occupied = earlier.map(\.mark.bounds) + earlier.compactMap(\.labelRect)
        var mark = mark
        // Crowded: rather than piling a loop onto an earlier mark, point at it with an arrow.
        if mark.enclosesArea, earlier.contains(where: { MarkLayout.overlap($0.mark.bounds, mark.bounds) > 0.25 }) {
            mark = MarkLayout.pointer(to: mark, label: label, numbered: true, avoiding: occupied, screen: screen)
        }
        var a = Annotation(id: id, mark: mark, label: label, number: 0, color: color)
        if a.isStep { a.number = numberedCount + 1 }
        if case .note = mark {} else {
            a.labelCenter = MarkLayout.labelCenter(for: mark, label: label, numbered: a.isStep, avoiding: occupied, screen: screen)
        }
        withAnimation(.easeOut(duration: 0.2)) { annotations.append(a) }
        // Earlier labels the new mark lands on step aside.
        for i in annotations.indices.dropLast() {
            guard let r = annotations[i].labelRect, r.intersects(mark.bounds) || (a.labelRect.map { r.intersects($0) } ?? false) else { continue }
            let others = annotations.enumerated().filter { $0.offset != i }.map(\.element)
                .filter { if case .spotlight = $0.mark { false } else { true } }
            let avoid = others.map(\.mark.bounds) + others.compactMap(\.labelRect)
            let moved = MarkLayout.labelCenter(for: annotations[i].mark, label: annotations[i].label, numbered: annotations[i].isStep,
                                               avoiding: avoid, screen: screen)
            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { annotations[i].labelCenter = moved }
        }
        flightTarget = mark.perch(screenWidth: screen.width)
        returning = false
        drawnAt = ProcessInfo.processInfo.systemUptime
        let gen = annotationGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [self] in
            guard let i = annotations.firstIndex(where: { $0.id == id }) else { return }
            withAnimation(.easeInOut(duration: 0.8)) { annotations[i].progress = 1 }
        }
        // Drawn: linger a beat, then head back to the pointer unless another mark is coming.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.drawDuration) { [self] in
            guard gen == annotationGeneration, flightTarget != nil else { return }
            flightTarget = nil
            returning = true
        }
        // Safety net: never leave a drawing up forever.
        DispatchQueue.main.asyncAfter(deadline: .now() + (holdUntilReleased ? 45 : 5)) { [self] in
            guard gen == annotationGeneration else { return }
            clearAnnotation()
        }
    }

    /// The answer is done: fade the drawing after `hold`, but never before it's been up a moment.
    func releaseAnnotation(after hold: Double) {
        let now = ProcessInfo.processInfo.systemUptime
        guard !annotations.isEmpty || drawQueueFreeAt > now else { return }
        let gen = annotationGeneration
        // Wait for queued marks to finish, and let the last one be seen.
        let lastDrawn = max(drawnAt, drawQueueFreeAt - Self.drawDuration)
        DispatchQueue.main.asyncAfter(deadline: .now() + max(hold, lastDrawn + 3 - now)) { [self] in
            guard gen == annotationGeneration else { return }
            clearAnnotation()
        }
    }

    // MARK: Acting (clicking and typing for the user)

    /// Where Decent just clicked: a ring that grows and fades.
    var clickPulse: (point: CGPoint, id: Int)?
    private var pulseCount = 0

    /// Flies over to where Decent is about to act (overlay-local points).
    func act(at point: CGPoint) {
        mode = .pointer
        returning = false
        flightTarget = CGPoint(x: point.x + 6, y: point.y + 8)
    }

    func pulse(at point: CGPoint) {
        pulseCount += 1
        let id = pulseCount
        clickPulse = (point, id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [self] in
            if clickPulse?.id == id { clickPulse = nil }
        }
    }

    /// Done acting: back to following the pointer (unless it's off drawing).
    func endActing() {
        guard flightTarget != nil, drawQueueFreeAt <= ProcessInfo.processInfo.systemUptime else { return }
        flightTarget = nil
        returning = true
    }

    func clearAnnotation() {
        if flightTarget != nil { returning = true }
        flightTarget = nil
        clearGeneration += 1
        annotationGeneration += 1
        drawQueueFreeAt = 0
        guard !annotations.isEmpty else { return }
        withAnimation(.easeOut(duration: 0.3)) { annotations = [] }
    }
}

struct InkPoint: Equatable {
    var point: CGPoint
    var time: TimeInterval
}
