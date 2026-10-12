//! Conversations, saved as small JSON files in `%APPDATA%\HeyDecent\sessions` (SessionStore.swift, same
//! JSON shape): `main.json` for the main session you talk to every day and `<uuid>.json` per temporary
//! (agent) session. Saves are debounced by 400 ms.

use super::reply_parser::strip_action_notes;
use super::{BRAND, new_id};
use regex_lite::Regex;
use serde::{Deserialize, Deserializer, Serialize, Serializer};
use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, LazyLock, Mutex, OnceLock};
use std::time::Duration;

/// A moment, saved as ISO 8601 in UTC to the second ("2026-10-01T10:00:00Z"), like Swift's `.iso8601`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub struct Stamp(pub i64);

impl Stamp {
    pub fn now() -> Self {
        Self(chrono::Utc::now().timestamp())
    }
    pub fn local(self) -> chrono::DateTime<chrono::Local> {
        chrono::DateTime::from_timestamp(self.0, 0).unwrap_or_default().with_timezone(&chrono::Local)
    }
}

impl Serialize for Stamp {
    fn serialize<S: Serializer>(&self, s: S) -> Result<S::Ok, S::Error> {
        let t = chrono::DateTime::from_timestamp(self.0, 0).unwrap_or_default();
        s.serialize_str(&t.format("%Y-%m-%dT%H:%M:%SZ").to_string())
    }
}

impl<'de> Deserialize<'de> for Stamp {
    fn deserialize<D: Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
        let s = String::deserialize(d)?;
        chrono::DateTime::parse_from_rfc3339(&s).map(|t| Self(t.timestamp())).map_err(serde::de::Error::custom)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Role {
    User,
    Assistant,
    Note,
    /// An agent's tool call (shown in the transcript, never sent as text).
    Tool,
}

/// One line in a conversation.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ChatEntry {
    #[serde(default = "new_id")]
    pub id: String,
    pub role: Role,
    /// What the conversation view shows (the question, or the reply without drawing tags).
    #[serde(default)]
    pub text: String,
    /// What the brain sees for this line: the user's text with its context block, or the raw reply with tags.
    #[serde(default)]
    pub wire: String,
    #[serde(default = "Stamp::now")]
    pub date: Stamp,
    /// "voice" or "text" for user lines.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub via: Option<String>,
    /// Folded into the session's memory summary; shown greyed, no longer sent.
    #[serde(default)]
    pub compacted: bool,
    /// Tool lines: the tool's qualified name (`text` is its short input).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tool: Option<String>,
    /// What the tool returned, cut for display. None while it's still running.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub is_error: Option<bool>,
    /// Assistant lines: what it really did on the PC in that answer (shown to the brain next turn).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub actions: Option<Vec<String>>,
}

static DID: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?s)<did>(.*?)</did>").unwrap());

impl ChatEntry {
    pub fn new(role: Role, text: impl Into<String>, wire: impl Into<String>) -> Self {
        Self {
            id: new_id(),
            role,
            text: text.into(),
            wire: wire.into(),
            date: Stamp::now(),
            via: None,
            compacted: false,
            tool: None,
            detail: None,
            is_error: None,
            actions: None,
        }
    }

    /// Older answers kept the actions in their own text as `<did>…</did>`: move them out.
    pub fn lift_action_notes(&mut self) {
        if self.role != Role::Assistant || !(self.wire.contains("<did>") || self.text.contains("<did>")) {
            return;
        }
        let mut unique: Vec<String> = Vec::new();
        for m in DID.captures_iter(&self.wire) {
            for a in m[1].split(" · ").filter(|a| !a.is_empty()) {
                if !unique.iter().any(|u| u == a) {
                    unique.push(a.to_owned());
                }
            }
        }
        if !unique.is_empty() {
            self.actions.get_or_insert_with(Vec::new).extend(unique);
        }
        self.wire = strip_action_notes(&self.wire);
        self.text = strip_action_notes(&self.text);
    }
}

/// Where an agent run stands.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum RunStatus {
    #[default]
    Idle,
    Running,
    Done,
    Failed,
    Stopped,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    #[default]
    Main,
    Temporary,
}

/// A conversation. Fields missing on disk get their defaults, so older files still load.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ChatSession {
    #[serde(default = "new_id")]
    pub id: String,
    #[serde(default)]
    pub kind: Kind,
    #[serde(default = "main_title")]
    pub title: String,
    #[serde(default = "Stamp::now")]
    pub created: Stamp,
    #[serde(default = "Stamp::now")]
    pub updated: Stamp,
    #[serde(default)]
    pub entries: Vec<ChatEntry>,
    /// What compaction remembers of the older, folded lines.
    #[serde(default)]
    pub summary: String,
    #[serde(default)]
    pub compactions: u32,
    /// The brain's prompt size on the last turn (from the API's usage report).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_prompt_tokens: Option<u64>,

    // Agent work (temporary sessions).
    #[serde(default)]
    pub status: RunStatus,
    /// What the agent was asked to do.
    #[serde(default)]
    pub task: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub finished_at: Option<Stamp>,
    /// The final report (Markdown) and its one-line spoken summary.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub report: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub report_summary: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
    /// The model the agent ran on.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub model: Option<String>,
    #[serde(default)]
    pub tool_calls: u32,
    /// Tokens used by all requests (input incl. cache + output).
    #[serde(default)]
    pub tokens_used: u64,
    /// Finished but not opened yet.
    #[serde(default)]
    pub unread: bool,
    /// The agent's API conversation (`messages` with every content block) as JSON, so a follow-up can continue it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub wire: Option<String>,
}

