import Foundation

// The boundary between tools (MCP servers, OpenAPI specs) and the agents that use them.
// Agents only see `AgentTool` values and call them through `ToolRegistry.shared`.

/// One tool an agent may call.
nonisolated struct AgentTool: Sendable, Identifiable, Hashable {
    var id: String { qualifiedName }
    /// The server or spec it comes from.
    let serverID: UUID
    let serverName: String
    /// The tool's own name on its server.
    let name: String
    /// Unique across all servers and valid for the Claude API: `^[a-zA-Z0-9_-]{1,64}$`.
    let qualifiedName: String
    let description: String
    /// JSON Schema for the input, as JSON (`{"type":"object",...}`).
    let inputSchema: Data
    /// Only reads (search, fetch, scrape, GET): runs even on servers that aren't trusted.
    let readOnly: Bool
}

/// What a tool returned, as text for the model.
nonisolated struct ToolCallResult: Sendable, Equatable {
    var text: String
    var isError: Bool
    /// A JPEG to show the model with the text (the Mac tools' fresh screenshot).
    var image: Data? = nil

    static func error(_ message: String) -> ToolCallResult { ToolCallResult(text: message, isError: true) }
}

extension AgentTool {
    /// `server__tool`, cut to the API's limits.
    static func qualify(server: String, tool: String) -> String {
        func clean(_ s: String) -> String {
            String(s.map { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" ? $0 : "_" })
        }
        let joined = clean(server).prefix(20) + "__" + clean(tool)
        return String(joined.prefix(64))
    }
}
