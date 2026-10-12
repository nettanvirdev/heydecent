import AppKit
import SwiftUI

enum CursorMode: Equatable {
    case pointer, listening, thinking
}

/// A drawn annotation: hand-drawn circle + arrow + label pill.
struct Annotation: Equatable {
    var center: CGPoint
    var radius: CGSize
    var label: String
    var progress: CGFloat = 0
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
    var annotation: Annotation?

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

    /// Flies over, draws a loop around `center`, then glides back to the pointer. The drawing stays
    /// while the pointer moves (it's click-through): until `releaseAnnotation` when `holdUntilReleased`
    /// (a spoken answer), otherwise for a few seconds.
    func draw(around center: CGPoint, radius: CGSize, label: String, holdUntilReleased: Bool = false) {
        annotation = Annotation(center: center, radius: radius, label: label, progress: 0)
        // Near the right edge, the cursor (and arrow) come in from the left instead.
        let screenWidth = WindowRegistry.shared.metrics.screen.frame.width
        let flip = center.x + radius.width + 110 > screenWidth
        flightTarget = CGPoint(x: flip ? center.x - radius.width - 40 : center.x + radius.width + 18, y: center.y + 6)
        returning = false
        drawnAt = ProcessInfo.processInfo.systemUptime
        annotationGeneration += 1
        let gen = annotationGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [self] in
            withAnimation(.easeInOut(duration: 0.9)) { annotation?.progress = 1 }
        }
        // Drawn: linger a beat, then head back to the pointer. The drawing stays.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.9) { [self] in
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
        guard annotation != nil else { return }
        let gen = annotationGeneration
        let shown = ProcessInfo.processInfo.systemUptime - drawnAt
        DispatchQueue.main.asyncAfter(deadline: .now() + max(hold, 3 - shown)) { [self] in
            guard gen == annotationGeneration else { return }
            clearAnnotation()
        }
    }

    func clearAnnotation() {
        if flightTarget != nil { returning = true }
        flightTarget = nil
        guard annotation != nil else { return }
        withAnimation(.easeOut(duration: 0.3)) { annotation = nil }
    }
}

struct InkPoint: Equatable {
    var point: CGPoint
    var time: TimeInterval
}
