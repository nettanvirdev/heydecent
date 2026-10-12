import Foundation

// A small Model Context Protocol client: JSON-RPC 2.0 over Streamable HTTP or stdio.
// Only what agents need: initialize, tools/list and tools/call.

/// A tool as a server describes it.
nonisolated struct ToolDescriptor: Sendable, Equatable {
    var name: String
    var description: String
    /// JSON Schema for the input (an object schema).
    var inputSchema: Data
    var readOnly: Bool
}

/// A live connection to one server or spec.
nonisolated protocol ToolConnection: Sendable {
    func tools() async throws -> [ToolDescriptor]
    /// Throws when the connection itself failed (the registry reconnects next time);
    /// a tool that ran and failed comes back as an error result.
    func call(_ name: String, arguments: Data) async throws -> ToolCallResult
    func close()
}

/// Carries one JSON-RPC message each way.
nonisolated protocol MCPTransport: AnyObject, Sendable {
    /// Sends a request and returns the response message with the same `id`.
    func request(_ message: Data, id: Int) async throws -> Data
    /// Sends a notification (no response).
    func notify(_ message: Data) async throws
    /// Called after `initialize` succeeds, with the version the server agreed to.
    func didInitialize(protocolVersion: String)
    func close()
}

/// The transport lost its session (HTTP 404 with a session ID): initialize again and retry.
nonisolated struct MCPSessionExpired: Error {}

