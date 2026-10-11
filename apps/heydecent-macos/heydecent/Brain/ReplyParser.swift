import Foundation

/// A place on screen the brain wants to point at, in screenshot pixels.
nonisolated struct PointTag: Equatable, Sendable {
    var x: Double
    var y: Double
    var radius: Double
    var label: String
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
                    if let tag = Self.parseTag(body) { events.append(.point(tag)) }
                    buffer = String(buffer[close.upperBound...])
                    continue
                }
                if buffer.distance(from: open.lowerBound, to: buffer.endIndex) > Self.maxTagLength || final {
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

    static func parseTag(_ body: String) -> PointTag? {
        // point:X,Y,R|label
        let trimmed = body.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("point:") else { return nil }
        let rest = trimmed.dropFirst("point:".count)
        let parts = rest.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        let numbers = parts[0].split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard numbers.count >= 2, let x = numbers[0], let y = numbers[1] else { return nil }
        let r = numbers.count >= 3 ? (numbers[2] ?? 40) : 40
        let label = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
        return PointTag(x: x, y: y, radius: max(8, r), label: String(label.prefix(40)))
    }

    /// Collapses whitespace and strips markdown the bubble can't render.
    static func clean(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "").replacingOccurrences(of: "`", with: "")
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
