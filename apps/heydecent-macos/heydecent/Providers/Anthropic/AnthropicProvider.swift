import Foundation

/// Claude through the Messages API, streamed over SSE with raw HTTP (there is no official Swift SDK).
/// `key == nil` sends the same requests to the in-process mock (`MockAPI`).
nonisolated struct AnthropicProvider: LLMProvider, Preconnectable {
    static let baseURL = URL(string: "https://api.anthropic.com")!
    static let apiVersion = "2023-06-01"
    static let fallbackBeta = "server-side-fallback-2026-07-01"
    static let mockKey = "mock-key"

    // MARK: Models

    /// How a model wants thinking/effort/fallbacks configured. These are strict API rules;
    /// a wrong combination is a 400. Add a row here when adding a model.
    nonisolated struct ModelConfig: Sendable {
        nonisolated enum Thinking: Sendable {
            /// Don't send `thinking` (the model always thinks; disabling is a 400).
            case omit
            /// `{"type":"disabled"}`.
            case disabled
            /// `{"type":"between_tools"}` (no other fields allowed).
            case betweenTools
        }
        var model: LLMModel
        var thinking: Thinking
        var effort: String
        /// Send `fallbacks: "default"` + the server-side-fallback beta (re-runs refusals on another model).
        var serverFallback: Bool
    }

    static let table: [ModelConfig] = [
        ModelConfig(model: LLMModel(id: "claude-haiku-5-5", name: "Claude Haiku 5.5", detail: "Fastest. Best for talking.", speed: .fastest),
                    thinking: .disabled, effort: "low", serverFallback: false),
        ModelConfig(model: LLMModel(id: "claude-sonnet-5-5", name: "Claude Sonnet 5.5", detail: "Smarter, still quick.", speed: .fast),
                    thinking: .betweenTools, effort: "low", serverFallback: true),
        ModelConfig(model: LLMModel(id: "claude-opus-5-5", name: "Claude Opus 5.5", detail: "Smartest. Thinks first, so slower.", speed: .slow),
                    thinking: .omit, effort: "low", serverFallback: true),
        ModelConfig(model: LLMModel(id: "claude-fable-5-1", name: "Claude Fable 5.1", detail: "Most capable. Slowest and priciest.", speed: .slow),
                    thinking: .omit, effort: "low", serverFallback: true),
    ]

    static func config(for modelID: String) -> ModelConfig? { table.first { $0.model.id == modelID } }

    var info: ProviderInfo {
        ProviderInfo(id: .anthropic, name: "Anthropic", role: .brain, blurb: "Claude models. Fast enough to talk to.", needsKey: true,
                     keyPlaceholder: "sk-ant-…", keyURL: URL(string: "https://console.anthropic.com/settings/keys"), host: "api.anthropic.com")
    }
    var models: [LLMModel] { Self.table.map(\.model) }
    var defaultModelID: String { "claude-haiku-5-5" }

    // MARK: Request

    /// The JSON body and the `anthropic-beta` values for one streamed request.
    static func body(for request: LLMRequest, stream: Bool = true) -> (json: [String: Any], betas: [String]) {
        var body: [String: Any] = [
            "model": request.model,
            "max_tokens": request.maxTokens,
            "stream": stream,
            "messages": request.messages.enumerated().map { i, m in wireMessage(m, cache: i == request.cacheThrough) },
        ]
        var system: [[String: Any]] = []
        if !request.system.isEmpty {
            system.append(["type": "text", "text": request.system, "cache_control": ["type": "ephemeral"]])
        }
        if !request.memory.isEmpty {
            system.append(["type": "text", "text": request.memory, "cache_control": ["type": "ephemeral"]])
        }
        if !system.isEmpty { body["system"] = system }
        var betas: [String] = []
        // Unknown models get no thinking/effort fields (safest for anything not in the table).
        if let config = config(for: request.model) {
            switch config.thinking {
            case .omit: break
            case .disabled: body["thinking"] = ["type": "disabled"]
            case .betweenTools: body["thinking"] = ["type": "between_tools"]
            }
            body["output_config"] = ["effort": config.effort]
            if config.serverFallback {
                body["fallbacks"] = "default"
                betas.append(fallbackBeta)
            }
        }
        return (body, betas)
    }

    private static func wireMessage(_ message: LLMMessage, cache: Bool = false) -> [String: Any] {
        var content: [[String: Any]] = []
        for part in message.parts {
            switch part {
            case .text(let text):
                if !text.isEmpty { content.append(["type": "text", "text": text]) }
            case .image(let data, let mediaType):
                content.append(["type": "image",
                                "source": ["type": "base64", "media_type": mediaType, "data": data.base64EncodedString()]])
            }
        }
        if content.isEmpty { content.append(["type": "text", "text": "…"]) } // empty content is a 400
        if cache { content[content.count - 1]["cache_control"] = ["type": "ephemeral"] }
        return ["role": message.role.rawValue, "content": content]
    }

    static func urlRequest(for request: LLMRequest, key: String) -> URLRequest {
        let (json, betas) = body(for: request)
        var r = URLRequest(url: baseURL.appendingPathComponent("v1/messages"))
        r.httpMethod = "POST"
        r.timeoutInterval = 30
        r.setValue(key, forHTTPHeaderField: "x-api-key")
        r.setValue(apiVersion, forHTTPHeaderField: "anthropic-version")
        r.setValue("application/json", forHTTPHeaderField: "content-type")
        r.setValue("text/event-stream", forHTTPHeaderField: "accept")
        if !betas.isEmpty { r.setValue(betas.joined(separator: ","), forHTTPHeaderField: "anthropic-beta") }
        r.httpBody = HTTP.jsonData(json)
        return r
    }

    // MARK: Streaming

    func stream(_ request: LLMRequest, key: String?) -> AsyncThrowingStream<LLMEvent, Error> {
        Self.stream(request, key: key ?? Self.mockKey, session: HTTP.session(for: key))
    }

    /// Streams on an explicit session (the self-test points this at the mock with chosen keys).
    static func stream(_ request: LLMRequest, key: String, session: URLSession) -> AsyncThrowingStream<LLMEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                await run(request, key: key, session: session, continuation: continuation)
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func run(_ request: LLMRequest, key: String, session: URLSession,
                            continuation: AsyncThrowingStream<LLMEvent, Error>.Continuation) async {
        let urlRequest = urlRequest(for: request, key: key)
        var yieldedText = false
        var attempt = 0
        while true {
            do {
                try await runOnce(urlRequest, session: session) { event in
                    if case .text = event { yieldedText = true }
                    continuation.yield(event)
                }
                continuation.finish()
                return
            } catch {
                let e = HTTP.providerError(error)
                if e != .cancelled, attempt == 0, !yieldedText, HTTP.isRetryable(e) {
                    attempt += 1
                    try? await Task.sleep(for: .milliseconds(400))
                    if !Task.isCancelled { continue }
                }
                continuation.finish(throwing: Task.isCancelled ? ProviderError.cancelled : e)
                return
            }
        }
    }

    /// One HTTP attempt. Emits events through `emit`; throws a `ProviderError` on failure.
    private static func runOnce(_ urlRequest: URLRequest, session: URLSession, emit: (LLMEvent) -> Void) async throws {
        let (bytes, response) = try await session.bytes(for: urlRequest)
        guard let http = response as? HTTPURLResponse else { throw ProviderError.network("No HTTP response.") }
        guard (200..<300).contains(http.statusCode) else {
            let body = await HTTP.readBody(bytes)
            throw apiError(status: http.statusCode, body: body)
        }

        var parser = SSEParser()
        var state = StreamState()
        for try await byte in bytes {
            if let event = parser.push(byte) {
                if try state.handle(event, emit: emit) { return }
            }
        }
        if let event = parser.finish(), try state.handle(event, emit: emit) { return }
        try Task.checkCancellation()
        throw ProviderError.network("The connection closed before the reply finished.")
    }

    /// Per-attempt SSE state. Blocks are tracked by index and type, never by position:
    /// thinking (or fallback) blocks can come before the text.
    nonisolated private struct StreamState {
        var blockTypes: [Int: String] = [:]
        var inputTokens: Int?
        var outputTokens: Int?
        var stopReason: String?

        /// Returns true when the message is complete.
        mutating func handle(_ event: SSEEvent, emit: (LLMEvent) -> Void) throws -> Bool {
            guard let json = HTTP.json(Data(event.data.utf8)) else { return false }
            let type = json["type"] as? String ?? event.event ?? ""
            switch type {
            case "message_start":
                if let usage = (json["message"] as? [String: Any])?["usage"] as? [String: Any] {
                    // Total prompt size, cached or not.
                    let parts = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"].compactMap { usage[$0] as? Int }
                    if !parts.isEmpty { inputTokens = parts.reduce(0, +) }
                    if let out = usage["output_tokens"] as? Int { outputTokens = out }
                }
            case "content_block_start":
                let index = json["index"] as? Int ?? -1
                let block = json["content_block"] as? [String: Any] ?? [:]
                let blockType = block["type"] as? String ?? ""
                blockTypes[index] = blockType
                if blockType == "text", let text = block["text"] as? String, !text.isEmpty { emit(.text(text)) }
            case "content_block_delta":
                let index = json["index"] as? Int ?? -1
                let delta = json["delta"] as? [String: Any] ?? [:]
                // text_delta only; thinking_delta / signature_delta / input_json_delta are not spoken.
                if delta["type"] as? String == "text_delta", blockTypes[index] ?? "text" == "text",
                   let text = delta["text"] as? String, !text.isEmpty {
                    emit(.text(text))
                }
            case "message_delta":
                if let reason = (json["delta"] as? [String: Any])?["stop_reason"] as? String { stopReason = reason }
                if let out = (json["usage"] as? [String: Any])?["output_tokens"] as? Int { outputTokens = out }
            case "message_stop":
                if stopReason == "refusal" { emit(.refusal) }
                emit(.done(stopReason: stopReason, inputTokens: inputTokens, outputTokens: outputTokens))
                return true
            case "error":
                let err = json["error"] as? [String: Any] ?? [:]
                throw AnthropicProvider.apiError(type: err["type"] as? String ?? "", message: err["message"] as? String ?? "Stream error")
            default:
                break // ping, content_block_stop, unknown future events
            }
            return false
        }
    }

    // MARK: Errors

    static func apiError(status: Int, body: Data) -> ProviderError {
        let err = HTTP.json(body)?["error"] as? [String: Any]
        let message = err?["message"] as? String ?? String(decoding: body.prefix(300), as: UTF8.self)
        if status == 404 { return .badRequest(message) }
        if status == 500, err?["type"] as? String == "overloaded_error" { return .overloaded }
        return HTTP.providerError(status: status, message: message)
    }

    /// Mid-stream `event: error` payloads carry a type instead of a status.
    static func apiError(type: String, message: String) -> ProviderError {
        switch type {
        case "overloaded_error": .overloaded
        case "rate_limit_error": .rateLimited
        case "authentication_error": .unauthorized
        case "permission_error": .forbidden
        case "invalid_request_error", "not_found_error", "request_too_large": .badRequest(message)
        case "api_error": .server(500, message)
        default: .server(0, message)
        }
    }

    // MARK: Key check & preconnect

    func validate(key: String) async -> KeyCheck {
        await Self.validate(key: key, session: HTTP.session)
    }

    static func validate(key: String, session: URLSession) async -> KeyCheck {
        var r = URLRequest(url: URL(string: "https://api.anthropic.com/v1/models?limit=1")!)
        r.timeoutInterval = 15
        r.setValue(key, forHTTPHeaderField: "x-api-key")
        r.setValue(apiVersion, forHTTPHeaderField: "anthropic-version")
        do {
            let (data, response) = try await session.data(for: r)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch status {
            case 200..<300: return .valid
            case 401: return .invalid("Anthropic rejected that key.")
            case 403: return .validRestricted("This key can't list models, but it may still be able to chat.")
            case 429, 500..<600: return .unreachable("Anthropic is busy right now. Try again in a moment.")
            default:
                let message = (HTTP.json(data)?["error"] as? [String: Any])?["message"] as? String
                return .invalid(message ?? "Anthropic answered with HTTP \(status).")
            }
        } catch {
            return .unreachable("Couldn't reach Anthropic. Check your internet connection.")
        }
    }

    func preconnect(key: String?) {
        guard key != nil else { return } // mocked: nothing to warm up
        HTTP.warm(Self.baseURL.appendingPathComponent("v1/models"))
    }
}