fn main_title() -> String {
    "Main".into()
}

impl ChatSession {
    pub fn new(kind: Kind, title: &str, task: &str) -> Self {
        let mut s: Self = serde_json::from_str("{}").expect("every field has a default");
        s.kind = kind;
        s.title = title.to_owned();
        s.task = task.to_owned();
        s
    }

    /// Lines still sent to the brain word for word.
    pub fn live(&self) -> Vec<&ChatEntry> {
        self.entries.iter().filter(|e| !e.compacted && e.role != Role::Note && e.role != Role::Tool).collect()
    }
}

/// One question and its answer, for the notch hover panel.
#[derive(Clone, Debug, PartialEq)]
pub struct RecentTurn {
    pub question: String,
    pub answer: String,
    pub date: Stamp,
}

struct State {
    main: ChatSession,
    /// Agent sessions, newest first.
    temporary: Vec<ChatSession>,
    /// The reply being written right now (shown live in the conversation view).
    streaming_reply: Option<String>,
}

type Listener = Arc<dyn Fn() + Send + Sync>;

pub struct SessionStore {
    state: Mutex<State>,
    /// Pending debounced saves: file key ("main" or a session id) → generation.
    saves: Mutex<HashMap<String, u64>>,
    listeners: Mutex<Vec<Listener>>,
}

/// The one store (loaded on first use).
pub fn store() -> &'static SessionStore {
    static STORE: OnceLock<SessionStore> = OnceLock::new();
    STORE.get_or_init(SessionStore::load)
}

pub fn directory() -> PathBuf {
    super::data_dir().join("sessions")
}

fn file(key: &str) -> PathBuf {
    directory().join(format!("{key}.json"))
}

/// Pretty JSON with sorted keys, like the Mac's encoder.
fn encode(session: &ChatSession) -> Vec<u8> {
    serde_json::to_value(session).and_then(|v| serde_json::to_vec_pretty(&v)).unwrap_or_default()
}

pub fn decode(data: &[u8]) -> Option<ChatSession> {
    serde_json::from_slice(data).ok()
}

impl SessionStore {
    fn load() -> Self {
        let main = std::fs::read(file("main")).ok().and_then(|d| decode(&d)).map_or_else(
            || ChatSession::new(Kind::Main, "Main", ""),
            |mut s| {
                s.entries.iter_mut().for_each(ChatEntry::lift_action_notes);
                s
            },
        );
        // Every `<uuid>.json` in the folder. Runs the app quit in the middle of are marked stopped.
        let mut temporary: Vec<ChatSession> = std::fs::read_dir(directory())
            .into_iter()
            .flatten()
            .flatten()
            .filter(|f| f.path().file_stem().and_then(|s| s.to_str()).is_some_and(|s| uuid::Uuid::parse_str(s).is_ok()))
            .filter_map(|f| std::fs::read(f.path()).ok().and_then(|d| decode(&d)))
            .filter(|s| s.kind == Kind::Temporary)
            .map(|mut s| {
                if s.status == RunStatus::Running {
                    s.status = RunStatus::Stopped;
                    s.entries.push(ChatEntry::new(Role::Note, format!("Stopped when {BRAND} quit"), ""));
                }
                s
            })
            .collect();
        temporary.sort_by(|a, b| b.created.cmp(&a.created));
        Self {
            state: Mutex::new(State { main, temporary, streaming_reply: None }),
            saves: Mutex::new(HashMap::new()),
            listeners: Mutex::new(Vec::new()),
        }
    }

    /// Calls `f` after every change (on whatever thread made it).
    pub fn subscribe(&self, f: impl Fn() + Send + Sync + 'static) {
        self.listeners.lock().unwrap().push(Arc::new(f));
    }

    fn changed(&self) {
        let listeners = self.listeners.lock().unwrap().clone();
        for f in listeners {
            f();
        }
    }

    // MARK: Main session

    pub fn main(&self) -> ChatSession {
        self.state.lock().unwrap().main.clone()
    }

    /// Reads the main session without copying it.
    pub fn with_main<R>(&self, f: impl FnOnce(&ChatSession) -> R) -> R {
        f(&self.state.lock().unwrap().main)
    }

    pub fn append_to_main(&self, entry: ChatEntry) {
        self.update_main(|s| s.entries.push(entry));
    }

    pub fn update_main(&self, change: impl FnOnce(&mut ChatSession)) {
        {
            let mut st = self.state.lock().unwrap();
            change(&mut st.main);
            st.main.updated = Stamp::now();
        }
        self.schedule_save("main", 400);
        self.changed();
    }

