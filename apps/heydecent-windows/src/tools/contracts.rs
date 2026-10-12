//! The boundary between tools (MCP servers, OpenAPI specs, skills) and the agents that use them.
//! Agents only see `AgentTool` values and call them through `ToolRegistry::call`.

use serde_json::Value;

/// One tool an agent may call.
#[derive(Clone, Debug, PartialEq)]
pub struct AgentTool {
    /// The server or spec it comes from.
    pub server_id: String,
    pub server_name: String,
    /// The tool's own name on its server.
    pub name: String,
    /// Unique across all servers and valid for the Claude API: `^[a-zA-Z0-9_-]{1,64}$`.
    pub qualified_name: String,
    pub description: String,
    /// JSON Schema for the input (`{"type":"object",...}`).
    pub input_schema: Value,
    /// Only reads (search, fetch, scrape, GET): runs even on servers that aren't trusted.
    pub read_only: bool,
}

/// What a tool returned, as text for the model.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct ToolCallResult {
    pub text: String,
    pub is_error: bool,
    /// A JPEG to show the model with the text (the built-in tools' fresh screenshot).
    pub image: Option<Vec<u8>>,
}

impl ToolCallResult {
    pub fn ok(text: impl Into<String>) -> Self {
        Self { text: text.into(), ..Self::default() }
    }

    pub fn error(text: impl Into<String>) -> Self {
        Self { text: text.into(), is_error: true, image: None }
    }
}

/// `server__tool`, cut to the API's limits (letters and digits of any script survive here;
/// `qualified_name` makes it ASCII).
pub fn qualify(server: &str, tool: &str) -> String {
    let clean = |s: &str| -> String {
        s.chars().map(|c| if c.is_alphanumeric() || c == '_' || c == '-' { c } else { '_' }).collect()
    };
    let joined: String = clean(server).chars().take(20).chain("__".chars()).chain(clean(tool).chars()).collect();
    joined.chars().take(64).collect()
}