/// Speaks MCP over a transport.
actor MCPClient: ToolConnection {
    static let protocolVersion = "2025-06-18"

    private let transport: MCPTransport
    private var nextID = 0
    private let connectTimeout: Double
    private let callTimeout: Double

    init(transport: MCPTransport, connectTimeout: Double = 15, callTimeout: Double = 120) {
        self.transport = transport
        self.connectTimeout = connectTimeout
        self.callTimeout = callTimeout
    }

    /// `initialize`, then the `notifications/initialized` notification.
    func start() async throws {
        let result = try await rpc("initialize", [
            "protocolVersion": Self.protocolVersion,
            "capabilities": [String: Any](),
            "clientInfo": ["name": "HeyDecent", "version": "1.0"],
        ], timeout: connectTimeout, retryOnExpiry: false)
        transport.didInitialize(protocolVersion: result["protocolVersion"] as? String ?? Self.protocolVersion)
        try await notify("notifications/initialized")
    }

    func tools() async throws -> [ToolDescriptor] {
        var out: [ToolDescriptor] = []
        var cursor: String?
        for _ in 0..<50 {
            var params: [String: Any] = [:]
            if let cursor { params["cursor"] = cursor }
            let result = try await rpc("tools/list", params.isEmpty ? nil : params, timeout: connectTimeout)
            for tool in result["tools"] as? [[String: Any]] ?? [] {
                guard let name = tool["name"] as? String, !name.isEmpty else { continue }
                let annotations = tool["annotations"] as? [String: Any]
                var schema = tool["inputSchema"] as? [String: Any] ?? [:]
                if schema["type"] == nil { schema["type"] = "object" }
                let title = (tool["title"] as? String) ?? (annotations?["title"] as? String)
                let description = (tool["description"] as? String) ?? title ?? ""
                out.append(ToolDescriptor(name: name, description: description,
                                          inputSchema: HTTP.jsonData(schema),
                                          readOnly: annotations?["readOnlyHint"] as? Bool == true))
            }
            cursor = result["nextCursor"] as? String
            if cursor?.isEmpty ?? true { break }
        }
        return out
    }

    func call(_ name: String, arguments: Data) async throws -> ToolCallResult {
        let args = (try? JSONSerialization.jsonObject(with: arguments.isEmpty ? Data("{}".utf8) : arguments)) ?? [String: Any]()
        guard args is [String: Any] else { return .error("The input for \(name) must be a JSON object.") }
        do {
            let result = try await rpc("tools/call", ["name": name, "arguments": args], timeout: callTimeout)
            return Self.result(result)
        } catch let e as MCPRemoteError {
            // The server answered with a JSON-RPC error: the tool failed, the connection is fine.
            return .error(e.message)
        }
    }

    nonisolated func close() { transport.close() }

    // MARK: JSON-RPC

    /// Sends a request and returns its `result`. A JSON-RPC error throws `MCPRemoteError`.
    private func rpc(_ method: String, _ params: [String: Any]?, timeout: Double, retryOnExpiry: Bool = true) async throws -> [String: Any] {
        nextID += 1
        let id = nextID
        var message: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
        if let params { message["params"] = params }
        let body = HTTP.jsonData(message)
        let transport = transport
        let response: Data
        do {
            response = try await withTimeout(timeout, "\(method)") { try await transport.request(body, id: id) }
        } catch is MCPSessionExpired where retryOnExpiry {
            try await start()
            return try await rpc(method, params, timeout: timeout, retryOnExpiry: false)
        }
        guard let object = HTTP.json(response) else { throw ToolError("The server sent something that isn't JSON-RPC.") }
        if let error = object["error"] as? [String: Any] {
            let text = error["message"] as? String ?? "Unknown error"
            let code = error["code"] as? Int
            throw MCPRemoteError(message: code.map { "\(text) (code \($0))" } ?? text)
        }
        return object["result"] as? [String: Any] ?? [:]
    }

    private func notify(_ method: String) async throws {
        let body = HTTP.jsonData(["jsonrpc": "2.0", "method": method])
        let transport = transport
        try await withTimeout(connectTimeout, method) { try await transport.notify(body) }
    }

    /// A `tools/call` result as text: text blocks as-is, other blocks as a short note.
    nonisolated static func result(_ result: [String: Any]) -> ToolCallResult {
        var parts: [String] = []
        for block in result["content"] as? [[String: Any]] ?? [] {
            switch block["type"] as? String {
            case "text":
                parts.append(block["text"] as? String ?? "")
            case "image", "audio":
                let kind = block["type"] as? String ?? "media"
                let mime = block["mimeType"] as? String ?? "unknown type"
                let size = ((block["data"] as? String)?.count ?? 0) * 3 / 4
                parts.append("[\(kind): \(mime), \(size) bytes, not shown]")
            case "resource":
                let resource = block["resource"] as? [String: Any] ?? [:]
                let uri = resource["uri"] as? String ?? ""
                if let text = resource["text"] as? String {
                    parts.append(uri.isEmpty ? text : "[resource \(uri)]\n\(text)")
                } else {
                    parts.append("[resource: \(uri) (\(resource["mimeType"] as? String ?? "binary"), not shown)]")
                }
            case "resource_link":
                let name = block["name"] as? String ?? ""
                parts.append("[link: \(name) \(block["uri"] as? String ?? "")]")
            default:
                parts.append("[\(block["type"] as? String ?? "unknown") content, not shown]")
            }
        }
        if parts.isEmpty, let structured = result["structuredContent"] {
            parts.append(String(decoding: HTTP.jsonData(structured), as: UTF8.self))
        }
        let isError = result["isError"] as? Bool ?? false
        let text = parts.joined(separator: "\n")
        return ToolCallResult(text: text.isEmpty ? (isError ? "The tool failed without a message." : "(no output)") : text, isError: isError)
    }
}

/// A JSON-RPC error the server answered with.
nonisolated struct MCPRemoteError: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Runs `operation`, giving up after `seconds`.
nonisolated func withTimeout<T: Sendable>(_ seconds: Double, _ what: String, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(for: .seconds(seconds))
            throw ToolError("\(what) timed out after \(Int(seconds)) s.")
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else { throw CancellationError() }
        return first
    }
}

/// Finds the response with `id` in a JSON-RPC message or batch.
nonisolated func mcpResponse(in data: Data, id: Int) -> Data? {
    let object = try? JSONSerialization.jsonObject(with: data)
    let messages = (object as? [[String: Any]]) ?? (object as? [String: Any]).map { [$0] } ?? []
    for m in messages where (m["id"] as? Int) == id && (m["result"] != nil || m["error"] != nil) {
        return HTTP.jsonData(m)
    }
    return nil
}

// MARK: - Streamable HTTP

