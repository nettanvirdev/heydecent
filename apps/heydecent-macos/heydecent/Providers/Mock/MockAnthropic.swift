import CoreGraphics
import Foundation
import ImageIO

/// Fake api.anthropic.com: /v1/models and /v1/messages (streaming SSE or a JSON message), with the
/// real error shapes and the per-model request rules the real API enforces.
///
/// Test hooks in the last user message: `mock:overloaded` (529 once, then success on retry),
/// `mock:ratelimit` (429), `mock:refuse` (stop_reason "refusal"), `mock:slow` (2 s to first token),
/// `mock:error` (an `event: error` mid-stream).
nonisolated enum MockAnthropic {
    static let models: [(id: String, name: String)] = AnthropicProvider.table.map { ($0.model.id, $0.model.name) }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var overloadedOnce: Set<String> = []

    static func handle(_ req: MockRequest, _ c: MockConnection) {
        // Auth first, like the real API.
        guard let key = req.header("x-api-key"), !key.isEmpty else {
            return error(c, 401, "authentication_error", "x-api-key header is required")
        }
        if key.hasPrefix("bad") || key.hasPrefix("sk-ant-invalid") {
            return error(c, 401, "authentication_error", "invalid x-api-key")
        }
        guard req.header("anthropic-version") != nil else {
            return error(c, 400, "invalid_request_error", "anthropic-version: header is required")
        }

        switch (req.method, req.path) {
        case ("HEAD", "/v1/models"), ("HEAD", "/v1/messages"):
            c.respond(405); c.finish()
        case ("GET", "/v1/models"):
            let limit = Int(req.query("limit") ?? "") ?? 20
            let data = models.prefix(max(1, limit)).map {
                ["type": "model", "id": $0.id, "display_name": $0.name, "created_at": "2026-09-01T00:00:00Z"]
            }
            c.json(200, ["data": data, "has_more": limit < models.count,
                         "first_id": data.first?["id"] ?? NSNull(), "last_id": data.last?["id"] ?? NSNull()])
        case ("POST", "/v1/messages"):
            messages(req, c)
        default:
            error(c, 404, "not_found_error", "Not found")
        }
    }

    // MARK: /v1/messages

    private static func messages(_ req: MockRequest, _ c: MockConnection) {
        guard let body = req.json else { return error(c, 400, "invalid_request_error", "There was an issue with the request body: invalid JSON") }
        guard let model = body["model"] as? String else { return error(c, 400, "invalid_request_error", "model: Field required") }
        guard models.contains(where: { $0.id == model }) else { return error(c, 404, "not_found_error", "model: \(model)") }
        guard let maxTokens = body["max_tokens"] as? Int else { return error(c, 400, "invalid_request_error", "max_tokens: Field required") }
        guard maxTokens >= 1 else { return error(c, 400, "invalid_request_error", "max_tokens: must be greater than or equal to 1") }
        guard let messages = body["messages"] as? [[String: Any]], !messages.isEmpty else {
            return error(c, 400, "invalid_request_error", "messages: at least one message is required")
        }
        if let problem = ruleViolation(model: model, body: body, req: req) ?? toolViolation(model: model, body: body, messages: messages) {
            return error(c, 400, "invalid_request_error", problem)
        }
        // Agents: tools in the request (or the agent system prompt) get a tool-use conversation.
        if body["stream"] as? Bool != true, isAgentRequest(body) {
            return agentMessage(c, model: model, body: body, messages: messages)
        }

        let last = messages.last { $0["role"] as? String == "user" } ?? [:]
        let (text, image) = userContent(last)
        let lower = text.lowercased()

        if lower.contains("mock:ratelimit") {
            return error(c, 429, "rate_limit_error", "Number of request tokens has exceeded your per-minute rate limit", headers: ["retry-after": "5"])
        }
        if lower.contains("mock:overloaded") {
            let first = lock.withLock { () -> Bool in
                if overloadedOnce.contains(text) { overloadedOnce.remove(text); return false }
                overloadedOnce.insert(text); return true
            }
            if first { return error(c, 529, "overloaded_error", "Overloaded") }
        }

        let refuse = lower.contains("mock:refuse")
        let reply = refuse ? "" : replyText(for: text, imageSize: image)
        let inputTokens = estimateInputTokens(body)
        let thinks = thinkingOn(model: model, body: body)

        if body["stream"] as? Bool == true {
            stream(c, model: model, reply: reply, refuse: refuse, maxTokens: maxTokens, inputTokens: inputTokens, thinks: thinks,
                   slow: lower.contains("mock:slow"), midError: lower.contains("mock:error"))
        } else {
            let (visible, stop, outTokens) = truncate(reply, maxTokens: maxTokens)
            var content: [[String: Any]] = []
            if thinks { content.append(["type": "thinking", "thinking": "", "signature": mockSignature]) }
            if !visible.isEmpty { content.append(["type": "text", "text": visible]) }
            if !c.sleep(0.35) { return }
            c.json(200, [
                "id": messageID(), "type": "message", "role": "assistant", "model": model, "content": content,
                "stop_reason": refuse ? "refusal" : stop, "stop_sequence": NSNull(),
                "usage": ["input_tokens": inputTokens, "output_tokens": outTokens,
                          "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0],
            ])
        }
    }

    /// The strict request rules of the real API for these models.
    private static func ruleViolation(model: String, body: [String: Any], req: MockRequest) -> String? {
        for p in ["temperature", "top_p", "top_k"] where body[p] != nil {
            return "\(p): sampling parameters are not supported for this model"
        }
        if let messages = body["messages"] as? [[String: Any]], messages.last?["role"] as? String == "assistant" {
            return "This model does not support assistant message prefill. The conversation must end with a user message."
        }
        if let thinking = body["thinking"] as? [String: Any] {
            let type = thinking["type"] as? String ?? ""
            switch type {
            case "adaptive": break
            case "enabled": return "thinking.type.enabled: budget_tokens is not supported for this model; use thinking.type.adaptive"
            case "disabled":
                if model != "claude-haiku-5-5" {
                    return model == "claude-sonnet-5-5"
                        ? "thinking.type.disabled is not supported for this model; use thinking.type.between_tools"
                        : "thinking.type.disabled is not supported for this model"
                }
            case "between_tools":
                if model != "claude-sonnet-5-5" { return "thinking.type.between_tools is not supported for this model" }
                if thinking.count > 1 { return "thinking.between_tools: Extra inputs are not permitted" }
            default: return "thinking.type: Input should be 'adaptive', 'enabled', 'disabled' or 'between_tools'"
            }
        }
        if let config = body["output_config"] as? [String: Any], let effort = config["effort"] as? String,
           !["low", "medium", "high", "xhigh", "max"].contains(effort) {
            return "output_config.effort: Input should be 'low', 'medium', 'high', 'xhigh' or 'max'"
        }
        if let fallbacks = body["fallbacks"] {
            let betas = (req.header("anthropic-beta") ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            if let s = fallbacks as? String {
                guard s == "default" else { return "fallbacks: Input should be 'default' or a list" }
                guard betas.contains("server-side-fallback-2026-07-01") else {
                    return "fallbacks: Extra inputs are not permitted (requires anthropic-beta: server-side-fallback-2026-07-01)"
                }
            } else {
                if model == "claude-haiku-5-5" { return "fallbacks: this model has no fallback models" }
                guard betas.contains("server-side-fallback-2026-06-01") else { return "fallbacks: Extra inputs are not permitted" }
            }
        }
        return nil
    }

    /// Tool-use rules: no forced tool_choice on these models, every tool_use answered by a tool_result
    /// (results first) in the next user turn, thinking blocks echoed with their signature, at most 4 cache breakpoints.
    private static func toolViolation(model: String, body: [String: Any], messages: [[String: Any]]) -> String? {
        if let type = (body["tool_choice"] as? [String: Any])?["type"] as? String, type == "any" || type == "tool",
           model != "claude-haiku-5-5" {
            return "tool_choice: type \"tool\" and \"any\" are not supported for this model."
        }
        for tool in body["tools"] as? [[String: Any]] ?? [] {
            guard let name = tool["name"] as? String, name.range(of: #"^[a-zA-Z0-9_-]{1,64}$"#, options: .regularExpression) != nil else {
                return "tools: name must match ^[a-zA-Z0-9_-]{1,64}$"
            }
            if tool["input_schema"] as? [String: Any] == nil { return "tools.\(name).input_schema: Field required" }
        }
        var breakpoints = 0
        for block in body["system"] as? [[String: Any]] ?? [] where block["cache_control"] != nil { breakpoints += 1 }
        for block in body["tools"] as? [[String: Any]] ?? [] where block["cache_control"] != nil { breakpoints += 1 }
        for (i, message) in messages.enumerated() {
            let content = message["content"] as? [[String: Any]] ?? []
            breakpoints += content.filter { $0["cache_control"] != nil }.count
            guard message["role"] as? String == "assistant" else { continue }
            for block in content where block["type"] as? String == "thinking" && block["signature"] as? String == nil {
                return "messages.\(i).content: thinking blocks must be passed back with their signature"
            }
            let ids = content.filter { $0["type"] as? String == "tool_use" }.compactMap { $0["id"] as? String }
            guard !ids.isEmpty, i + 1 < messages.count else { continue }
            let next = messages[i + 1]["content"] as? [[String: Any]] ?? []
            let resultIDs = next.filter { $0["type"] as? String == "tool_result" }.compactMap { $0["tool_use_id"] as? String }
            if let missing = ids.first(where: { !resultIDs.contains($0) }) {
                return "messages.\(i + 1): `tool_use` ids were found without `tool_result` blocks immediately after: \(missing)."
            }
            if let firstOther = next.firstIndex(where: { $0["type"] as? String != "tool_result" }), firstOther < resultIDs.count {
                return "messages.\(i + 1): tool_result blocks must come before any other content."
            }
        }
        if breakpoints > 4 { return "A maximum of 4 blocks with cache_control may be provided. Found \(breakpoints)." }
        return nil
    }

    private static func isAgentRequest(_ body: [String: Any]) -> Bool {
        if !(body["tools"] as? [Any] ?? []).isEmpty { return true }
        let system = (body["system"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
        return system.contains(AgentPrompt.marker)
    }

    /// One agent step: with tools and no results yet, call the first tool; otherwise write the report
    /// from what the tools returned.
    private static func agentMessage(_ c: MockConnection, model: String, body: [String: Any], messages: [[String: Any]]) {
        let tools = body["tools"] as? [[String: Any]] ?? []
        let last = messages.last ?? [:]
        let lastContent = last["content"] as? [[String: Any]] ?? []
        let results = lastContent.filter { $0["type"] as? String == "tool_result" }
        let firstText = userContent(messages.first ?? [:]).0
        let topic = firstText.components(separatedBy: "\n").first { $0.hasPrefix("Task: ") }
            .map { String($0.dropFirst("Task: ".count)) } ?? String(userContent(last).0.prefix(60))

        var content: [[String: Any]] = []
        if thinkingOn(model: model, body: body) {
            content.append(["type": "thinking", "thinking": "", "signature": mockSignature])
        }
        let stop: String
        if let tool = tools.first, results.isEmpty, last["role"] as? String == "user" {
            var input: [String: Any] = [:]
            let schema = tool["input_schema"] as? [String: Any] ?? [:]
            let properties = schema["properties"] as? [String: Any] ?? [:]
            for name in schema["required"] as? [String] ?? Array(properties.keys.prefix(1)) {
                let type = (properties[name] as? [String: Any])?["type"] as? String
                input[name] = type == "integer" || type == "number" ? 3 : topic
            }
            content.append(["type": "text", "text": "Let me look that up."])
            content.append(["type": "tool_use", "id": "toolu_mock_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(20).lowercased(),
                            "name": tool["name"] as? String ?? "tool", "input": input])
            stop = "tool_use"
        } else {
            let found = results.compactMap { block -> String? in
                if let s = block["content"] as? String { return s }
                return (block["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: " ")
            }
            var report = "Summary: here's the gist on \(topic.lowercased()): in demo mode i can only pretend, but the pieces are all here.\n\n## \(topic)\n\n"
            if found.isEmpty {
                report += "_No tools were available, so this is unverified._\n\n- Demo mode answers from nothing in particular.\n- Add your Anthropic key in Settings for a real report.\n"
            } else {
                report += found.map { "- Found: \(String($0.prefix(200)).replacingOccurrences(of: "\n", with: " "))" }.joined(separator: "\n")
                report += "\n\n## Sources\n\n- https://example.com/demo-source\n"
            }
            content.append(["type": "text", "text": report])
            stop = "end_turn"
        }
        if !c.sleep(0.35) { return }
        let outText = content.compactMap { $0["text"] as? String }.joined()
        c.json(200, [
            "id": messageID(), "type": "message", "role": "assistant", "model": model, "content": content,
            "stop_reason": stop, "stop_sequence": NSNull(),
            "usage": ["input_tokens": estimateInputTokens(body), "output_tokens": tokens(outText) + 20,
                      "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0],
        ])
    }

    private static func thinkingOn(model: String, body: [String: Any]) -> Bool {
        let type = (body["thinking"] as? [String: Any])?["type"] as? String
        if type == "disabled" || type == "between_tools" { return false }
        return true
    }

    /// Text of the last user message and the pixel size of its first image, if any.
    private static func userContent(_ message: [String: Any]) -> (String, CGSize?) {
        if let s = message["content"] as? String { return (s, nil) }
        var texts: [String] = []
        var size: CGSize?
        for block in message["content"] as? [[String: Any]] ?? [] {
            switch block["type"] as? String {
            case "text": if let t = block["text"] as? String { texts.append(t) }
            case "image":
                if size == nil, let src = block["source"] as? [String: Any], let b64 = src["data"] as? String {
                    size = imageSize(base64: b64) ?? CGSize(width: 1512, height: 982)
                }
            default: break
            }
        }
        return (texts.joined(separator: "\n"), size)
    }

    /// Reads just the image header for its pixel size.
    static func imageSize(base64: String) -> CGSize? {
        guard let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return CGSize(width: w, height: h)
    }

    // MARK: Replies

    /// Deterministic demo reply in the app's spoken style.
    static func replyText(for text: String, imageSize: CGSize?) -> String {
        let lower = text.lowercased()
        let words = Set(lower.split { !$0.isLetter && $0 != "'" && $0 != "’" }.map(String.init))

        if lower.contains("circled") {
            return "ooh, that circled bit? looks like something worth a closer look. in demo mode i can't really see it yet, add your anthropic key and i'll tell you for real (ˆ▽ˆ)"
        }
        let pointWords: Set<String> = ["draw", "circle", "point", "show", "where", "find", "interesting"]
        if let size = imageSize, !words.isDisjoint(with: pointWords) {
            let x = Int((size.width * 0.016).rounded())
            let y = Int((size.height * 0.017).rounded())
            let r = max(8, Int((size.width * 0.02).rounded()))
            return "found something! [[point:\(x),\(y),\(r)|apple menu]] that's the apple menu, it has sleep, restart and about this mac (ˆ▽ˆ)"
        }
        if !words.isDisjoint(with: ["hi", "hello", "hey", "hiya", "howdy"]) || lower.contains("my name is")
            || words.contains("i'm") || words.contains("i’m") || lower.contains("i am ") {
            return "hey, nice to meet you! (^‿^) i'm your little buddy up in the notch."
        }
        return "good question! i'm in demo mode right now, so i can only give you pretend answers, but add your anthropic key in settings and i'll really dig into it."
    }

    /// Splits a reply into stream deltas of 1–3 words (spaces kept, so they concatenate exactly).
    static func deltas(_ reply: String) -> [String] {
        var pieces: [String] = []
        var current = ""
        var wordsInPiece = 0
        var target = 1
        var i = 0
        for ch in reply {
            current.append(ch)
            if ch == " " {
                wordsInPiece += 1
                if wordsInPiece >= target {
                    pieces.append(current)
                    current = ""
                    wordsInPiece = 0
                    i += 1
                    target = [1, 3, 2, 2, 1, 3][i % 6]
                }
            }
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }

    private static func tokens(_ s: String) -> Int { max(1, Int((Double(s.count) / 3.6).rounded(.up))) }

    private static func truncate(_ reply: String, maxTokens: Int) -> (String, String, Int) {
        var out = ""
        var used = 0
        for piece in deltas(reply) {
            let t = tokens(piece)
            if used + t > maxTokens { return (out, "max_tokens", used) }
            out += piece
            used += t
        }
        return (out, "end_turn", max(used, 1))
    }

    private static func estimateInputTokens(_ body: [String: Any]) -> Int {
        var chars = 0
        var images = 0
        for s in body["system"] as? [[String: Any]] ?? [] { chars += (s["text"] as? String)?.count ?? 0 }
        if let s = body["system"] as? String { chars += s.count }
        for m in body["messages"] as? [[String: Any]] ?? [] {
            if let s = m["content"] as? String { chars += s.count }
            for b in m["content"] as? [[String: Any]] ?? [] {
                if let t = b["text"] as? String { chars += t.count }
                if b["type"] as? String == "image" { images += 1 }
            }
        }
        return max(1, chars / 4) + images * 1_600
    }

    private static let mockSignature = "EqQBCkgIARABGAIiQMockSignatureNotARealOne"
    private static func messageID() -> String { "msg_mock_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(20).lowercased() }

    // MARK: SSE

    private static func stream(_ c: MockConnection, model: String, reply: String, refuse: Bool, maxTokens: Int,
                               inputTokens: Int, thinks: Bool, slow: Bool, midError: Bool) {
        func event(_ name: String, _ object: [String: Any]) {
            c.send("event: \(name)\ndata: \(String(decoding: HTTP.jsonData(object), as: UTF8.self))\n\n")
        }
        c.respond(200, headers: ["content-type": "text/event-stream; charset=utf-8", "cache-control": "no-cache"])
        guard c.sleep(slow ? 0.15 : 0.12) else { return }
        event("message_start", ["type": "message_start", "message": [
            "id": messageID(), "type": "message", "role": "assistant", "model": model, "content": [],
            "stop_reason": NSNull(), "stop_sequence": NSNull(),
            "usage": ["input_tokens": inputTokens, "output_tokens": 1, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0],
        ] as [String: Any]])
        event("ping", ["type": "ping"])

        var index = 0
        if thinks {
            // Omitted-display thinking: an empty thinking block with only a signature.
            event("content_block_start", ["type": "content_block_start", "index": index,
                                          "content_block": ["type": "thinking", "thinking": "", "signature": ""]])
            guard c.sleep(0.05) else { return }
            event("content_block_delta", ["type": "content_block_delta", "index": index,
                                          "delta": ["type": "signature_delta", "signature": mockSignature]])
            event("content_block_stop", ["type": "content_block_stop", "index": index])
            index += 1
        }
        guard c.sleep(slow ? 1.85 : 0.23) else { return } // ≈350 ms (2 s with mock:slow) to the first text

        var stop = refuse ? "refusal" : "end_turn"
        var used = 0
        if !reply.isEmpty {
            event("content_block_start", ["type": "content_block_start", "index": index,
                                          "content_block": ["type": "text", "text": ""]])
            for (n, piece) in deltas(reply).enumerated() {
                let t = tokens(piece)
                if used + t > maxTokens { stop = "max_tokens"; break }
                used += t
                if n > 0, !c.sleep(0.03) { return }
                event("content_block_delta", ["type": "content_block_delta", "index": index,
                                              "delta": ["type": "text_delta", "text": piece]])
                if midError && n == 3 {
                    event("error", ["type": "error", "error": ["type": "overloaded_error", "message": "Overloaded"]])
                    c.finish()
                    return
                }
            }
            event("content_block_stop", ["type": "content_block_stop", "index": index])
        }
        event("message_delta", ["type": "message_delta",
                                "delta": ["stop_reason": stop, "stop_sequence": NSNull()],
                                "usage": ["output_tokens": max(used, 1)]])
        event("message_stop", ["type": "message_stop"])
        c.finish()
    }

    // MARK: Errors

    private static func error(_ c: MockConnection, _ status: Int, _ type: String, _ message: String, headers: [String: String] = [:]) {
        c.json(status, ["type": "error", "error": ["type": type, "message": message],
                        "request_id": "req_mock_\(UUID().uuidString.prefix(8).lowercased())"], headers: headers)
    }
}
