//! What the user added in Settings → Tools, as saved in `%APPDATA%\HeyDecent\tools\servers.json`.
//! Secrets never go in that file: they live in Credential Manager (`Secrets`), keyed by the server's ID
//! and a field name.

use crate::brain::keystore;
use serde::{Deserialize, Serialize};
use std::collections::HashMap;

/// One MCP server or OpenAPI spec.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ToolServer {
    pub id: String,
    pub name: String,
    pub kind: Kind,
    #[serde(default = "yes")]
    pub enabled: bool,
    /// Off: only read-only tools run. On: every tool runs.
    #[serde(default)]
    pub trusted: bool,
    /// The tools seen on the last successful connection, so the UI and the prompt summary know them
    /// before the server is connected again.
    #[serde(default)]
    pub known_tools: Vec<KnownTool>,
}

fn yes() -> bool {
    true
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Kind {
    McpUrl(McpUrlSettings),
    McpCommand(McpCommandSettings),
    OpenApi(OpenApiSettings),
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct KnownTool {
    pub name: String,
    pub read_only: bool,
}

impl ToolServer {
    /// A new server: on, not trusted, with a fresh ID.
    pub fn new(name: impl Into<String>, kind: Kind) -> Self {
        Self { id: new_id(), name: name.into(), kind, enabled: true, trusted: false, known_tools: Vec::new() }
    }

    /// "MCP · URL", "MCP · command", "OpenAPI".
    pub fn kind_label(&self) -> &'static str {
        match self.kind {
            Kind::McpUrl(_) => "MCP · URL",
            Kind::McpCommand(_) => "MCP · command",
            Kind::OpenApi(_) => "OpenAPI",
        }
    }

    /// Credential Manager field names this server's secrets are saved under.
    pub fn secret_fields(&self) -> Vec<String> {
        match &self.kind {
            Kind::McpUrl(s) => s.headers.iter().map(|h| header_field(&h.name)).collect(),
            Kind::McpCommand(s) => s.env.iter().filter(|v| v.secret).map(|v| env_field(&v.name)).collect(),
            Kind::OpenApi(s) if s.auth == Auth::None => Vec::new(),
            Kind::OpenApi(_) => vec![AUTH_FIELD.to_owned()],
        }
    }
}

/// An MCP server reached over Streamable HTTP.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct McpUrlSettings {
    pub url: String,
    /// Extra headers (e.g. Authorization). Values are in Credential Manager.
    #[serde(default)]
    pub headers: Vec<HeaderSetting>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct HeaderSetting {
    pub name: String,
}

pub fn header_field(name: &str) -> String {
    format!("header.{}", name.to_lowercase())
}

/// An MCP server launched as a local process (stdio).
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct McpCommandSettings {
    pub command: String,
    #[serde(default)]
    pub args: Vec<String>,
    #[serde(default)]
    pub env: Vec<EnvVar>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct EnvVar {
    pub name: String,
    /// Kept here only when not secret; secret values are in Credential Manager.
    #[serde(default)]
    pub value: Option<String>,
    pub secret: bool,
}

pub fn env_field(name: &str) -> String {
    format!("env.{name}")
}

/// An OpenAPI 3 (or Swagger 2) spec, JSON or YAML; each operation becomes a tool.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OpenApiSettings {
    /// Where to fetch the spec. None when it was pasted (then it's saved in `tools\specs\<id>.json`).
    #[serde(default)]
    pub spec_url: Option<String>,
    /// Overrides `servers[0].url`.
    #[serde(default)]
    pub base_url: Option<String>,
    #[serde(default)]
    pub auth: Auth,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Auth {
    #[default]
    None,
    /// An API key sent in this header.
    Header { name: String },
    /// `Authorization: Bearer …`.
    Bearer,
}

pub const AUTH_FIELD: &str = "auth";

/// A server's connection state, for the page.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub enum ToolServerStatus {
    #[default]
    Idle,
    Connecting,
    /// Connected, with this many tools.
    Connected(usize),
    Failed(String),
}

/// A server being added: the config plus the secrets and pasted spec that go elsewhere.
#[derive(Clone, Debug, PartialEq)]
pub struct ToolServerDraft {
    pub server: ToolServer,
    /// Field name → value, saved to Credential Manager.
    pub secrets: HashMap<String, String>,
    /// A pasted OpenAPI spec.
    pub spec_text: Option<String>,
}

impl ToolServerDraft {
    pub fn new(server: ToolServer) -> Self {
        Self { server, secrets: HashMap::new(), spec_text: None }
    }
}

// MARK: - Credential Manager

/// Secrets for tool servers: one generic credential per field, target `<service>:tool.<server-id>.<field>`
/// (user name `tool.<server-id>.<field>`), service `com.heydecent.tool-secrets`. Kept apart from the
/// provider keys.
#[derive(Clone, Debug)]
pub struct Secrets {
    service: String,
}

impl Default for Secrets {
    fn default() -> Self {
        Self::new("com.heydecent.tool-secrets")
    }
}

impl Secrets {
    pub fn new(service: impl Into<String>) -> Self {
        Self { service: service.into() }
    }

    fn account(server: &str, field: &str) -> String {
        format!("tool.{server}.{field}")
    }

    pub fn get(&self, server: &str, field: &str) -> Option<String> {
        keystore::get(&self.service, &Self::account(server, field))
    }

    // ponytail: Credential Manager caps a value at 2560 bytes; split across entries if longer tokens show up.
    pub fn set(&self, server: &str, field: &str, value: &str) -> Result<(), String> {
        keystore::set(&self.service, &Self::account(server, field), value)
            .map_err(|e| format!("Couldn't save a secret in Credential Manager ({e})."))
    }

    pub fn remove(&self, server: &str, field: &str) {
        let _ = keystore::delete(&self.service, &Self::account(server, field));
    }

    /// Every secret field of `server`, read now.
    pub fn all(&self, server: &ToolServer) -> HashMap<String, String> {
        server.secret_fields().into_iter().filter_map(|f| Some((f.clone(), self.get(&server.id, &f)?))).collect()
    }
}

// MARK: - Small parsing helpers for the add form

/// Splits a command line into words: spaces separate, quotes group, and a backslash escapes only a quote, so
/// Windows paths (`C:\Users\me`) stay as typed. (No variables or globs.)
pub fn shell_words(line: &str) -> Vec<String> {
    let mut words = Vec::new();
    let mut current = String::new();
    let (mut in_word, mut escaped) = (false, false);
    let mut quote: Option<char> = None;
    let mut chars = line.chars().peekable();
    while let Some(ch) = chars.next() {
        if escaped {
            current.push(ch);
            escaped = false;
            in_word = true;
            continue;
        }
        if ch == '\\' && quote != Some('\'') && matches!(chars.peek(), Some('"' | '\'')) {
            escaped = true;
            continue;
        }
        if let Some(q) = quote {
            if ch == q { quote = None } else { current.push(ch) }
            continue;
        }
        if ch == '"' || ch == '\'' {
            quote = Some(ch);
            in_word = true;
            continue;
        }
        if ch.is_whitespace() {
            if in_word {
                words.push(std::mem::take(&mut current));
                in_word = false;
            }
            continue;
        }
        current.push(ch);
        in_word = true;
    }
    if in_word {
        words.push(current);
    }
    words
}

/// `KEY=value` lines (blank lines and `#` comments skipped).
pub fn env_lines(text: &str) -> Vec<(String, String)> {
    text.split(is_newline)
        .filter_map(|raw| {
            let line = raw.trim();
            if line.is_empty() || line.starts_with('#') {
                return None;
            }
            let (name, value) = line.split_once('=')?;
            let mut name = name.trim();
            if let Some(rest) = name.strip_prefix("export ") {
                name = rest.trim();
            }
            let mut value = value.trim();
            let quoted = value.chars().count() >= 2
                && (value.starts_with('"') || value.starts_with('\''))
                && value.ends_with(&value[..1]);
            if quoted {
                value = &value[1..value.len() - 1];
            }
            (!name.is_empty()).then(|| (name.to_owned(), value.to_owned()))
        })
        .collect()
}

/// One line for a status label.
pub fn one_line(text: &str, max: usize) -> String {
    let flat = text.split(is_newline).map(str::trim).filter(|l| !l.is_empty()).collect::<Vec<_>>().join(" ");
    if flat.chars().count() > max {
        flat.chars().take(max.saturating_sub(1)).chain(Some('…')).collect()
    } else {
        flat
    }
}

fn is_newline(c: char) -> bool {
    matches!(c, '\n' | '\r' | '\u{0B}' | '\u{0C}' | '\u{85}' | '\u{2028}' | '\u{2029}')
}

/// A fresh ID in the Mac's UUID form (`8-4-4-4-12` uppercase hex), random enough for local names.
pub fn new_id() -> String {
    use std::hash::{BuildHasher, Hasher};
    use std::sync::atomic::{AtomicU64, Ordering};
    static COUNT: AtomicU64 = AtomicU64::new(0);
    let nanos = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap_or_default().as_nanos();
    let mut bytes = [0u8; 16];
    for chunk in bytes.chunks_mut(8) {
        let mut h = std::collections::hash_map::RandomState::new().build_hasher();
        h.write_u128(nanos);
        h.write_u64(COUNT.fetch_add(1, Ordering::Relaxed));
        chunk.copy_from_slice(&h.finish().to_le_bytes());
    }
    let hex: String = bytes.iter().map(|b| format!("{b:02X}")).collect();
    format!("{}-{}-{}-{}-{}", &hex[..8], &hex[8..12], &hex[12..16], &hex[16..20], &hex[20..])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shell_words_and_env_lines() {
        assert_eq!(
            shell_words(r#"npx -y "@scope/my server" --dir '/a b' C:\Users\me say\"hi\""#),
            ["npx", "-y", "@scope/my server", "--dir", "/a b", r"C:\Users\me", r#"say"hi""#]
        );
        let env = env_lines("# comment\nAPI_KEY=abc=def\n\nexport NAME = \"quoted value\"\nbad line");
        assert_eq!(env, [("API_KEY".into(), "abc=def".into()), ("NAME".into(), "quoted value".into())]);
    }

    #[test]
    fn one_line_flattens_and_cuts() {
        assert_eq!(one_line("a\r\n  b \n\nc", 160), "a b c");
        assert_eq!(one_line("abcdef", 4), "abc…");
    }

    #[test]
    fn ids_are_unique_uuids() {
        let (a, b) = (new_id(), new_id());
        assert_ne!(a, b);
        assert_eq!(a.len(), 36);
        assert_eq!(a.matches('-').count(), 4);
    }

    #[test]
    fn saved_shape() {
        let mut server = ToolServer::new(
            "Pets",
            Kind::OpenApi(OpenApiSettings { spec_url: None, base_url: None, auth: Auth::Header { name: "X-Key".into() } }),
        );
        server.id = "ID".into();
        let json = serde_json::to_string(&server).unwrap();
        assert!(json.contains(r#""kind":{"openApi":{"specUrl":null,"baseUrl":null,"auth":{"header":{"name":"X-Key"}}}}"#), "{json}");
        assert_eq!(serde_json::from_str::<ToolServer>(&json).unwrap(), server);
        assert_eq!(server.secret_fields(), ["auth"]);
    }
}
