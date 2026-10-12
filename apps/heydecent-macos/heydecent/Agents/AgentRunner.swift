import Foundation
import Observation

/// Where an agent's tools come from. The app uses the registry; self-tests pass their own.
nonisolated struct ToolSource: Sendable {
    var tools: @Sendable () async -> [AgentTool]
    var call: @Sendable (AgentTool, Data) async -> ToolCallResult

    static let registry = ToolSource(
        tools: { await ToolRegistry.shared.agentTools() },
        call: { tool, input in await ToolRegistry.shared.call(tool, input: input) }
    )
}

/// Runs agent tasks in the background, each in its own temporary session: Claude with tools,
/// in one go and without asking, until it writes its report. Then tells the main session.
@MainActor
@Observable
final class AgentRunner {
    static let shared = AgentRunner()

    static let maxIterations = 40
    /// Tokens (input incl. cache + output) one run may use before it's asked to wrap up.
    static let tokenBudget = 3_000_000
    /// Longest tool result sent to the model, and shown in the transcript.
    static let maxResultChars = 40_000
    static let maxDisplayChars = 2_000
    /// Speak / show a hint when a run finishes (off in self-tests).
    static var announces = true

    /// The model agents run on (persisted as `agents.model`).
    var modelID: String {
        didSet { UserDefaults.standard.set(modelID, forKey: "agents.model") }
    }
    static let defaultModelID = "claude-sonnet-5-5"
    var models: [LLMModel] { AnthropicProvider.table.map(\.model) }

    @ObservationIgnored private var runs: [UUID: Task<Void, Never>] = [:]
    /// Sessions with a run in flight (observable, for the UI).
    private(set) var running: Set<UUID> = []

    private var store: SessionStore { SessionStore.shared }

    private init() {
        let saved = UserDefaults.standard.string(forKey: "agents.model") ?? Self.defaultModelID
        modelID = AnthropicProvider.config(for: saved) == nil ? Self.defaultModelID : saved
    }

    // MARK: Starting and stopping

    /// Starts a new agent session on `task` and returns its id.
    @discardableResult
    func start(title: String, task: String, model: String? = nil, tools: ToolSource = .registry, client: AgentClient? = nil) -> UUID {
        let cleanTitle = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        let session = store.createTemporary(title: cleanTitle.isEmpty ? "Research" : cleanTitle, task: task)
        launch(session.id, text: task, firstTurn: true, model: model, tools: tools, client: client)
        return session.id
    }

    /// Continues a finished (or stopped) session with a new message from the user.
    func followUp(_ id: UUID, text: String, model: String? = nil, tools: ToolSource = .registry, client: AgentClient? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, runs[id] == nil, store.session(id) != nil else { return }
        launch(id, text: trimmed, firstTurn: false, model: model, tools: tools, client: client)
    }

    func stop(_ id: UUID) {
        runs[id]?.cancel()
    }

    /// Stops the run (if any) and deletes the session and its file.
    func delete(_ id: UUID) {
        runs.removeValue(forKey: id)?.cancel()
        running.remove(id)
        store.deleteSession(id)
    }

    func isRunning(_ id: UUID) -> Bool { running.contains(id) }

    /// Waits for the session's current run to end (self-tests).
    func wait(_ id: UUID) async {
        await runs[id]?.value
    }

    private func launch(_ id: UUID, text: String, firstTurn: Bool, model: String?, tools: ToolSource, client: AgentClient?) {
        // A follow-up stays on the session's model (thinking blocks only replay on the model that wrote them).
        let model = model ?? (firstTurn ? nil : store.session(id)?.model) ?? modelID
        let client = client ?? AgentClient.live(key: ProviderSettings.shared.key(for: .anthropic))
        store.updateSession(id) {
            $0.status = .running
            $0.error = nil
            $0.finishedAt = nil
            $0.model = model
            $0.entries.append(ChatEntry(role: .user, text: text, wire: "", via: "text"))
        }
        running.insert(id)
        runs[id] = Task { [weak self] in
            await self?.run(id, text: text, firstTurn: firstTurn, model: model, tools: tools, client: client)
            self?.runs[id] = nil
            self?.running.remove(id)
        }
    }

    // MARK: The loop