/// POSTs each message to the server URL. Responses come back as JSON or as an SSE stream;
/// the `Mcp-Session-Id` the server hands out is sent on every later request.
nonisolated final class MCPHTTPTransport: MCPTransport, @unchecked Sendable {
    private let url: URL
    private let headers: [String: String]
    private let session: URLSession
    private let lock = NSLock()
    private var sessionID: String?
    private var version: String?

    init(url: URL, headers: [String: String], session: URLSession = ToolHTTP.session) {
        self.url = url
        self.headers = headers
        self.session = session
    }

    func didInitialize(protocolVersion: String) { lock.withLock { version = protocolVersion } }

    func request(_ message: Data, id: Int) async throws -> Data {
        let (bytes, http, sentSession) = try await post(message)
        if http.statusCode == 404, sentSession {
            lock.withLock { sessionID = nil }
            throw MCPSessionExpired()
        }
        try await Self.check(http, bytes)
        let type = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        if type.contains("text/event-stream") {
            var parser = SSEParser()
            for try await byte in bytes {
                guard let event = parser.push(byte) else { continue }
                if let found = mcpResponse(in: Data(event.data.utf8), id: id) { return found }
            }
            if let event = parser.finish(), let found = mcpResponse(in: Data(event.data.utf8), id: id) { return found }
            throw ToolError("The server closed the stream without answering.")
        }
        let body = await HTTP.readBody(bytes, limit: 32 * 1024 * 1024)
        if let found = mcpResponse(in: body, id: id) { return found }
        throw ToolError("The server's answer wasn't a JSON-RPC response (HTTP \(http.statusCode)).")
    }

    func notify(_ message: Data) async throws {
        let (bytes, http, _) = try await post(message)
        try await Self.check(http, bytes)
    }

    /// Ends the session on the server (best effort).
    func close() {
        guard let id = lock.withLock({ sessionID }) else { return }
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.httpMethod = "DELETE"
        request.setValue(id, forHTTPHeaderField: "Mcp-Session-Id")
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        session.dataTask(with: request).resume()
    }

    private func post(_ body: Data) async throws -> (URLSession.AsyncBytes, HTTPURLResponse, Bool) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        request.httpMethod = "POST"
        request.httpBody = body
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        let (id, version) = lock.withLock { (sessionID, self.version) }
        if let id { request.setValue(id, forHTTPHeaderField: "Mcp-Session-Id") }
        if let version { request.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version") }
        let bytes: URLSession.AsyncBytes, response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch let error as URLError where error.code == .appTransportSecurityRequiresSecureConnection {
            // A redirect to plain http (the Mac blocks those).
            let target = error.failingURL?.absoluteString ?? "an http:// address"
            throw ToolError("This URL redirects to \(target), which isn't a secure address and probably not an MCP server. Check the URL (MCP servers often end in /mcp).")
        }
        guard let http = response as? HTTPURLResponse else { throw ToolError("Not an HTTP response.") }
        // Redirected to an ordinary web page instead of an MCP endpoint.
        if (200..<300).contains(http.statusCode), http.mimeType == "text/html" {
            let landed = http.url.map { $0 == url ? "" : " (it redirects to \($0.absoluteString))" } ?? ""
            throw ToolError("This URL returns a web page, not an MCP server\(landed). Check the address.")
        }
        if let newID = http.value(forHTTPHeaderField: "Mcp-Session-Id"), !newID.isEmpty {
            lock.withLock { sessionID = newID }
        }
        return (bytes, http, id != nil)
    }

    private static func check(_ http: HTTPURLResponse, _ bytes: URLSession.AsyncBytes) async throws {
        guard !(200..<300).contains(http.statusCode) else { return }
        let body = String(decoding: await HTTP.readBody(bytes, limit: 4096), as: UTF8.self)
        switch http.statusCode {
        case 401, 403: throw ToolError("The server refused access (HTTP \(http.statusCode)). Check the header or token.")
        case 404: throw ToolError("Nothing found at this URL (HTTP 404). Check the address.")
        case 405: throw ToolError("This URL doesn't accept MCP requests (HTTP 405). It may be an old SSE-only server.")
        default:
            let detail = ToolText.oneLine(body, max: 200)
            throw ToolError("The server answered HTTP \(http.statusCode)\(detail.isEmpty ? "." : ": \(detail)")")
        }
    }
}

/// The session tool requests go through: ephemeral, no cookies, long enough for slow tools.
nonisolated enum ToolHTTP {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 300
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.waitsForConnectivity = false
        config.httpAdditionalHeaders = ["User-Agent": "HeyDecent/1.0 (macOS)"]
        return URLSession(configuration: config)
    }()
}
