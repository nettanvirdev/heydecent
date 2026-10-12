import Foundation

/// Something the brain wants to draw on screen, in screenshot pixels. `[[kind:numbers|label|color]]`:
///   point:X,Y,R  box:X1,Y1,X2,Y2  underline:X1,Y1,X2,Y2 (or X1,X2,Y)  arrow:X1,Y1,X2,Y2  highlight:X1,Y1,X2,Y2
///   cross:X,Y,R  check:X,Y,R  tap:X,Y  spotlight:X1,Y1,X2,Y2  note:X,Y|text  path:x1,y1,x2,y2,…
nonisolated struct PointTag: Equatable, Sendable {
    enum Shape: String, Sendable { case circle, box, underline, arrow, highlight, cross, check, tap, spotlight, note, path }
    var shape: Shape = .circle
    /// Circle: center. Box: top-left. Underline: start. Arrow: tail.
    var x: Double
    var y: Double
    /// Circle only.
    var radius: Double = 40
    /// Box: bottom-right. Underline: end. Arrow: tip. Circle: half width and height when it's been
    /// fitted around something on screen (0 = use radius).
    var x2: Double = 0
    var y2: Double = 0
    var label: String
    /// Path only: x,y pairs.
    var points: [Double] = []
    /// Optional color name (red, green, yellow, blue, purple, orange, white).
    var color: String?
}

/// One piece of a streamed reply, ready to show and speak.
nonisolated struct ReplySegment: Equatable, Sendable {
    /// What the bubble shows (keeps kaomoji).
    var display: String
    /// What the voice says (no kaomoji, emoji or symbols). May be empty.
    var spoken: String
}

nonisolated enum ReplyEvent: Equatable, Sendable {
    case segment(ReplySegment)
    case point(PointTag)
    /// `[[remember:user|…]]`: a note for a memory file (user, decent or memory).
    case remember(file: String, note: String)
    /// `[[agent:short title|full task]]`: hand a task to a background agent.
    case delegate(title: String, task: String)
}

