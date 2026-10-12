import CoreGraphics

// Keeps drawings readable when things on screen are close together: marks that would
// pile onto earlier ones become a short pointing arrow, and label pills go wherever
// they don't cover another mark or label.

extension Mark {
    /// The area the mark covers (overlay points).
    var bounds: CGRect {
        switch self {
        case .circle(let c, let r):
            return CGRect(x: c.x - r.width - 8, y: c.y - r.height - 8, width: r.width * 2 + 16, height: r.height * 2 + 16)
        case .box(let rect):
            return rect.insetBy(dx: -8, dy: -8)
        case .highlight(let rect), .spotlight(let rect):
            return rect.insetBy(dx: -4, dy: -2)
        case .underline(let from, let to):
            // The line plus the text it's under, so labels don't sit on the words.
            return CGRect(x: from.x, y: min(from.y, to.y) - 20, width: max(1, to.x - from.x), height: 26)
        case .arrow(let from, let to):
            return CGRect(x: min(from.x, to.x), y: min(from.y, to.y), width: max(8, abs(to.x - from.x)), height: max(8, abs(to.y - from.y)))
        case .cross(let c, let size), .check(let c, let size):
            return CGRect(x: c.x - size / 2, y: c.y - size / 2, width: size, height: size)
        case .tap(let p):
            return CGRect(x: p.x - 30, y: p.y - 30, width: 60, height: 60)
        case .note(let p):
            return CGRect(x: p.x - 6, y: p.y - 6, width: 240, height: 70)
        case .path(let points):
            let xs = points.map(\.x), ys = points.map(\.y)
            guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() else { return .null }
            return CGRect(x: x0, y: y0, width: max(4, x1 - x0), height: max(4, y1 - y0)).insetBy(dx: -4, dy: -4)
        }
    }

    /// Marks that enclose an area; these are the ones that can pile up.
    var enclosesArea: Bool {
        switch self {
        case .circle, .box, .highlight: true
        default: false
        }
    }

    /// The point the mark is about.
    var target: CGPoint {
        let b = bounds
        switch self {
        case .circle(let c, _), .cross(let c, _), .check(let c, _): return c
        case .tap(let p), .note(let p): return p
        case .arrow(_, let to): return to
        default: return CGPoint(x: b.midX, y: b.midY)
        }
    }
}

enum MarkLayout {
    static let labelHeight: CGFloat = 28

    static func labelSize(_ label: String, numbered: Bool) -> CGSize {
        CGSize(width: CGFloat(label.count) * 8.4 + 26 + (numbered ? 26 : 0), height: labelHeight)
    }

