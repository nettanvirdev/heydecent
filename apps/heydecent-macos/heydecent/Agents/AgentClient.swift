import Foundation

/// The Messages API with tools, for agents: one non-streaming request per step of the loop.
/// Bodies are plain JSON so every content block (thinking, tool_use…) goes back unchanged.
nonisolated struct AgentClient: Sendable {
    let key: String
    let session: URLSession

    static let maxTokens = 16_000
    /// Agents think harder than the talking brain, but not at full effort.
    static let effort = "medium"

    /// Real requests get a long-lived session of their own: a step can take minutes.
    static let realSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 600
        config.timeoutIntervalForResource = 900
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpAdditionalHeaders = ["User-Agent": "HeyDecent/1.0 (macOS)"]
        return URLSession(configuration: config)
    }()

    /// The real API for a key, the in-process mock for `nil`.
    static func live(key: String?) -> AgentClient {
        AgentClient(key: key ?? AnthropicProvider.mockKey, session: key == nil ? MockAPI.session : realSession)
    }

    // MARK: Request

    /// The JSON body and `anthropic-beta` values for one step. Thinking and fallbacks follow
    /// `AnthropicProvider.table`; effort is `effort`. `tool_choice` is left at auto (forcing is a 400).
    /// Cache breakpoints: the system block (covers tools + system) and the last message's last block.
    static func body(model: String, system: String, memory: String, tools: [[String: Any]],
                     messages: [[String: Any]]) -> (json: [String: Any], betas: [String]) {
        var body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "messages": withCacheBreakpoint(messages),
        ]
        var systemBlocks: [[String: Any]] = [["type": "text", "text": system, "cache_control": ["type": "ephemeral"]]]
        if !memory.isEmpty {
            systemBlocks.append(["type": "text", "text": memory, "cache_control": ["type": "ephemeral"]])
        }
        body["system"] = systemBlocks
        if !tools.isEmpty { body["tools"] = tools }
        var betas: [String] = []
        if let config = AnthropicProvider.config(for: model) {
            switch config.thinking {
            case .omit: break
            case .disabled: body["thinking"] = ["type": "disabled"]
            case .betweenTools: body["thinking"] = ["type": "between_tools"]
            }
            body["output_config"] = ["effort": effort]
            if config.serverFallback {
                body["fallbacks"] = "default"
                betas.append(AnthropicProvider.fallbackBeta)
            }
        }
        return (body, betas)
    }

    /// A copy of `messages` with `cache_control` on the last block of the last message
    /// (never stored, so breakpoints don't pile up past the API's limit of 4).
    static func withCacheBreakpoint(_ messages: [[String: Any]]) -> [[String: Any]] {
        guard var last = messages.last, var content = last["content"] as? [[String: Any]], !content.isEmpty else { return messages }
        content[content.count - 1]["cache_control"] = ["type": "ephemeral"]
        last["content"] = content
        var out = messages
        out[out.count - 1] = last
        return out
    }

    /// A tool as the API wants it.
    static func definition(_ tool: AgentTool) -> [String: Any] {
        var schema = HTTP.json(tool.inputSchema) ?? [:]
        if schema["type"] == nil { schema["type"] = "object" }
        let description = tool.description.isEmpty ? "\(tool.name) from \(tool.serverName)." : tool.description
        return ["name": tool.qualifiedName, "description": String(description.prefix(1024)), "input_schema": schema]
    }

    // MARK: Sending

    /// Sends one step and returns the raw message JSON. Retries busy servers and dropped
    /// connections a couple of times; throws `ProviderError`.
    func send(body: Data, betas: [String]) async throws -> Data {
        var request = URLRequest(url: AnthropicProvider.baseURL.appendingPathComponent("v1/messages"))
        request.httpMethod = "POST"
        request.timeoutInterval = 600
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue(AnthropicProvider.apiVersion, forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        if !betas.isEmpty { request.setValue(betas.joined(separator: ","), forHTTPHeaderField: "anthropic-beta") }
        request.httpBody = body

        var attempt = 0
        while true {
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { throw ProviderError.network("No HTTP response.") }
                guard (200..<300).contains(http.statusCode) else {
                    throw AnthropicProvider.apiError(status: http.statusCode, body: data)
                }
                return data
            } catch {
                let e = HTTP.providerError(error)
                let retryable = HTTP.isRetryable(e) || e == .rateLimited
                if e != .cancelled, attempt < 2, retryable, !Task.isCancelled {
                    attempt += 1
                    try? await Task.sleep(for: .seconds(e == .rateLimited ? 8 * attempt : 2 * attempt))
                    if !Task.isCancelled { continue }
                }
                throw Task.isCancelled ? ProviderError.cancelled : e
            }
        }
    }
}
