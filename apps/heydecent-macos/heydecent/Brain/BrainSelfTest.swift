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

        // Every drawing shape parses; unknown tags are dropped.
        check("parser: box", ReplyParser.parseTag("box:300,200,100,50|settings panel")
              == PointTag(shape: .box, x: 100, y: 50, x2: 300, y2: 200, label: "settings panel"))
        check("parser: underline", ReplyParser.parseTag("underline:40,220,96|this line")
              == PointTag(shape: .underline, x: 40, y: 96, x2: 220, y2: 96, label: "this line"))
        check("parser: arrow", ReplyParser.parseTag("arrow:10,20,300,400|drag here")
              == PointTag(shape: .arrow, x: 10, y: 20, x2: 300, y2: 400, label: "drag here"))
        check("parser: circle alias", ReplyParser.parseTag("circle:5,6,7|x")?.shape == .circle)
        check("parser: unknown tag dropped", ReplyParser.parseTag("sparkle:1,2|x") == nil)
        check("parser: color", ReplyParser.parseTag("box:1,2,30,40|careful|red")?.color == "red")
        check("parser: color without label", ReplyParser.parseTag("tap:5,6|green").map { ($0.label, $0.color) } ?? ("x", nil) == ("", "green"))
        check("parser: bad color ignored", ReplyParser.parseTag("point:1,2,3|x|chartreuse")?.color == nil)
        check("parser: highlight/spotlight", ReplyParser.parseTag("highlight:1,2,30,40|x")?.shape == .highlight
              && ReplyParser.parseTag("spotlight:1,2,30,40|x")?.shape == .spotlight)
        check("parser: check/cross/tap", ReplyParser.parseTag("check:1,2,9|ok")?.shape == .check
              && ReplyParser.parseTag("cross:1,2|no")?.shape == .cross && ReplyParser.parseTag("tap:1,2")?.shape == .tap)
        check("parser: note keeps its sentence", ReplyParser.parseTag("note:10,20|save first, then quit")?.label == "save first, then quit")
        check("parser: note needs text", ReplyParser.parseTag("note:10,20") == nil)
        var mem = ReplyParser()
        var memEvents = mem.feed("nice to meet you, tanvir! [[remember:user|Name is Tanvir; builds HeyDecent]] what's up?")
        memEvents += mem.finish()
        check("parser: remember tag", memEvents.contains(.remember(file: "user", note: "Name is Tanvir; builds HeyDecent")))
        check("parser: remember not spoken", !memEvents.contains { if case .segment(let s) = $0 { s.display.contains("remember") } else { false } })
        check("parser: remember defaults to memory", ReplyParser.parseRemember("remember:launch is friday")?.file == "memory")
        // Agent hand-off: a long task survives streaming, isn't spoken, and parses the same in pieces.
        let longTask = "Compare the three most popular Mac notch apps (NotchNook, Boring Notch, Alcove): price, features, "
            + "macOS versions supported, and what reviewers on Reddit and MacRumors say about each. The user cares most "
            + "about battery use and multi-monitor support. Give a short recommendation at the end."
        let handoff = "on it, i'll have an agent dig into that. [[agent:Notch apps compared|\(longTask)]] it'll report back soon."
        var h1 = ReplyParser()
        var hEvents = h1.feed(handoff)
        hEvents += h1.finish()
        var h2 = ReplyParser()
        var hPieces: [ReplyEvent] = []
        for ch in handoff { hPieces += h2.feed(String(ch)) }
        hPieces += h2.finish()
        check("parser: agent tag", hEvents.contains(.delegate(title: "Notch apps compared", task: longTask)), "\(hEvents.count) events")
        check("parser: agent tag longer than a drawing tag", longTask.count > ReplyParser.maxTagLength)
        check("parser: agent tag chunking doesn't change output", hEvents == hPieces)
        let hText = hEvents.compactMap { if case .segment(let s) = $0 { s.display } else { nil } }.joined(separator: " ")
        check("parser: agent tag not spoken", !hText.contains("agent:") && !hText.contains("NotchNook") && hText.contains("report back"), hText)
        check("parser: agent tag without title", ReplyParser.parseAgent("agent:find the best standing desk under $400")?.title == "find the best standing desk under")
        check("parser: empty agent tag dropped", ReplyParser.parseAgent("agent: ") == nil)
        check("prompt: agent rules", SystemPrompt.make(vocabulary: []).contains("[[agent:short title|the full task]]"))
        let ctx = SystemPrompt.context(screenshot: nil, mode: .text, tourHint: nil, drewLoop: false,
                                       agentTools: "Agents can use: Brave Search (search).", agentRuns: ["- \"Desks\": still working."])
        check("context: agent tools and runs", ctx.contains("Tools you can call directly (agents get them too): Brave Search") && ctx.contains("\"Desks\": still working"), ctx)
        check("prompt: tools rules", SystemPrompt.make(vocabulary: []).contains("Never say you can't browse"))

        check("parser: path points", ReplyParser.parseTag("path:1,2,3,4,5,6,7|route")?.points == [1, 2, 3, 4, 5, 6])
        check("parser: box needs 4 numbers", ReplyParser.parseTag("box:1,2,3|x") == nil)
        var steps = ReplyParser()
        var stepEvents = steps.feed("open file [[point:80,12,20|file]] then export [[box:60,200,180,230|export]] done.")
        stepEvents += steps.finish()
        let stepTags = stepEvents.compactMap { if case .point(let p) = $0 { p.shape } else { nil } }
        check("parser: several tags in order", stepTags == [.circle, .box], "\(stepTags)")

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