    private func run(_ id: UUID, text: String, firstTurn: Bool, model: String, tools source: ToolSource, client: AgentClient) async {
        guard let session = store.session(id) else { return }
        var messages = Self.decodeWire(session.wire)
        let tools = await source.tools()
        let byName = Dictionary(tools.map { ($0.qualifiedName, $0) }, uniquingKeysWith: { a, _ in a })
        let definitions = tools.map(AgentClient.definition)
        let prompt = firstTurn ? AgentPrompt.firstMessage(title: session.title, task: text, tools: tools) : text
        Self.appendUser(&messages, blocks: [["type": "text", "text": prompt]])

        let system = AgentPrompt.system
        let memory = AgentPrompt.memory()
        var tokens = session.tokensUsed
        var wrappingUp = false
        var continuations = 0
        var finalText = ""

        func save() {
            let wire = Self.encodeWire(messages)
            store.updateSession(id) {
                $0.wire = wire
                $0.tokensUsed = tokens
            }
        }

        do {
            for iteration in 1...Self.maxIterations {
                try Task.checkCancellation()
                let (json, betas) = AgentClient.body(model: model, system: system, memory: memory, tools: definitions, messages: messages)
                let data = try await client.send(body: HTTP.jsonData(json), betas: betas)
                try Task.checkCancellation()
                guard let response = HTTP.json(data) else { throw ProviderError.network("The reply wasn't JSON.") }
                let content = response["content"] as? [[String: Any]] ?? []
                let stop = response["stop_reason"] as? String
                tokens += Self.tokens(in: response["usage"] as? [String: Any])

                // The whole assistant turn goes back unchanged (thinking and tool_use blocks too).
                messages.append(["role": "assistant", "content": content])
                let said = content.filter { $0["type"] as? String == "text" }
                    .compactMap { $0["text"] as? String }.joined(separator: "\n\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let uses = content.filter { $0["type"] as? String == "tool_use" }

                switch stop {
                case "tool_use" where !uses.isEmpty:
                    if !said.isEmpty { record(id, .assistant, said) }
                    var results = await runTools(uses, session: id, byName: byName, source: source)
                    try Task.checkCancellation()
                    let late = iteration >= Self.maxIterations - 2 || tokens > Self.tokenBudget
                    if late, !wrappingUp {
                        wrappingUp = true
                        results.append(["type": "text", "text": "You're out of steps for this task. Don't call any more tools: write your final answer now, with what you have, in the usual shape (Summary line, then the report). Say what's still unverified."])
                    }
                    messages.append(["role": "user", "content": results])
                    save()
                    continue
                case "pause_turn":
                    if !said.isEmpty { record(id, .assistant, said) }
                    save()
                    continue
                case "max_tokens" where continuations < 2:
                    continuations += 1
                    if uses.isEmpty {
                        finalText += said
                        messages.append(["role": "user", "content": [["type": "text", "text": "You hit the output limit. Continue exactly where you stopped, without repeating anything."]]])
                    } else {
                        if !said.isEmpty { record(id, .assistant, said) }
                        let cut: [[String: Any]] = uses.map {
                            ["type": "tool_result", "tool_use_id": $0["id"] as? String ?? "", "content": "Your output was cut off before this call finished. Make it again, smaller.", "is_error": true]
                        }
                        messages.append(["role": "user", "content": cut])
                    }
                    save()
                    continue
                case "refusal":
                    save()
                    throw AgentFailure.declined
                default:
                    finalText += said
                    save()
                }
                break
            }
            if finalText.isEmpty, let last = messages.last, last["role"] as? String != "assistant" || Self.hasToolUse(last) {
                throw AgentFailure.outOfSteps
            }
            finish(id, text: finalText)
        } catch {
            save()
            if error is CancellationError || (error as? ProviderError) == .cancelled || Task.isCancelled {
                store.updateSession(id) {
                    $0.status = .stopped
                    $0.finishedAt = Date()
                    $0.entries.append(ChatEntry(role: .note, text: "Stopped", wire: ""))
                    Self.closeRunningTools(&$0)
                }
                return
            }
            let message: String
            if let failure = error as? AgentFailure { message = failure.message }
            else { message = (error as? ProviderError)?.userMessage ?? error.localizedDescription }
            fail(id, message)
        }
    }

    /// Runs every tool call of one assistant turn at once; returns the `tool_result` blocks in order.
    private func runTools(_ uses: [[String: Any]], session id: UUID, byName: [String: AgentTool], source: ToolSource) async -> [[String: Any]] {
        var calls: [(useID: String, name: String, input: Data, entry: UUID)] = []
        for use in uses {
            let name = use["name"] as? String ?? ""
            let input = use["input"] as? [String: Any] ?? [:]
            let entry = ChatEntry(role: .tool, text: Self.inputSummary(input), wire: "", tool: name)
            calls.append((use["id"] as? String ?? "", name, HTTP.jsonData(input), entry.id))
            store.updateSession(id) {
                $0.entries.append(entry)
                $0.toolCalls += 1
            }
        }
        let results = await withTaskGroup(of: (Int, ToolCallResult).self) { group in
            for (i, call) in calls.enumerated() {
                let tool = byName[call.name]
                let input = call.input
                let name = call.name
                group.addTask {
                    guard let tool else { return (i, .error("There's no tool named \(name).")) }
                    return (i, await source.call(tool, input))
                }
            }
            var out = [ToolCallResult?](repeating: nil, count: calls.count)
            for await (i, result) in group { out[i] = result }
            return out.map { $0 ?? .error("No result.") }
        }
        // Stopped meanwhile: the results won't be used.
        if Task.isCancelled { return [] }
        var blocks: [[String: Any]] = []
        for (call, result) in zip(calls, results) {
            var text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { text = "(no output)" }
            if text.count > Self.maxResultChars {
                text = String(text.prefix(Self.maxResultChars)) + "\n…(cut: the result was \(text.count) characters)"
            }
            var block: [String: Any] = ["type": "tool_result", "tool_use_id": call.useID, "content": text]
            if result.isError { block["is_error"] = true }
            blocks.append(block)
            let shown = text.count > Self.maxDisplayChars ? String(text.prefix(Self.maxDisplayChars)) + "…" : text
            store.updateSession(id) { s in
                if let i = s.entries.firstIndex(where: { $0.id == call.entry }) {
                    s.entries[i].detail = shown
                    s.entries[i].isError = result.isError
                }
            }
        }
        return blocks
    }

    private func record(_ id: UUID, _ role: ChatEntry.Role, _ text: String) {
        store.updateSession(id) { $0.entries.append(ChatEntry(role: role, text: text, wire: "")) }
    }

    // MARK: Finishing

    private func finish(_ id: UUID, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let (summary, report) = Self.split(trimmed.isEmpty ? "The agent finished without writing a report." : trimmed)
        let watching = Self.announces && AppState.shared.notchMode == .home && AppState.shared.homeRoute == .session(id)
        store.updateSession(id) {
            $0.status = .done
            $0.finishedAt = Date()
            $0.report = report
            $0.reportSummary = summary
            $0.unread = !watching
            $0.entries.append(ChatEntry(role: .assistant, text: trimmed.isEmpty ? report : trimmed, wire: ""))
        }
        guard let session = store.session(id) else { return }
        // The main AI sees the result in later turns and can answer follow-ups about it.
        let wire = """
        [Agent work finished: \(session.title)]
        <agent_report title="\(session.title)">
        Summary: \(summary)

        \(Self.trim(report, to: 8_000))
        </agent_report>
        """
        store.appendToMain(ChatEntry(role: .assistant, text: "Finished research: \(session.title) — \(summary)", wire: wire))
        announce("your research on \(session.title.lowercased()) is ready (ˆ▽ˆ)")
    }

    private func fail(_ id: UUID, _ message: String) {
        store.updateSession(id) {
            $0.status = .failed
            $0.finishedAt = Date()
            $0.error = message
            $0.unread = true
            $0.entries.append(ChatEntry(role: .note, text: "Couldn't finish: \(message)", wire: ""))
            Self.closeRunningTools(&$0)
        }
        if let session = store.session(id) {
            store.appendToMain(ChatEntry(role: .note, text: "Agent work failed: \(session.title)", wire: ""))
            announce("your research on \(session.title.lowercased()) hit a snag. it's in the chat")
        }
    }

    /// Tool lines still spinning when a run ends.
    private static func closeRunningTools(_ session: inout ChatSession) {
        for i in session.entries.indices where session.entries[i].role == .tool && session.entries[i].detail == nil {
            session.entries[i].detail = "Stopped before it finished."
            session.entries[i].isError = true
        }
    }

    /// A hint by the cursor (spoken when replies are spoken), once nothing else is going on.
    private func announce(_ line: String) {
        guard Self.announces else { return }
        Task {
            let app = AppState.shared
            for _ in 0..<180 {
                if app.phase == .main, app.voice == .idle, !app.dictationActive, app.notchMode != .textMode { break }
                try? await Task.sleep(for: .seconds(1))
            }
            guard app.phase == .main, app.voice == .idle else { return }
            if app.voiceReplies, ProviderSettings.shared.voiceAvailable {
                app.speak(line)
            } else {
                CursorModel.shared.say(line, hold: 5)
            }
        }
    }

    // MARK: Context for the main AI

    /// One line per agent run that's going or finished in the last day, newest first.
    func contextLines(limit: Int = 4) -> [String] {
        let dayAgo = Date().addingTimeInterval(-86_400)
        let recent = store.temporary.filter { $0.status == .running || ($0.finishedAt ?? .distantPast) > dayAgo }.prefix(limit)
        return recent.map { s in
            let ago = Self.ago(s.status == .running ? s.updated : s.finishedAt ?? s.updated)
            switch s.status {
            case .running:
                return "- \"\(s.title)\": still working (\(s.toolCalls) tool calls so far, started \(Self.ago(s.created)))."
            case .done:
                return "- \"\(s.title)\": finished \(ago). Summary: \(s.reportSummary ?? "")"
            case .failed:
                return "- \"\(s.title)\": failed \(ago) (\(s.error ?? "error"))."
            case .stopped:
                return "- \"\(s.title)\": stopped by the user \(ago)."
            case .idle:
                return "- \"\(s.title)\": not started."
            }
        }
    }

    // MARK: Helpers

    nonisolated static func ago(_ date: Date) -> String {
        let minutes = Int(Date().timeIntervalSince(date) / 60)
        if minutes < 1 { return "just now" }
        if minutes < 60 { return "\(minutes) min ago" }
        return "\(minutes / 60) h ago"
    }

    /// The `Summary: …` line → (summary, what follows it). Agents sometimes think out loud before it
    /// ("Converting the timestamp…"), so it's looked for on any line and what comes before is dropped.
    /// Without one, the first sentence is the summary.
    nonisolated static func split(_ text: String) -> (summary: String, report: String) {
        var lines = text.components(separatedBy: "\n")
        func bare(_ line: String) -> String {
            line.trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: #"^#+\s*"#, with: "", options: .regularExpression)
        }
        if let i = lines.firstIndex(where: { bare($0).lowercased().hasPrefix("summary:") }) {
            let summary = bare(lines[i]).dropFirst("summary:".count).trimmingCharacters(in: .whitespaces)
            lines.removeSubrange(...i)
            let report = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return (summary, report.isEmpty ? summary : report)
        }
        let plain = ReplyParser.clean(text)
        let end = ReplyParser.sentenceEnd(in: Substring(plain), eager: false) ?? plain.endIndex
        return (String(plain[..<end].prefix(240)).trimmingCharacters(in: .whitespaces), text)
    }

    nonisolated static func trim(_ text: String, to limit: Int) -> String {
        text.count <= limit ? text : String(text.prefix(limit)) + "\n…(report cut here)"
    }

    /// A short line for a tool call's input: the query, URL or path when there is one.
    nonisolated static func inputSummary(_ input: [String: Any]) -> String {
        for key in ["query", "q", "url", "urls", "search", "prompt", "path", "question", "topic", "name", "id"] {
            if let s = input[key] as? String, !s.isEmpty { return String(s.prefix(140)) }
            if let a = input[key] as? [String], !a.isEmpty { return String(a.joined(separator: ", ").prefix(140)) }
        }
        if input.isEmpty { return "" }
        let json = String(decoding: HTTP.jsonData(input), as: UTF8.self)
        return json.count > 140 ? String(json.prefix(140)) + "…" : json
    }

    nonisolated static func tokens(in usage: [String: Any]?) -> Int {
        guard let usage else { return 0 }
        return ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens", "output_tokens"]
            .compactMap { usage[$0] as? Int }.reduce(0, +)
    }

    nonisolated static func hasToolUse(_ message: [String: Any]) -> Bool {
        (message["content"] as? [[String: Any]] ?? []).contains { $0["type"] as? String == "tool_use" }
    }

    /// Adds a user turn that keeps the conversation valid: tool calls left without results (a run
    /// that was stopped) get error results first, and a trailing user turn is extended, not repeated.
    nonisolated static func appendUser(_ messages: inout [[String: Any]], blocks: [[String: Any]]) {
        guard let last = messages.last else {
            messages.append(["role": "user", "content": blocks])
            return
        }
        if last["role"] as? String == "assistant" {
            let missing: [[String: Any]] = (last["content"] as? [[String: Any]] ?? [])
                .filter { $0["type"] as? String == "tool_use" }
                .map { ["type": "tool_result", "tool_use_id": $0["id"] as? String ?? "", "content": "Stopped before it ran.", "is_error": true] }
            messages.append(["role": "user", "content": missing + blocks])
        } else {
            var content = last["content"] as? [[String: Any]] ?? []
            if let s = last["content"] as? String { content = [["type": "text", "text": s]] }
            messages[messages.count - 1]["content"] = content + blocks
        }
    }

    nonisolated static func decodeWire(_ wire: String?) -> [[String: Any]] {
        guard let wire, let data = wire.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return array
    }

    nonisolated static func encodeWire(_ messages: [[String: Any]]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: messages, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}

nonisolated enum AgentFailure: Error {
    case declined, outOfSteps

    var message: String {
        switch self {
        case .declined: "Claude declined this task."
        case .outOfSteps: "It ran out of steps before writing a report."
        }
    }
}