/// Turns streamed model text into speakable segments and point tags, as early as possible.
///
/// Reply format (set by `SystemPrompt`): plain spoken sentences, optionally containing one
/// `[[point:X,Y,R|label]]` tag. Text is cut at sentence ends so the voice can start on the
/// first sentence while the rest is still streaming; the first cut may happen at a comma once
/// there's enough text, to get audio going sooner.
nonisolated struct ReplyParser {
    private var buffer = ""
    private var emittedAny = false
    /// Everything received so far, tags included (what the model "said").
    private(set) var raw = ""

    static let tagOpen = "[["
    static let tagClose = "]]"
    /// Give up waiting for a tag to close after this many characters.
    static let maxTagLength = 160
    /// Agent tags carry a whole task description.
    static let maxAgentTagLength = 6_000

    mutating func feed(_ text: String) -> [ReplyEvent] {
        raw += text
        buffer += text
        return drain(final: false)
    }

    mutating func finish() -> [ReplyEvent] {
        drain(final: true)
    }

    private mutating func drain(final: Bool) -> [ReplyEvent] {
        var events: [ReplyEvent] = []
        while true {
            // Pull out complete tags first.
            if let open = buffer.range(of: Self.tagOpen) {
                let before = String(buffer[..<open.lowerBound])
                if let close = buffer.range(of: Self.tagClose, range: open.upperBound..<buffer.endIndex) {
                    let body = String(buffer[open.upperBound..<close.lowerBound])
                    // Text before the tag is emitted as usual (it may hold whole sentences).
                    events += cutSentences(before, final: true).0
                    if let memo = Self.parseRemember(body) {
                        events.append(.remember(file: memo.file, note: memo.note))
                    } else if let job = Self.parseAgent(body) {
                        events.append(.delegate(title: job.title, task: job.task))
                    } else if let tag = Self.parseTag(body) {
                        events.append(.point(tag))
                    }
                    buffer = String(buffer[close.upperBound...])
                    continue
                }
                let isAgent = buffer[open.upperBound...].trimmingPrefix(while: \.isWhitespace).prefix(6).lowercased() == "agent:"
                let limit = isAgent ? Self.maxAgentTagLength : Self.maxTagLength
                if buffer.distance(from: open.lowerBound, to: buffer.endIndex) > limit || final {
                    // Not a tag after all: treat the brackets as text.
                    buffer.replaceSubrange(open, with: "[\u{200B}[")
                    continue
                }
                // Wait for the tag to finish; sentences before it can still go.
                let (out, rest) = cutSentences(before, final: false)
                events += out
                buffer = rest + String(buffer[open.lowerBound...])
                return events
            }
            let (out, rest) = cutSentences(buffer, final: final)
            events += out
            buffer = rest
            return events
        }
    }

    /// Emits complete sentences from `text`; returns events and the unfinished remainder.
    private mutating func cutSentences(_ text: String, final: Bool) -> ([ReplyEvent], String) {
        var events: [ReplyEvent] = []
        var rest = Substring(text)
        while let end = Self.sentenceEnd(in: rest, eager: !emittedAny) {
            let piece = String(rest[..<end])
            rest = rest[end...]
            if let e = makeSegment(piece) { events.append(e) }
        }
        if final {
            if let e = makeSegment(String(rest)) { events.append(e) }
            return (events, "")
        }
        return (events, String(rest))
    }

    private mutating func makeSegment(_ piece: String) -> ReplyEvent? {
        let display = Self.clean(piece)
        guard !display.isEmpty else { return nil }
        emittedAny = true
        return .segment(ReplySegment(display: display, spoken: Self.speakable(display)))
    }

    /// Index just past the end of the first complete sentence, or nil.
    static func sentenceEnd(in text: Substring, eager: Bool) -> String.Index? {
        var i = text.startIndex
        var count = 0
        while i < text.endIndex {
            let c = text[i]
            let next = text.index(after: i)
            count += 1
            if c == "\n" { return next }
            if ".!?…".contains(c) {
                // Swallow closing quotes/brackets and repeated punctuation.
                var j = next
                while j < text.endIndex, ".!?…\"')”’".contains(text[j]) { j = text.index(after: j) }
                if j < text.endIndex, text[j].isWhitespace, count >= 2 {
                    // Avoid cutting "e.g. " or decimals like "1.5 "; require a little length.
                    if count >= 8 || c != "." { return j }
                }
            }
            // A kaomoji followed by a space ends a thought too: "hey! (ˆ▽ˆ) so…"
            if c == ")", next < text.endIndex, text[next].isWhitespace, count >= 12,
               let open = text[..<i].lastIndex(of: "("), isKaomoji(text[open...i]) {
                return next
            }
            // First segment: start speaking at a comma once there's a decent chunk.
            if eager, c == ",", count >= 24, next < text.endIndex, text[next].isWhitespace { return next }
            i = next
        }
        return nil
    }

    /// `remember:user|note` → ("user", "note"); without a known file name the note goes to "memory".
    static func parseRemember(_ body: String) -> (file: String, note: String)? {
        let trimmed = body.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("remember:") else { return nil }
        let rest = trimmed.dropFirst("remember:".count)
        let parts = rest.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        let files: Set<String> = ["user", "decent", "memory"]
        if parts.count == 2, files.contains(parts[0].lowercased()) {
            return parts[1].isEmpty ? nil : (parts[0].lowercased(), String(parts[1].prefix(300)))
        }
        let note = rest.trimmingCharacters(in: .whitespaces)
        return note.isEmpty ? nil : ("memory", String(note.prefix(300)))
    }

    /// `agent:title|task` → (title, task). Without a `|`, the whole thing is the task and its start the title.
    static func parseAgent(_ body: String) -> (title: String, task: String)? {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("agent:") else { return nil }
        let rest = trimmed.dropFirst("agent:".count)
        let parts = rest.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let first = parts.first, !first.isEmpty else { return nil }
        if parts.count == 2, !parts[1].isEmpty {
            return (String(first.prefix(80)), parts[1])
        }
        let words = first.split(separator: " ").prefix(6).joined(separator: " ")
        return (String(words.prefix(80)), first)
    }

    static let colors: Set<String> = ["red", "green", "yellow", "blue", "purple", "orange", "white", "pink"]

    static func parseTag(_ body: String) -> PointTag? {
        let trimmed = body.trimmingCharacters(in: .whitespaces)
        guard let colon = trimmed.firstIndex(of: ":") else { return nil }
        let kind = trimmed[..<colon].lowercased().trimmingCharacters(in: .whitespaces)
        let rest = trimmed[trimmed.index(after: colon)...]
        let parts = rest.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        let n = parts[0].split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        var label = parts.count > 1 ? parts[1] : ""
        var color = parts.count > 2 ? parts[2].lowercased() : nil
        // "|red" with no label: the color slid into the label slot.
        if parts.count == 2, colors.contains(label.lowercased()) { color = label.lowercased(); label = "" }
        if let c = color, !colors.contains(c) { color = nil }
        label = String(label.prefix(kind == "note" ? 90 : 40))
        func ordered(_ a: Double, _ b: Double) -> (Double, Double) { (min(a, b), max(a, b)) }
        var tag: PointTag
        switch kind {
        case "point", "circle":
            guard n.count >= 2 else { return nil }
            tag = PointTag(x: n[0], y: n[1], radius: max(8, n.count >= 3 ? n[2] : 40), label: label)
        case "box", "rect", "highlight", "spotlight":
            guard n.count >= 4 else { return nil }
            let (x1, x2) = ordered(n[0], n[2]), (y1, y2) = ordered(n[1], n[3])
            let shape: PointTag.Shape = kind == "highlight" ? .highlight : kind == "spotlight" ? .spotlight : .box
            tag = PointTag(shape: shape, x: x1, y: y1, x2: x2, y2: y2, label: label)
        case "underline":
            guard n.count >= 3 else { return nil }
            if n.count >= 4 {
                // The text's box: drawn along its bottom.
                let (x1, x2) = ordered(n[0], n[2]), (y1, y2) = ordered(n[1], n[3])
                tag = PointTag(shape: .underline, x: x1, y: y1, x2: x2, y2: y2, label: label)
            } else {
                // Older form X1,X2,Y with Y the baseline.
                let (x1, x2) = ordered(n[0], n[1])
                tag = PointTag(shape: .underline, x: x1, y: n[2], x2: x2, y2: n[2], label: label)
            }
        case "arrow":
            guard n.count >= 4 else { return nil }
            tag = PointTag(shape: .arrow, x: n[0], y: n[1], x2: n[2], y2: n[3], label: label)
        case "cross", "check":
            guard n.count >= 2 else { return nil }
            tag = PointTag(shape: kind == "cross" ? .cross : .check, x: n[0], y: n[1], radius: max(8, n.count >= 3 ? n[2] : 18), label: label)
        case "tap", "click":
            guard n.count >= 2 else { return nil }
            tag = PointTag(shape: .tap, x: n[0], y: n[1], label: label)
        case "note":
            guard n.count >= 2, !label.isEmpty else { return nil }
            tag = PointTag(shape: .note, x: n[0], y: n[1], label: label)
        case "path", "line":
            guard n.count >= 4 else { return nil }
            let pts = Array(n.prefix(40)).prefix(n.count / 2 * 2)
            tag = PointTag(shape: .path, x: pts[0], y: pts[1], label: label, points: Array(pts))
        default:
            return nil
        }
        tag.color = color
        return tag
    }

    /// Collapses whitespace and strips markdown the bubble can't render.
    /// Removes `<did>…</did>` notes (and stray halves of them, since replies are cut into sentences).
    static func stripActionNotes(_ s: String) -> String {
        guard s.contains("did>") else { return s }
        var t = s.replacingOccurrences(of: #"(?s)<did>.*?</did>"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"<did>[^<]*"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "</did>", with: "")
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func clean(_ s: String) -> String {
        var t = stripActionNotes(s).replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "").replacingOccurrences(of: "`", with: "")
        t = t.replacingOccurrences(of: #"(?m)^\s*(#+|[-*•]|\d+\.)\s+"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespaces)
    }

    /// Text for the voice: drops kaomoji, emoji and stray symbols.
    static func speakable(_ s: String) -> String {
        var out = s
        // Kaomoji: a short parenthesized run with no letters/digits, optionally followed by a letter like "v".
        out = out.replacingOccurrences(of: #"\([^a-zA-Z0-9()]{1,14}\)[a-zA-Z]?(?=\s|$|[.,!?])"#, with: "", options: .regularExpression)
        out = String(out.unicodeScalars.filter { scalar in
            !(scalar.properties.isEmojiPresentation || (scalar.properties.isEmoji && scalar.value > 0x2000 && !scalar.properties.isASCIIHexDigit))
        }.map(Character.init))
        out = out.replacingOccurrences(of: #"[~^*_=<>|\\]+"#, with: " ", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return out.trimmingCharacters(in: .whitespaces)
    }

    static func isKaomoji(_ s: Substring) -> Bool {
        let inner = s.dropFirst().dropLast()
        guard !inner.isEmpty, inner.count <= 14 else { return false }
        return !inner.contains { $0.isLetter && $0.isASCII || $0.isNumber }
    }
}
