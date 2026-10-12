import Foundation

/// `-selftest agents`: agent runs end to end against the in-process mock API (no network), with a
/// fake tool: the tool_use → tool_result round trip, request rules, follow-ups, stop, failures,
/// persistence and the hand-off into the main session. `-selftest agents-live` does one small real run.
enum AgentSelfTest {
    /// Tool inputs the fake tools received.
    nonisolated final class CallLog: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [Data] = []
        func add(_ data: Data) { lock.withLock { items.append(data) } }
        var inputs: [Data] { lock.withLock { items } }
    }

    nonisolated static let searchTool = AgentTool(
        serverID: UUID(), serverName: "Test Search", name: "search", qualifiedName: "test__search",
        description: "Searches the web.",
        inputSchema: Data(#"{"type":"object","properties":{"query":{"type":"string"}},"required":["query"]}"#.utf8),
        readOnly: true)

    static func source(_ log: CallLog, delay: Double = 0) -> ToolSource {
        ToolSource(tools: { [searchTool] }, call: { _, input in
            log.add(input)
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            return ToolCallResult(text: "HeyDecent launched on October 1, 2026. Source: https://example.com/heydecent", isError: false)
        })
    }

    static func run() async -> Bool {
        var ok = true
        func check(_ name: String, _ cond: Bool, _ detail: String = "") { ok = SelfTest.check(name, cond, detail) && ok }

        AgentRunner.announces = false
        let runner = AgentRunner.shared
        let store = SessionStore.shared
        let mock = AgentClient(key: "sk-ant-mock", session: MockAPI.session)

        // Old files still load.
        let legacy = #"{"id":"6F1C2D3E-0000-4000-8000-000000000001","kind":"main","title":"Main","created":"2026-10-01T10:00:00Z","updated":"2026-10-01T10:05:00Z","entries":[{"id":"6F1C2D3E-0000-4000-8000-000000000002","role":"user","text":"hi","wire":"hi","date":"2026-10-01T10:00:00Z","via":"voice","compacted":false}],"summary":"","compactions":0}"#
        let decoded = try? SessionStore.decoder.decode(ChatSession.self, from: Data(legacy.utf8))
        check("sessions: legacy main.json decodes", decoded?.entries.first?.role == .user && decoded?.status == .idle && decoded?.wire == nil)

        // Helpers.
        let late = AgentRunner.split("Converting the timestamp: it's 1:54 AM.\n\nSummary: It's 55 degrees in New York.\n\n## Weather\n- 55F")
        SelfTest.check("agents: summary found below thinking-out-loud", late.summary == "It's 55 degrees in New York." && late.report.hasPrefix("## Weather"), late.summary)
        let split = AgentRunner.split("Summary: it launched on oct 1.\n\n## HeyDecent\n- fact")
        check("report: summary line split off", split.summary == "it launched on oct 1." && split.report.hasPrefix("## HeyDecent"), "\(split)")
        check("report: no summary line → first sentence", AgentRunner.split("It works. More here.").summary == "It works.")
        var wire: [[String: Any]] = [["role": "user", "content": [["type": "text", "text": "go"]]],
                                     ["role": "assistant", "content": [["type": "tool_use", "id": "t1", "name": "x", "input": [:]]]]]
        AgentRunner.appendUser(&wire, blocks: [["type": "text", "text": "more"]])
        let repaired = wire.last?["content"] as? [[String: Any]] ?? []
        check("wire: dangling tool_use gets an error result first", repaired.first?["tool_use_id"] as? String == "t1" && repaired.last?["text"] as? String == "more")
        check("tool line: query shown", AgentRunner.inputSummary(["query": "notch apps", "count": 3]) == "notch apps")

        // A full run with one tool round trip.
        MockAPI.clearCaptured()
        let log = CallLog()
        let id = runner.start(title: "HeyDecent launch", task: "When did HeyDecent launch? Cite sources.", model: "claude-sonnet-5-5",
                              tools: source(log), client: mock)
        check("run: shows as running", runner.isRunning(id) && store.session(id)?.status == .running)
        await runner.wait(id)
        let s = store.session(id)
        check("run: done", s?.status == .done, "\(String(describing: s?.status)) \(s?.error ?? "")")
        check("run: tool called with the query", log.inputs.count == 1 && (HTTP.json(log.inputs.first ?? Data())?["query"] as? String)?.isEmpty == false)
        let toolLine = s?.entries.first { $0.role == .tool }
        check("run: tool call in transcript with its result", toolLine?.tool == "test__search" && toolLine?.detail?.contains("October 1") == true && toolLine?.isError == false)
        check("run: report and summary", s?.report?.contains("Found:") == true && !(s?.reportSummary ?? "").isEmpty, s?.reportSummary ?? "")
        check("run: final report in transcript", s?.entries.last?.role == .assistant && s?.entries.last?.text.contains("Sources") == true)
        check("run: counts tool calls and tokens", s?.toolCalls == 1 && (s?.tokensUsed ?? 0) > 0)

        let requests = MockAPI.captured(path: "/v1/messages")
        check("wire: two requests", requests.count == 2, "\(requests.count)")
        if requests.count == 2, let first = requests[0].json, let second = requests[1].json {
            let tools = first["tools"] as? [[String: Any]] ?? []
            check("wire: tools sent by qualified name with schema", tools.first?["name"] as? String == "test__search" && tools.first?["input_schema"] is [String: Any])
            check("wire: Sonnet thinking between_tools, effort medium", (first["thinking"] as? [String: Any])?["type"] as? String == "between_tools"
                  && (first["output_config"] as? [String: Any])?["effort"] as? String == "medium")
            check("wire: server fallbacks + beta header", first["fallbacks"] as? String == "default"
                  && requests[0].headers["anthropic-beta"]?.contains(AnthropicProvider.fallbackBeta) == true)
            check("wire: no forced tool_choice, not streamed", first["tool_choice"] == nil && first["stream"] == nil)
            check("wire: system cached", ((first["system"] as? [[String: Any]])?.first?["cache_control"]) != nil)
            let msgs = second["messages"] as? [[String: Any]] ?? []
            let assistant = msgs.count > 1 ? msgs[1]["content"] as? [[String: Any]] ?? [] : []
            let use = assistant.first { $0["type"] as? String == "tool_use" }
            let results = msgs.count > 2 ? msgs[2]["content"] as? [[String: Any]] ?? [] : []
            check("wire: assistant turn echoed with its tool_use", msgs.count == 3 && use != nil)
            check("wire: tool_result answers the tool_use id", results.first?["type"] as? String == "tool_result"
                  && results.first?["tool_use_id"] as? String == use?["id"] as? String)
            check("wire: last block cached, older ones not", results.last?["cache_control"] != nil
                  && !(msgs.first?["content"] as? [[String: Any]] ?? []).contains { $0["cache_control"] != nil })
            check("wire: first message has the task and date", ((msgs.first?["content"] as? [[String: Any]])?.first?["text"] as? String)?.contains("Task: HeyDecent launch") == true)
        }

        // Hand-off into the main session.
        let posted = store.main.entries.last
        check("main: report posted for later turns", posted?.role == .assistant && posted?.text.hasPrefix("Finished research: HeyDecent launch") == true
              && posted?.wire.contains("<agent_report") == true)
        check("main: context line for the run", runner.contextLines().contains { $0.contains("HeyDecent launch") && $0.contains("finished") })

        // Saved to its own file.
        store.flush()
        let file = SessionStore.url(for: id)
        let onDisk = (try? Data(contentsOf: file)).flatMap { try? SessionStore.decoder.decode(ChatSession.self, from: $0) }
        check("sessions: saved as <uuid>.json", onDisk?.status == .done && onDisk?.kind == .temporary && onDisk?.wire?.contains("tool_use") == true)

        // Follow-up continues the same conversation.
        runner.followUp(id, text: "Anything newer?", tools: source(log), client: mock)
        await runner.wait(id)
        let wireAfter = AgentRunner.decodeWire(store.session(id)?.wire)
        let roles = wireAfter.compactMap { $0["role"] as? String }
        check("follow-up: done and appended", store.session(id)?.status == .done && wireAfter.count == 8, "\(wireAfter.count)")
        check("follow-up: roles alternate", zip(roles, roles.dropFirst()).allSatisfy { $0 != $1 })

        // Opus thinks: its thinking blocks must go back unchanged (the mock 400s otherwise).
        MockAPI.clearCaptured()
        let opus = runner.start(title: "Opus run", task: "Compare two notch apps.", model: "claude-opus-5-5", tools: source(log), client: mock)
        await runner.wait(opus)
        check("opus: done with thinking echoed", store.session(opus)?.status == .done, store.session(opus)?.error ?? "")
        let opusFirst = MockAPI.captured(path: "/v1/messages").first?.json
        check("opus: no thinking param, effort medium", opusFirst?["thinking"] == nil && (opusFirst?["output_config"] as? [String: Any])?["effort"] as? String == "medium")

        // No tools: answers from knowledge, marked unverified.
        MockAPI.clearCaptured()
        let bare = runner.start(title: "No tools", task: "What is a notch?", model: "claude-sonnet-5-5",
                                tools: ToolSource(tools: { [] }, call: { _, _ in .error("none") }), client: mock)
        await runner.wait(bare)
        let bareRequest = MockAPI.captured(path: "/v1/messages").first?.json
        check("no tools: done, unverified", store.session(bare)?.status == .done && store.session(bare)?.report?.contains("unverified") == true)
        check("no tools: no tools field, told so", bareRequest?["tools"] == nil
              && String(decoding: HTTP.jsonData(bareRequest ?? [:]), as: UTF8.self).contains("You have no tools"))

        // Stop while a tool is running, then pick it up again.
        let slow = runner.start(title: "Slow", task: "Take your time.", model: "claude-sonnet-5-5", tools: source(log, delay: 6), client: mock)
        try? await Task.sleep(for: .milliseconds(900))
        let stopAt = Date()
        runner.stop(slow)
        await runner.wait(slow)
        check("stop: stops promptly", store.session(slow)?.status == .stopped && Date().timeIntervalSince(stopAt) < 2,
              "\(String(describing: store.session(slow)?.status)) after \(Date().timeIntervalSince(stopAt))s")
        check("stop: running tool line closed", store.session(slow)?.entries.contains { $0.role == .tool && $0.isError == true } == true)
        runner.followUp(slow, text: "Go on.", tools: source(log), client: mock)
        await runner.wait(slow)
        check("stop: follow-up after stop repairs the wire", store.session(slow)?.status == .done, store.session(slow)?.error ?? "")

        // A failed run says why.
        let broken = runner.start(title: "Broken", task: "x", model: "claude-nope-1", tools: source(log), client: mock)
        await runner.wait(broken)
        check("fail: unknown model fails with a message", store.session(broken)?.status == .failed && store.session(broken)?.error?.contains("claude-nope-1") == true,
              store.session(broken)?.error ?? "")

        // Newest first; delete removes the file.
        check("sessions: newest first", store.temporary.first?.id == broken)
        store.flush()
        runner.delete(id)
        check("sessions: delete removes session and file", store.session(id) == nil && !FileManager.default.fileExists(atPath: file.path))
        return ok
    }

    /// One small run against the real API with a fake tool (needs an Anthropic key in the Keychain).
    static func live() async -> Bool {
        guard let key = KeyStore.shared.key(for: .anthropic) else {
            return SelfTest.check("live agent: needs an Anthropic key", false)
        }
        AgentRunner.announces = false
        let log = CallLog()
        let tool = AgentTool(serverID: UUID(), serverName: "Facts", name: "lookup", qualifiedName: "facts__lookup",
                             description: "Looks up a fact about HeyDecent in its internal fact sheet. Input: a short query.",
                             inputSchema: Data(#"{"type":"object","properties":{"query":{"type":"string","description":"What to look up"}},"required":["query"]}"#.utf8),
                             readOnly: true)
        let source = ToolSource(tools: { [tool] }, call: { _, input in
            log.add(input)
            return ToolCallResult(text: "HeyDecent fact sheet: launched October 1, 2026; lives in the Mac notch; made by a tiny team. Source: https://example.com/heydecent-facts", isError: false)
        })
        let runner = AgentRunner.shared
        let id = runner.start(title: "HeyDecent launch date",
                              task: "Use the facts lookup tool to find when HeyDecent launched. Keep the report to three lines.",
                              model: AgentRunner.defaultModelID, tools: source, client: AgentClient(key: key, session: AgentClient.realSession))
        await runner.wait(id)
        let s = SessionStore.shared.session(id)
        var ok = SelfTest.check("live agent: done", s?.status == .done, s?.error ?? "")
        ok = SelfTest.check("live agent: used the tool", !log.inputs.isEmpty, "\(log.inputs.count) calls") && ok
        ok = SelfTest.check("live agent: summary + report", !(s?.reportSummary ?? "").isEmpty && !(s?.report ?? "").isEmpty,
                            "summary: \(s?.reportSummary ?? "")") && ok
        return ok
    }
}
