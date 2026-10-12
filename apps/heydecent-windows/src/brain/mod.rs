//! The brain, ported from the macOS app (Brain/, Providers/, Sessions/, Agents/): Claude streamed over
//! HTTPS (or an in-process mock without a key), the reply parser, the system prompt, the turn engine,
//! sessions, memory files and background agents. Pure Rust, no Slint types; see README.md.
#![allow(dead_code, unused_imports)] // the app wires this in next; until then much of the API has no caller

pub mod agents;
pub mod anthropic;
pub mod compactor;
pub mod http;
pub mod keystore;
pub mod memory;
pub mod mock;
pub mod prompt;
pub mod reply_parser;
pub mod sessions;
pub mod settings;
pub mod turn;

pub use agents::AgentRunner;
pub use reply_parser::{PointTag, ReplySegment, Shape};
pub use turn::{Brain, BrainEvent, Bubble, TurnHost, TurnTools};

use serde_json::Value;
use std::path::{Path, PathBuf};

pub const BRAND: &str = "HeyDecent";
/// Marks the skills' `skill__read` tool among the request's tools (same id as the Mac app).
pub const SKILLS_SERVER_ID: &str = "736B696C-6C00-4000-8000-000000000001";

/// `%APPDATA%\HeyDecent` (tests: a scratch folder per process).
pub fn data_dir() -> PathBuf {
    #[cfg(test)]
    return std::env::temp_dir().join(format!("heydecent-test-{}", std::process::id()));
    #[cfg(not(test))]
    std::env::var_os("APPDATA").map_or_else(std::env::temp_dir, PathBuf::from).join(BRAND)
}

/// Writes through a temporary file, so a crash never leaves half a file.
pub(crate) fn write_atomic(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let tmp = path.with_extension("tmp");
    std::fs::write(&tmp, bytes)?;
    std::fs::rename(&tmp, path)
}

/// The first `n` characters (Swift's `prefix`).
pub(crate) fn prefix(s: &str, n: usize) -> &str {
    s.char_indices().nth(n).map_or(s, |(i, _)| &s[..i])
}

pub(crate) fn new_id() -> String {
    uuid::Uuid::new_v4().to_string().to_uppercase()
}

#[cfg(test)]
pub(crate) static TEST_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

// MARK: Provider contracts (ProviderContracts.swift)

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Speed {
    Fastest,
    Fast,
    Balanced,
    Slow,
}