    /// How much of the smaller rect the two share (0…1).
    static func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let i = a.intersection(b)
        guard !i.isNull, a.width > 0, a.height > 0, b.width > 0, b.height > 0 else { return 0 }
        return (i.width * i.height) / min(a.width * a.height, b.width * b.height)
    }

    /// A short arrow at `mark`'s target, coming in from the side with the most room.
    static func pointer(to mark: Mark, label: String, numbered: Bool, avoiding occupied: [CGRect], screen: CGSize) -> Mark {
        let b = mark.bounds
        let size = labelSize(label, numbered: numbered)
        let length: CGFloat = 86
        // Directions the tail can sit in, nicest first.
        let directions: [CGVector] = [CGVector(dx: -0.7, dy: -0.7), CGVector(dx: 0.7, dy: -0.7), CGVector(dx: -0.7, dy: 0.7),
                                      CGVector(dx: 0.7, dy: 0.7), CGVector(dx: -1, dy: 0), CGVector(dx: 1, dy: 0),
                                      CGVector(dx: 0, dy: -1), CGVector(dx: 0, dy: 1)]
        var best: (Mark, CGFloat)?
        for d in directions {
            // Tip just outside the thing, toward the tail.
            let tip = CGPoint(x: mark.target.x + d.dx * min(b.width / 2, 24), y: mark.target.y + d.dy * min(b.height / 2, 18))
            let tail = CGPoint(x: tip.x + d.dx * length, y: tip.y + d.dy * length)
            let labelRect = CGRect(x: tail.x - size.width / 2 + d.dx * (size.width / 2 + 4), y: tail.y - size.height / 2 + d.dy * 16,
                                   width: size.width, height: size.height)
            let onScreen = CGRect(origin: .zero, size: screen).insetBy(dx: 6, dy: 6)
            guard onScreen.contains(tail), onScreen.contains(labelRect) else { continue }
            let arrow = Mark.arrow(from: tail, to: tip)
            let cost = occupied.reduce(CGFloat(0)) { $0 + overlap($1, labelRect) + overlap($1, arrow.bounds) * 0.5 }
            if cost == 0 { return arrow }
            if best == nil || cost < best!.1 { best = (arrow, cost) }
        }
        return best?.0 ?? mark
    }

    /// Where the label pill goes: the first spot around the mark that's on screen and clear.
    static func labelCenter(for mark: Mark, label: String, numbered: Bool, avoiding occupied: [CGRect], screen: CGSize) -> CGPoint {
        let size = labelSize(label, numbered: numbered)
        let b = mark.bounds
        let gap: CGFloat = 8
        var candidates: [CGPoint] = []
        switch mark {
        case .arrow(let from, let to):
            // At the tail, pushed away from the arrow's direction.
            let dx = from.x - to.x, dy = from.y - to.y
            let len = max(1, hypot(dx, dy))
            candidates.append(CGPoint(x: from.x + dx / len * (size.width / 2 + 6), y: from.y + dy / len * 20))
        case .underline:
            candidates.append(CGPoint(x: b.midX, y: b.maxY + size.height / 2 + gap))
        case .box, .highlight, .spotlight:
            candidates.append(CGPoint(x: b.minX + size.width / 2, y: b.minY - size.height / 2 - gap))
        default:
            break
        }
        candidates += [
            CGPoint(x: b.midX, y: b.minY - size.height / 2 - gap),                     // above
            CGPoint(x: b.midX, y: b.maxY + size.height / 2 + gap),                     // below
            CGPoint(x: b.maxX + size.width / 2 + gap, y: b.midY),                      // right
            CGPoint(x: b.minX - size.width / 2 - gap, y: b.midY),                      // left
            CGPoint(x: b.maxX + size.width / 2 + gap, y: b.minY - size.height / 2),     // above right
            CGPoint(x: b.minX - size.width / 2 - gap, y: b.minY - size.height / 2),     // above left
            CGPoint(x: b.midX, y: b.minY - size.height * 1.5 - gap * 2),                // higher up
            CGPoint(x: b.midX, y: b.maxY + size.height * 1.5 + gap * 2),                // further down
        ]
        func rect(_ c: CGPoint) -> CGRect {
            // Keep it on screen.
            let x = min(max(c.x, size.width / 2 + 8), screen.width - size.width / 2 - 8)
            let y = min(max(c.y, size.height / 2 + 8), screen.height - size.height / 2 - 8)
            return CGRect(x: x - size.width / 2, y: y - size.height / 2, width: size.width, height: size.height)
        }
        var best: (CGRect, CGFloat)?
        for c in candidates {
            let r = rect(c)
            let cost = occupied.reduce(CGFloat(0)) { $0 + overlap($1, r) } + (r.intersects(b) && !mark.isLine ? 0.6 : 0)
            if cost == 0 { return CGPoint(x: r.midX, y: r.midY) }
            if best == nil || cost < best!.1 { best = (r, cost) }
        }
        let r = best?.0 ?? rect(candidates[0])
        return CGPoint(x: r.midX, y: r.midY)
    }

    /// Rough size of the speech bubble for `text` at `width` (12.5 pt semibold, 9/6 pt padding).
    static func bubbleSize(_ text: String, width: CGFloat) -> CGSize {
        let perLine = max(1, (width - 18) / 7.1)
        let lines = max(1, Int((CGFloat(text.count) / perLine).rounded(.up)))
        return CGSize(width: width, height: CGFloat(lines) * 16 + 12)
    }

    /// Where the speech bubble's top-left goes: beside the cursor (below right, below left, above right,
    /// above left), on the first side that's on screen and doesn't cover a drawing or its label.
    static func bubbleOrigin(cursor: CGPoint, size: CGSize, avoiding occupied: [CGRect], screen: CGSize) -> CGPoint {
        let candidates = [
            CGPoint(x: cursor.x + 10, y: cursor.y + 24),
            CGPoint(x: cursor.x - size.width + 4, y: cursor.y + 24),
            CGPoint(x: cursor.x + 10, y: cursor.y - size.height - 12),
            CGPoint(x: cursor.x - size.width + 4, y: cursor.y - size.height - 12),
        ]
        func clamped(_ p: CGPoint) -> CGRect {
            CGRect(x: min(max(8, p.x), screen.width - size.width - 8), y: min(max(8, p.y), screen.height - size.height - 8),
                   width: size.width, height: size.height)
        }
        var best: (CGRect, CGFloat)?
        for c in candidates {
            let r = clamped(c)
            // Clamping can slide it under the cursor itself; that counts against it too.
            let cost = occupied.reduce(CGFloat(0)) { $0 + overlap($1, r) }
                + (r.insetBy(dx: -4, dy: -4).contains(cursor) ? 0.5 : 0)
            if cost == 0 { return r.origin }
            if best == nil || cost < best!.1 { best = (r, cost) }
        }
        return best?.0.origin ?? clamped(candidates[0]).origin
    }
}

private extension Mark {
    var isLine: Bool {
        switch self {
        case .arrow, .underline, .path: true
        default: false
        }
    }
}
