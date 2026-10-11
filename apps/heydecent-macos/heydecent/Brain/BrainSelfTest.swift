import Foundation

/// `-selftest brain`: the reply parser and the system prompt.
enum BrainSelfTest {
    static func run() async -> Bool {
        var ok = true
        func check(_ name: String, _ cond: Bool, _ detail: String = "") { ok = SelfTest.check(name, cond, detail) && ok }

        // Streaming in tiny pieces gives the same result as one piece.
        let reply = "found it! [[point:412,88,30|export button]] it's right up in the toolbar. click it and pick pdf (ˆ▽ˆ)"
        var a = ReplyParser()
        var eventsA = a.feed(reply)
        eventsA += a.finish()
        var b = ReplyParser()
        var eventsB: [ReplyEvent] = []
        for ch in reply { eventsB += b.feed(String(ch)) }
        eventsB += b.finish()
        check("parser: chunking doesn't change output", eventsA == eventsB, "\(eventsA.count) vs \(eventsB.count)")
        let points = eventsA.compactMap { if case .point(let p) = $0 { p } else { nil } }
        check("parser: point tag", points == [PointTag(x: 412, y: 88, radius: 30, label: "export button")])
        let segments = eventsA.compactMap { if case .segment(let s) = $0 { s } else { nil } }
        check("parser: no tag text in segments", !segments.contains { $0.display.contains("[[") || $0.display.contains("point:") })
        check("parser: sentences split", segments.count >= 3, segments.map(\.display).joined(separator: " | "))
        check("parser: kaomoji shown, not spoken", segments.last?.display.contains("(ˆ▽ˆ)") == true && segments.last?.spoken.contains("ˆ") == false,
              segments.last.map { "\($0.display) / \($0.spoken)" } ?? "")
        check("parser: raw keeps tag", a.raw == reply)

        // First words go out before the sentence ends when it's long.
        var c = ReplyParser()
        let early = c.feed("so the thing you're looking at is the activity monitor window, which shows")
        check("parser: eager first cut at comma", early.count == 1)

        // Unclosed brackets become text eventually.
        var d = ReplyParser()
        var dEvents = d.feed("use [[ brackets like this for arrays. ok?")
        dEvents += d.finish()
        let dText = dEvents.compactMap { if case .segment(let s) = $0 { s.display } else { nil } }.joined(separator: " ")
        check("parser: stray brackets kept as text", dText.contains("brackets"), dText)

        // Markdown is stripped for the bubble.
        check("parser: markdown cleaned", ReplyParser.clean("**bold** and `code`\n- item") == "bold and code item", ReplyParser.clean("**bold** and `code`\n- item"))
        check("parser: kaomoji with letter", ReplyParser.speakable("hold the keys (^_^)v") == "hold the keys")
        check("parser: decimals not split", ReplyParser.sentenceEnd(in: Substring("it costs 1.5 dollars today"), eager: false) == nil)

        // Loop extraction: travel to the target, circle it, wander off — only the circle is kept.
        var path: [CGPoint] = (0..<40).map { CGPoint(x: 100 + Double($0) * 10, y: 100) }          // travel
        let center = CGPoint(x: 560, y: 160)
        path += (0...60).map { i in
            let a = -Double.pi / 2 + Double(i) / 60 * 2.05 * .pi
            return CGPoint(x: center.x + cos(a) * 60, y: center.y + 60 + sin(a) * 40)
        }
        path += (0..<20).map { CGPoint(x: 620 + Double($0) * 8, y: 300 + Double($0) * 5) }        // wander off
        let loop = AppState.extractLoop(path) ?? []
        let lxs = loop.map(\.x)
        check("loop: keeps the circle, drops the travel", !loop.isEmpty && (lxs.min() ?? 0) > 480 && (lxs.max() ?? 999) < 640,
              "x \(Int(lxs.min() ?? -1))…\(Int(lxs.max() ?? -1)), \(loop.count) pts")
        let sweep = (0..<60).map { CGPoint(x: 100 + Double($0) * 12, y: 200 + Double($0) * 3) }
        check("loop: a straight sweep isn't a loop", AppState.extractLoop(sweep) == nil)

        let prompt = SystemPrompt.make(vocabulary: ["HeyDecent", "Tanvir"])
        check("prompt: stable", prompt == SystemPrompt.make(vocabulary: ["HeyDecent", "Tanvir"]))
        check("prompt: has point format and vocabulary", prompt.contains("[[point:X,Y,R|label]]") && prompt.contains("Tanvir"))
        return ok
    }
}