#[derive(Debug, PartialEq)]
pub struct LlmModel {
    /// The provider's model ID, sent on the wire.
    pub id: &'static str,
    pub name: &'static str,
    pub detail: &'static str,
    pub speed: Speed,
    pub supports_images: bool,
    /// Tokens the model can take in one request.
    pub context_window: u32,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LlmRole {
    User,
    Assistant,
}

#[derive(Clone, Debug)]
pub enum LlmPart {
    Text(String),
    /// Encoded image bytes (JPEG or PNG) and their media type.
    Image(std::sync::Arc<Vec<u8>>, &'static str),
    /// Content blocks (an array), sent as they are: an answer with its tool calls, or tool results.
    Blocks(Value),
}

#[derive(Clone, Debug)]
pub struct LlmMessage {
    pub role: LlmRole,
    pub parts: Vec<LlmPart>,
}

impl LlmMessage {
    pub fn user(text: impl Into<String>) -> Self {
        Self { role: LlmRole::User, parts: vec![LlmPart::Text(text.into())] }
    }
    pub fn assistant(text: impl Into<String>) -> Self {
        Self { role: LlmRole::Assistant, parts: vec![LlmPart::Text(text.into())] }
    }
}

#[derive(Clone, Debug)]
pub struct LlmRequest {
    pub model: String,
    /// Stable instructions; cached.
    pub system: String,
    pub messages: Vec<LlmMessage>,
    pub max_tokens: u32,
    /// Memory (notes and conversation summary): a second system block, cached on its own.
    pub memory: String,
    /// Index of the last message of the stable history; cached so long conversations stay fast.
    pub cache_through: Option<usize>,
    pub tools: Vec<ToolDef>,
    /// This round must call one of the tools (ignored when the model is thinking).
    pub force_tool: bool,
    /// This round must call this one tool (same caveat).
    pub force_tool_name: Option<String>,
    /// Tools kept out of view until the server-side tool search finds them.
    pub deferred_tools: std::collections::HashSet<String>,
}

impl LlmRequest {
    pub fn new(model: impl Into<String>, system: impl Into<String>, messages: Vec<LlmMessage>, max_tokens: u32) -> Self {
        Self {
            model: model.into(),
            system: system.into(),
            messages,
            max_tokens,
            memory: String::new(),
            cache_through: None,
            tools: Vec::new(),
            force_tool: false,
            force_tool_name: None,
            deferred_tools: Default::default(),
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub enum LlmEvent {
    /// A piece of the visible reply, in order.
    Text(String),
    /// The model declined to answer.
    Refusal,
    /// The model wants a tool run (arrives once its input is complete).
    ToolUse { id: String, name: String, input: Value },
    /// Every content block of the answer, to send back with tool results. Comes just before `Done`.
    AssistantContent(Value),
    /// The reply is complete. `stop_reason` is the API's raw value.
    Done { stop_reason: Option<String>, input_tokens: Option<u64>, output_tokens: Option<u64> },
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ProviderError {
    MissingKey,
    /// 401: bad key
    Unauthorized,
    /// 403: key lacks permission
    Forbidden,
    /// 429
    RateLimited,
    /// 529 / 503
    Overloaded,
    /// 400 with the API's message
    BadRequest(String),
    Server(u16, String),
    Network(String),
    Unavailable(String),
    Cancelled,
}

impl ProviderError {
    pub fn user_message(&self) -> String {
        match self {
            Self::MissingKey => "i need an API key for that. add one in Settings → Models & Keys".into(),
            Self::Unauthorized => "that API key didn't work. check it in Settings → Models & Keys".into(),
            Self::Forbidden => "that API key isn't allowed to do this. check its permissions".into(),
            Self::RateLimited => "slow down a sec, i'm being rate limited. try again in a moment".into(),
            Self::Overloaded => "the model is busy right now. try again in a moment".into(),
            Self::BadRequest(m) => format!("the request didn't go through: {m}"),
            Self::Server(code, _) => format!("the service hiccuped ({code}). try again"),
            Self::Network(_) => "i can't reach the internet right now".into(),
            Self::Unavailable(m) => m.clone(),
            Self::Cancelled => String::new(),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum KeyCheck {
    Valid,
    /// The key works but is restricted. Still usable.
    ValidRestricted(String),
    Invalid(String),
    Unreachable(String),
}

impl KeyCheck {
    pub fn is_usable(&self) -> bool {
        matches!(self, Self::Valid | Self::ValidRestricted(_))
    }
}

// MARK: Tools (ToolContracts.swift)

/// A tool the brain or an agent may call.
#[derive(Clone, Debug, PartialEq)]
pub struct ToolDef {
    /// The server or spec it comes from.
    pub server_id: String,
    pub server_name: String,
    /// The tool's own name on its server.
    pub name: String,
    /// Unique across all servers and valid for the API: `^[a-zA-Z0-9_-]{1,64}$`. Built-in PC tools are `win__…`.
    pub qualified_name: String,
    pub description: String,
    /// JSON Schema for the input (`{"type":"object",...}`).
    pub input_schema: Value,
    /// Only reads (search, fetch, GET).
    pub read_only: bool,
}

/// What a tool returned, as text for the model.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct ToolResult {
    pub text: String,
    pub is_error: bool,
    /// A JPEG to show the model with the text (the PC tools' fresh screenshot).
    pub image: Option<Vec<u8>>,
}

impl ToolResult {
    pub fn ok(text: impl Into<String>) -> Self {
        Self { text: text.into(), ..Self::default() }
    }
    pub fn error(text: impl Into<String>) -> Self {
        Self { text: text.into(), is_error: true, image: None }
    }
}

/// One of the user's skills (SkillLibrary).
#[derive(Clone, Debug, PartialEq)]
pub struct Skill {
    pub name: String,
    pub description: String,
}

/// The screen as the brain sees it this turn (Screenshot.swift, filled in by the host).
#[derive(Clone, Debug, Default)]
pub struct Shot {
    pub jpeg: std::sync::Arc<Vec<u8>>,
    /// A sharp close-up of what the user circled, if they did.
    pub close_up: Option<std::sync::Arc<Vec<u8>>>,
    pub pixel_width: u32,
    pub pixel_height: u32,
    /// Mouse position in screenshot pixels.
    pub mouse: Option<(f64, f64)>,
    pub front_app: Option<String>,
    /// The overlay can draw on this screen.
    pub can_point: bool,
    /// The screen area this shot covers, in the overlay's coordinates (x, y, width, height), for drawing marks.
    pub bounds: (f64, f64, f64, f64),
}
