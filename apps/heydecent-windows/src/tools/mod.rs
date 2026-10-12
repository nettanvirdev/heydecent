//! Tools agents can use: MCP servers (by URL or by command), OpenAPI specs, and the user's skills.
//! A port of the Mac app's `Tools/` and `Skills/` (see README.md here). Everything is blocking and
//! thread-safe: call it from worker threads, never from the UI thread.
// Nothing outside calls in yet: the UI and the brain wire this API in next.
#![allow(dead_code, unused_imports)]

mod contracts;
mod mcp;
mod openapi;
mod registry;
mod server;
mod skills;
mod win;

pub use contracts::{AgentTool, ToolCallResult, qualify};
pub use mcp::ToolDescriptor;
pub use registry::{
    BUILTIN_PREFIX, Connection, MAX_OUTPUT, ToolRegistry, qualified_name, relevant_servers, search_tool,
};
pub use server::{
    AUTH_FIELD, Auth, EnvVar, HeaderSetting, Kind, KnownTool, McpCommandSettings, McpUrlSettings,
    OpenApiSettings, Secrets, ToolServer, ToolServerDraft, ToolServerStatus, env_field, env_lines,
    header_field, one_line, shell_words,
};
pub use skills::{SKILLS_SERVER_ID, Skill, SkillLibrary};

/// `%APPDATA%\HeyDecent`, where the app keeps its files.
fn app_dir() -> std::path::PathBuf {
    std::env::var_os("APPDATA").map_or_else(std::env::temp_dir, std::path::PathBuf::from).join("HeyDecent")
}