    /// Forgets the whole conversation (memory files are kept).
    pub fn clear_main(&self) {
        {
            let mut st = self.state.lock().unwrap();
            st.main = ChatSession::new(Kind::Main, "Main", "");
            st.streaming_reply = None;
        }
        self.schedule_save("main", 400);
        self.changed();
    }

    /// Recent questions and answers, newest first (for the notch hover panel).
    pub fn recent_turns(&self, limit: usize) -> Vec<RecentTurn> {
        let st = self.state.lock().unwrap();
        let mut turns = Vec::new();
        let mut answer: Option<&ChatEntry> = None;
        for entry in st.main.entries.iter().rev() {
            match entry.role {
                Role::Assistant => answer = Some(entry),
                Role::User => {
                    turns.push(RecentTurn { question: entry.text.clone(), answer: answer.map(|a| a.text.clone()).unwrap_or_default(), date: entry.date });
                    answer = None;
                }
                Role::Note | Role::Tool => {}
            }
            if turns.len() == limit {
                break;
            }
        }
        turns
    }

    pub fn streaming_reply(&self) -> Option<String> {
        self.state.lock().unwrap().streaming_reply.clone()
    }

    pub fn set_streaming_reply(&self, text: Option<String>) {
        self.state.lock().unwrap().streaming_reply = text;
        self.changed();
    }

    // MARK: Temporary sessions

    pub fn session(&self, id: &str) -> Option<ChatSession> {
        self.state.lock().unwrap().temporary.iter().find(|s| s.id == id).cloned()
    }

    /// Agent sessions, newest first.
    pub fn temporary(&self) -> Vec<ChatSession> {
        self.state.lock().unwrap().temporary.clone()
    }

    /// A new agent session, saved right away.
    pub fn create_temporary(&self, title: &str, task: &str) -> ChatSession {
        let session = ChatSession::new(Kind::Temporary, title, task);
        self.state.lock().unwrap().temporary.insert(0, session.clone());
        self.schedule_save(&session.id, 0);
        self.changed();
        session
    }

    pub fn update_session(&self, id: &str, change: impl FnOnce(&mut ChatSession)) {
        {
            let mut st = self.state.lock().unwrap();
            let Some(s) = st.temporary.iter_mut().find(|s| s.id == id) else { return };
            change(s);
            s.updated = Stamp::now();
        }
        self.schedule_save(id, 400);
        self.changed();
    }

    /// Removes the session and its file.
    pub fn delete_session(&self, id: &str) {
        self.state.lock().unwrap().temporary.retain(|s| s.id != id);
        self.saves.lock().unwrap().remove(id);
        std::fs::remove_file(file(id)).ok();
        self.changed();
    }

    // MARK: Saving

    fn snapshot(&self, key: &str) -> Option<Vec<u8>> {
        let st = self.state.lock().unwrap();
        if key == "main" { Some(encode(&st.main)) } else { st.temporary.iter().find(|s| s.id == key).map(encode) }
    }

    fn schedule_save(&self, key: &str, delay_ms: u64) {
        let generation = {
            let mut saves = self.saves.lock().unwrap();
            let g = saves.get(key).map_or(1, |g| g + 1);
            saves.insert(key.to_owned(), g);
            g
        };
        let key = key.to_owned();
        std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(delay_ms));
            let s = store();
            // a later change (or a flush or delete) took over
            if s.saves.lock().unwrap().get(&key) != Some(&generation) {
                return;
            }
            s.saves.lock().unwrap().remove(&key);
            if let Some(data) = s.snapshot(&key) {
                super::write_atomic(&file(&key), &data).ok();
            }
        });
    }

    /// Writes everything pending now (quitting; tests).
    pub fn flush(&self) {
        let pending: Vec<String> = self.saves.lock().unwrap().drain().map(|(k, _)| k).collect();
        for key in pending.iter().map(String::as_str).chain(Some("main")) {
            if let Some(data) = self.snapshot(key) {
                super::write_atomic(&file(key), &data).ok();
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn legacy_main_json_decodes() {
        let legacy = r#"{"id":"6F1C2D3E-0000-4000-8000-000000000001","kind":"main","title":"Main","created":"2026-10-01T10:00:00Z","updated":"2026-10-01T10:05:00Z","entries":[{"id":"6F1C2D3E-0000-4000-8000-000000000002","role":"user","text":"hi","wire":"hi","date":"2026-10-01T10:00:00Z","via":"voice","compacted":false}],"summary":"","compactions":0}"#;
        let s = decode(legacy.as_bytes()).unwrap();
        assert!(s.entries[0].role == Role::User && s.status == RunStatus::Idle && s.wire.is_none());
        let back = String::from_utf8(encode(&s)).unwrap();
        assert!(back.contains(r#""created": "2026-10-01T10:00:00Z""#) && !back.contains("lastPromptTokens"), "{back}");
        let mut old = ChatEntry::new(Role::Assistant, "done <did>opened Edge</did>", "done <did>opened Edge · played</did>");
        old.lift_action_notes();
        assert!(old.actions == Some(vec!["opened Edge".into(), "played".into()]) && old.wire == "done" && old.text == "done");
    }
}
