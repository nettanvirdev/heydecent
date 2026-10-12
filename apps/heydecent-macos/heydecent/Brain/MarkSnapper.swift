import AppKit
import ApplicationServices
import Vision

/// The words on a screenshot, read on-device right after capture, in screenshot pixels (top-left origin).
/// Filled in the background; marks drawn before it's ready just aren't snapped.
nonisolated final class ScreenText: @unchecked Sendable {
    struct Word: Equatable, Sendable {
        var text: String
        var box: CGRect
        /// Index of the line the word belongs to.
        var line: Int
    }

    private let lock = NSLock()
    private var _words: [Word]?

    var words: [Word]? { lock.withLock { _words } }

    init(words: [Word]? = nil) { _words = words }

    /// Reads the text in `image` and reports it in a `width`×`height` pixel space.
    static func read(_ image: CGImage, width: Int, height: Int) -> ScreenText {
        let text = ScreenText()
        Task.detached(priority: .userInitiated) {
            // At full Retina size accurate recognition takes ~25 s; at about 1500 px it's ~0.1 s, same text.
            let image = Self.shrunk(image, maxSide: 1800) ?? image
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            try? VNImageRequestHandler(cgImage: image).perform([request])
            var words: [Word] = []
            let w = CGFloat(width), h = CGFloat(height)
            for (lineIndex, observation) in (request.results ?? []).enumerated() {
                guard let candidate = observation.topCandidates(1).first else { continue }
                let s = candidate.string
                // One box per word; Vision boxes are normalized with a bottom-left origin.
                for range in Self.wordRanges(s) {
                    guard let box = try? candidate.boundingBox(for: range)?.boundingBox else { continue }
                    let rect = CGRect(x: box.minX * w, y: (1 - box.maxY) * h, width: box.width * w, height: box.height * h)
                    words.append(Word(text: String(s[range]), box: rect, line: lineIndex))
                }
            }
            text.lock.withLock { text._words = words }
        }
        return text
    }

    private static func shrunk(_ image: CGImage, maxSide: Int) -> CGImage? {
        let long = max(image.width, image.height)
        guard long > maxSide else { return image }
        let k = Double(maxSide) / Double(long)
        let w = Int(Double(image.width) * k), h = Int(Double(image.height) * k)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    static func wordRanges(_ s: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var start: String.Index?
        for i in s.indices {
            if s[i].isWhitespace {
                if let st = start { ranges.append(st..<i); start = nil }
            } else if start == nil {
                start = i
            }
        }
        if let st = start { ranges.append(st..<s.endIndex) }
        return ranges
    }
}

/// Nudges the brain's marks onto what's really on screen. Models guess pixels from a downscaled
/// screenshot and drift by a few to tens of pixels; the words (from `ScreenText`) and the buttons
/// (from Accessibility) are exact.
nonisolated enum MarkSnapper {
    /// How far (as a share of the screenshot width) a mark may move to reach its thing.
    static let reach = 0.1

    /// Words in a label that say nothing about where to look.
    private static let generic: Set<String> = ["the", "this", "that", "here", "there", "icon", "button", "click", "tap",
                                               "open", "your", "and", "with", "for", "you", "it's", "its", "menu", "box",
                                               "area", "one", "these", "those", "type", "press", "hit"]

    private static func norm(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// The label's words worth looking for on screen.
    static func keywords(_ label: String) -> [String] {
        label.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" }
            .map { norm(String($0)) }
            .filter { $0.count >= 2 && !generic.contains($0) }
    }

    /// Where on screen the label's words are written, nearest `near` first (within reach).
    /// A run of words that spells the whole label beats a single matching word.
    static func findLabel(_ label: String, near: CGPoint, in words: [ScreenText.Word], width: Double) -> CGRect? {
        let keys = keywords(label)
        guard !keys.isEmpty else { return nil }
        let maxDistance = width * reach
        var best: (rect: CGRect, score: Double)?
        func consider(_ rect: CGRect, strength: Double) {
            let d = hypot(rect.midX - near.x, rect.midY - near.y)
            // Inside the rect counts as on top of it.
            let distance = rect.insetBy(dx: -4, dy: -4).contains(near) ? 0 : d
            guard distance <= maxDistance else { return }
            let score = distance / strength
            if best == nil || score < best!.score { best = (rect, score) }
        }
        let normalized = words.map { norm($0.text) }
        for i in words.indices where !normalized[i].isEmpty {
            // The whole label as consecutive words on one line ("new session").
            if keys.count > 1 {
                var j = i, k = 0, rect = CGRect.null
                while j < words.count, k < keys.count, words[j].line == words[i].line,
                      normalized[j] == keys[k] || (normalized[j].hasPrefix(keys[k]) && keys[k].count >= 4) {
                    rect = rect.union(words[j].box); j += 1; k += 1
                }
                if k == keys.count { consider(rect, strength: 3) }
            }
            // One word matches one of the label's words ("export", "Export…").
            let word = normalized[i]
            if keys.contains(where: { $0 == word || ($0.count >= 4 && word.hasPrefix($0) && word.count <= $0.count + 3) }) {
                consider(words[i].box, strength: keys.count == 1 ? 2 : 1)
            }
        }
        return best?.rect
    }

    /// The words a text mark (highlight, underline) is over, as one tight rect; nil when it covers no words.
    static func textUnder(_ rect: CGRect, in words: [ScreenText.Word]) -> CGRect? {
        let area = rect.insetBy(dx: -6, dy: -6)
        var union = CGRect.null
        for word in words {
            let overlap = word.box.intersection(area)
            guard !overlap.isNull, word.box.width > 0, word.box.height > 0 else { continue }
            // Mostly inside, and its middle line is inside (so a neighbouring line doesn't count).
            if overlap.width * overlap.height >= 0.5 * word.box.width * word.box.height,
               area.minY <= word.box.midY, word.box.midY <= area.maxY {
                union = union.union(word.box)
            }
        }
        return union.isNull ? nil : union
    }

    /// The tag with its coordinates moved onto the real thing, in screenshot pixels.
    /// `button` hit-tests the real UI at a screenshot point (nil = no small control there).
    static func snap(_ tag: PointTag, words: [ScreenText.Word]?, width: Double,
                     button: (CGPoint) -> CGRect? = { _ in nil }) -> PointTag {
        var t = tag
        let words = words ?? []
        switch tag.shape {
        case .tap, .circle, .check, .cross:
            let at = CGPoint(x: tag.x, y: tag.y)
            // The label's words written nearby (and the button they're on, if any) beat the guess;
            // without words (an icon), a real control under or right next to the guess.
            let target: CGRect?
            if let text = findLabel(tag.label, near: at, in: words, width: width) {
                target = button(CGPoint(x: text.midX, y: text.midY)) ?? text
            } else {
                target = button(at)
            }
            guard let target else { return tag }
            t.x = target.midX
            t.y = target.midY
            if tag.shape == .circle {
                // Its exact half-size (x2, y2): drawn as an oval that hugs it, not spilling onto the rows around it.
                t.x2 = target.width / 2
                t.y2 = target.height / 2
                t.radius = max(t.x2, t.y2)
            }
        case .highlight:
            let rect = CGRect(x: tag.x, y: tag.y, width: tag.x2 - tag.x, height: tag.y2 - tag.y)
            let target = textUnder(rect, in: words)
                ?? findLabel(tag.label, near: CGPoint(x: rect.midX, y: rect.midY), in: words, width: width)
            guard let target else { return tag }
            let r = target.insetBy(dx: -3, dy: -2)
            (t.x, t.y, t.x2, t.y2) = (r.minX, r.minY, r.maxX, r.maxY)
        case .underline:
            // A box around the text, or (older form) y is the text's bottom: the line just above it.
            let rect = tag.y2 > tag.y + 2
                ? CGRect(x: tag.x, y: tag.y, width: tag.x2 - tag.x, height: tag.y2 - tag.y)
                : CGRect(x: tag.x, y: tag.y - 16, width: tag.x2 - tag.x, height: 18)
            let target = textUnder(rect, in: words)
                ?? findLabel(tag.label, near: CGPoint(x: rect.midX, y: rect.midY), in: words, width: width)
            guard let target else { return tag }
            (t.x, t.x2, t.y, t.y2) = (target.minX, target.maxX, target.minY, target.maxY)
        case .arrow:
            // The tip lands on what it points at, when its label is written there.
            guard let target = findLabel(tag.label, near: CGPoint(x: tag.x2, y: tag.y2), in: words, width: width) else { return tag }
            // Stop just short of the words, on the side the arrow comes from.
            let dx = target.midX - tag.x, dy = target.midY - tag.y
            let len = max(1, hypot(dx, dy))
            let back = min(len * 0.3, max(target.width, target.height) / 2 + 6)
            t.x2 = target.midX - dx / len * back
            t.y2 = target.midY - dy / len * back
        case .box, .spotlight, .note, .path:
            // Areas and free shapes are the brain's call.
            break
        }
        return t
    }
}

/// Finds the button, checkbox, tab or menu item at a screen point through Accessibility.
enum ControlFinder {
    private static let roles: Set<String> = [
        kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXPopUpButtonRole, kAXMenuButtonRole,
        kAXMenuItemRole, kAXMenuBarItemRole, "AXLink", kAXDisclosureTriangleRole, "AXTab", kAXImageRole,
        kAXComboBoxRole, kAXTextFieldRole, kAXSliderRole, kAXIncrementorRole, "AXDockItem",
    ]

    /// The small control nearest `point` (AppKit global coordinates), as its frame in AppKit global
    /// coordinates. Checks the point and a few spots around it, since guesses are often a little off.
    static func control(near point: CGPoint) -> CGRect? {
        guard AXIsProcessTrusted(), let primary = NSScreen.screens.first else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.06)
        let me = ProcessInfo.processInfo.processIdentifier
        // Accessibility uses a top-left origin on the primary display.
        let top = CGPoint(x: point.x, y: primary.frame.maxY - point.y)
        let offsets: [CGPoint] = [.zero, CGPoint(x: 10, y: 0), CGPoint(x: -10, y: 0), CGPoint(x: 0, y: 8), CGPoint(x: 0, y: -8)]
        var best: (rect: CGRect, distance: Double)?
        for offset in offsets {
            let probe = CGPoint(x: top.x + offset.x, y: top.y + offset.y)
            var element: AXUIElement?
            guard AXUIElementCopyElementAtPosition(system, Float(probe.x), Float(probe.y), &element) == .success,
                  let element else { continue }
            var pid: pid_t = 0
            AXUIElementGetPid(element, &pid)
            guard pid != me, let rect = smallControl(element) else { continue }
            let d = rect.contains(top) ? 0 : hypot(rect.midX - top.x, rect.midY - top.y)
            if best == nil || d < best!.distance { best = (rect, d) }
            if d == 0 { break }
        }
        guard let best, best.distance <= 24 else { return nil }
        // Back to AppKit's bottom-left origin.
        let r = best.rect
        return CGRect(x: r.minX, y: primary.frame.maxY - r.maxY, width: r.width, height: r.height)
    }

    /// The element, or its nearest parent, when it's a control of button size (top-left frame).
    private static func smallControl(_ start: AXUIElement) -> CGRect? {
        var element: AXUIElement? = start
        for _ in 0..<3 {
            guard let e = element else { return nil }
            if let role = string(e, kAXRoleAttribute), roles.contains(role), let frame = frame(e),
               frame.width >= 8, frame.height >= 8, frame.width <= 220, frame.height <= 72 {
                // Text fields and images only count when they're small (an icon, a search box).
                if role == kAXImageRole, frame.width > 64 || frame.height > 64 { return nil }
                return frame
            }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(e, kAXParentAttribute as CFString, &parent) == .success,
                  let p = parent, CFGetTypeID(p) == AXUIElementGetTypeID() else { return nil }
            element = (p as! AXUIElement)
        }
        return nil
    }

    private static func string(_ e: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func frame(_ e: AXUIElement) -> CGRect? {
        var pos: CFTypeRef?, size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, kAXPositionAttribute as CFString, &pos) == .success,
              AXUIElementCopyAttributeValue(e, kAXSizeAttribute as CFString, &size) == .success,
              let pos, let size, CFGetTypeID(pos) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID()
        else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(pos as! AXValue, .cgPoint, &p)
        AXValueGetValue(size as! AXValue, .cgSize, &s)
        return CGRect(origin: p, size: s)
    }
}
