import Foundation
import Observation

/// The tools agents can use, from the servers and specs added in Settings → Tools.
/// (Phase 3 fills this in; agents depend only on `agentTools()`, `call(_:input:)` and `summary`.)
@MainActor
@Observable
final class ToolRegistry {
    static let shared = ToolRegistry()

    private init() {}

    /// Tools agents may call right now: every tool on enabled, trusted servers, and only the
    /// read-only ones on enabled servers that aren't trusted. Connects lazily.
    func agentTools() async -> [AgentTool] { [] }

    /// Runs a tool. Never throws: failures come back as an error result the model can read.
    func call(_ tool: AgentTool, input: Data) async -> ToolCallResult {
        .error("Tool \(tool.name) isn't available.")
    }

    /// One line for the main AI's prompt, e.g. "Agents can use: Brave Search (search), Firecrawl (scrape, crawl)."
    var summary: String { "" }
}
