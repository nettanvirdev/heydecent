//! The Settings pages and the conversation, filled from the real backends (macOS Settings/*Page.swift,
//! Home/ChatView.swift). Rust writes the `St` global; the pages' callbacks land here. Slow work (key checks,
//! tool connections, compaction) runs on worker threads and posts back to the UI thread.

use super::live::{post, voice_settings};
use super::{App, after, model, with};
use crate::audio::{self, elevenlabs, stt};
use crate::brain::sessions::{ChatEntry, ChatSession, Role, RunStatus, store};
use crate::brain::{self, KeyCheck, LlmEvent, LlmMessage, LlmRequest, Speed, anthropic, compactor, keystore, memory::MemoryFile, prompt, settings};
use crate::platform as os;
use crate::tools::{self, Auth, EnvVar, HeaderSetting, Kind, McpCommandSettings, McpUrlSettings, OpenApiSettings, ToolServer, ToolServerDraft, ToolServerStatus};
use crate::ui::{self, Choice, ChatLine, FolderRow, KeyRow, SessionRow, SkillRow, St, ToolInfo, ToolServerRow, VoiceTile};
use slint::{Color, ComponentHandle, SharedString};
use std::collections::{HashMap, HashSet};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Instant;

fn rgb(hex: u32) -> Color {
    Color::from_rgb_u8((hex >> 16) as u8, (hex >> 8) as u8, hex as u8)
}

const GREEN: u32 = 0x6DC797;
const BLUE: u32 = 0x5894F8;
const YELLOW: u32 = 0xD6B04C;
const RED: u32 = 0xF0695E;
const TERTIARY: u32 = 0x5E5E66;

/// The providers that take a key, in display order: id, name, placeholder, where to get one, what's
/// used without it.
const KEYED: [(&str, &str, &str, &str, &str); 3] = [
    ("anthropic", "Anthropic", "sk-ant-…", "https://console.anthropic.com/settings/keys", "Not set. Using demo replies."),
    ("elevenlabs", "ElevenLabs", "sk_…", "https://elevenlabs.io/app/settings/api-keys", "Not set. Replies show as text."),
    ("groq", "Groq Whisper", "gsk_…", "https://console.groq.com/keys", "Not set. Listening on device."),
];

/// The ears: id, name, blurb, where it runs.
const EARS: [(&str, &str, &str, &str); 2] = [
    ("windows-speech", "Windows Speech", "Windows' own dictation. Needs Online speech recognition on in Windows' privacy settings.", "Built in"),
    ("groq", "Groq Whisper", "Whisper large-v3 turbo in the cloud. Very accurate; adds a short upload after you let go.", "Cloud"),
];

/// One key row's state beyond what's saved.
#[derive(Default)]
struct KeyUi {
    editing: bool,
    checking: bool,
    error: String,
    note: String,
    check: Option<KeyCheck>,
}

#[derive(Default)]
pub struct Pages {
    keys: HashMap<&'static str, KeyUi>,
    latency: Option<String>,
    latency_running: bool,
    compacting: bool,
    memory_file: usize,
    /// Bumped on each edit; a save runs once the typing stops.
    memory_edits: u64,
    editing_tool: Option<String>,
    testing: HashSet<String>,
    skills_note: (String, bool),
    importing: bool,
    adding_voice: bool,
    add_voice_message: String,
}

fn files() -> [MemoryFile; 3] {
    [MemoryFile::User, MemoryFile::Decent, MemoryFile::Memory]
}

fn speed_label(speed: Speed) -> (&'static str, u32) {
    match speed {
        Speed::Fastest => ("FASTEST", GREEN),
        Speed::Fast => ("FAST", GREEN),
        Speed::Balanced => ("BALANCED", BLUE),
        Speed::Slow => ("SLOWER", 0xF5A04B),
    }
}

fn audio_check(c: audio::KeyCheck) -> KeyCheck {
    match c {
        audio::KeyCheck::Valid => KeyCheck::Valid,
        audio::KeyCheck::ValidRestricted(m) => KeyCheck::ValidRestricted(m),
        audio::KeyCheck::Invalid(m) => KeyCheck::Invalid(m),
        audio::KeyCheck::Unreachable(m) => KeyCheck::Unreachable(m),
    }
}

fn validate(provider: &str, key: &str) -> KeyCheck {
    match provider {
        "anthropic" => anthropic::validate(key),
        "elevenlabs" => audio_check(elevenlabs::validate(key)),
        "groq" => audio_check(stt::groq_validate(key)),
        _ => KeyCheck::Valid,
    }
}

fn short(n: u64) -> String {
    match n {
        10_000.. => format!("{:.0}K", n as f64 / 1000.0),
        1000.. => format!("{:.1}K", n as f64 / 1000.0),
        _ => n.to_string(),
    }
}

/// "Oct 12, 3:04 PM", and "spoken · " for voice turns.
fn caption(e: &ChatEntry) -> String {
    let via = if e.via.as_deref() == Some("voice") { "spoken · " } else { "" };
    format!("{via}{}", e.date.local().format("%b %-d, %-I:%M %p"))
}

fn line(role: i32, text: &str) -> ChatLine {
    ChatLine { role, text: text.into(), ..Default::default() }
}

/// An agent's Markdown report as blocks: headings, bullets, paragraphs, code, rules.
fn markdown(text: &str) -> Vec<ChatLine> {
    let mut out: Vec<ChatLine> = Vec::new();
    let mut paragraph: Vec<&str> = Vec::new();
    let mut code: Option<Vec<&str>> = None;
    let flush = |p: &mut Vec<&str>, out: &mut Vec<ChatLine>| {
        if !p.is_empty() {
            out.push(line(6, &p.join(" ")));
            p.clear();
        }
    };
    for raw in text.lines() {
        if let Some(c) = &mut code {
            if raw.trim_start().starts_with("```") {
                out.push(line(7, &c.join("\n")));
                code = None;
            } else {
                c.push(raw);
            }
            continue;
        }
        let t = raw.trim();
        let indent = (raw.len() - raw.trim_start().len()) as i32 / 2;
        if t.starts_with("```") {
            flush(&mut paragraph, &mut out);
            code = Some(Vec::new());
        } else if t.is_empty() {
            flush(&mut paragraph, &mut out);
        } else if t.chars().all(|c| c == '-' || c == '*' || c == '_') && t.len() >= 3 {
            flush(&mut paragraph, &mut out);
            out.push(line(8, ""));
        } else if let Some(level) = (1..=6).find(|&n| t.starts_with(&format!("{} ", "#".repeat(n)))) {
            flush(&mut paragraph, &mut out);
            out.push(ChatLine { level: level as i32, ..line(4, t[level + 1..].trim()) });
        } else if let Some(rest) = t.strip_prefix("- ").or_else(|| t.strip_prefix("* ")).or_else(|| t.strip_prefix("• ")) {
            flush(&mut paragraph, &mut out);
            out.push(ChatLine { level: indent, marker: "•".into(), ..line(5, rest) });
        } else if let Some((n, rest)) = t.split_once(". ").filter(|(n, _)| !n.is_empty() && n.chars().all(|c| c.is_ascii_digit())) {
            flush(&mut paragraph, &mut out);
            out.push(ChatLine { level: indent, marker: format!("{n}.").into(), ..line(5, rest) });
        } else {
            paragraph.push(t);
        }
    }
    if let Some(c) = code {
        out.push(line(7, &c.join("\n")));
    }
    flush(&mut paragraph, &mut out);
    out
}

fn chat_lines(entries: &[&ChatEntry], agent: bool) -> Vec<ChatLine> {
    let mut out = Vec::new();
    for e in entries {
        match e.role {
            Role::User => out.push(ChatLine { caption: caption(e).into(), ..line(0, &e.text) }),
            Role::Assistant if agent => {
                let mut blocks = markdown(&e.text);
                if blocks.is_empty() {
                    blocks.push(line(6, &e.text));
                }
                blocks[0].first = true;
                if let Some(last) = blocks.last_mut() {
                    last.caption = caption(e).into();
                }
                out.extend(blocks);
            }
            Role::Assistant => out.push(ChatLine { first: true, caption: caption(e).into(), ..line(1, &e.text) }),
            Role::Tool => out.push(ChatLine {
                tool_name: e.tool.as_deref().unwrap_or("tool").replace("__", " · ").replace('_', " ").into(),
                tool_detail: e.detail.clone().unwrap_or_default().into(),
                tool_failed: e.is_error == Some(true),
                ..line(2, &e.text)
            }),
            Role::Note => out.push(line(3, &e.text)),
        }
    }
    out
}

fn run_status(s: RunStatus) -> i32 {
    match s {
        RunStatus::Idle => 0,
        RunStatus::Running => 1,
        RunStatus::Done => 2,
        RunStatus::Failed => 3,
        RunStatus::Stopped => 4,
    }
}

/// The agent header's status line (ChatView.statusLine).
fn status_line(s: &ChatSession, running: bool) -> String {
    let model = s.model.as_deref().and_then(anthropic::config).map(|c| format!(" · {}", c.model.name)).unwrap_or_default();
    let calls = if s.tool_calls == 1 { "1 tool call".to_string() } else { format!("{} tool calls", s.tool_calls) };
    match if running { RunStatus::Running } else { s.status } {
        RunStatus::Running => format!("Working · {calls}{model}"),
        RunStatus::Done => format!("Finished {} · {calls}{model}", brain::agents::ago(s.finished_at.unwrap_or(s.updated))),
        RunStatus::Failed => format!("Couldn't finish: {}", s.error.as_deref().unwrap_or("something went wrong")),
        RunStatus::Stopped => "Stopped · send a message to pick it up again".into(),
        RunStatus::Idle => "Not started".into(),
    }
}

/// VoiceLook: the team's voices have their own look; others get a stable one from their ID (FNV-1a).
fn voice_look(id: &str) -> i32 {
    match id {
        "yj30vwTGJxSHezdAGsv9" => 12,
        "WtA85syCrJwasGeHGH2p" => 11,
        "tQ4MEZFJOzsahSEEZtHK" => 10,
        "cjVigY5qzO86Huf0OWal" => 1,
        "bIHbv24MWmeRgasZH58o" => 7,
        _ => (id.bytes().fold(2_166_136_261u32, |h, b| (h ^ u32::from(b)).wrapping_mul(16_777_619)) % 12) as i32,
    }
}

/// The saved custom cursor image (`%APPDATA%\HeyDecent\cursor.*`), if there is one.
fn custom_cursor_file() -> Option<std::path::PathBuf> {
    std::fs::read_dir(brain::data_dir()).ok()?.flatten().map(|e| e.path()).find(|p| p.file_stem().is_some_and(|s| s == "cursor") && p.is_file())
}

const SPEEDS: [f64; 5] = [0.5, 0.75, 1.0, 1.25, 1.5];

/// The brain's first word and the voice's first sound for a tiny request (LatencyProbe).
fn measure_latency() -> String {
    let s = settings::get();
    let model = s.brain_model();
    let request = LlmRequest::new(model.id, prompt::make(&[], s.control_mode, "", &[]), vec![LlmMessage::user("Say hi in three words.")], 64);
    let cancel = AtomicBool::new(false);
    let start = Instant::now();
    let mut first = None;
    if let Err(e) = anthropic::stream(&request, s.key("anthropic").as_deref(), &cancel, &mut |event| {
        if let LlmEvent::Text(t) = event
            && first.is_none()
            && !t.trim().is_empty()
        {
            first = Some(start.elapsed());
        }
    }) {
        return e.user_message();
    }
    let mut parts = Vec::new();
    if let Some(f) = first {
        parts.push(format!("First word {} ms", f.as_millis()));
    }
    let voice = voice_settings();
    let start = Instant::now();
    let mut sound = None;
    let text = "Hi there, this is a quick test.";
    let mut heard = |c: audio::elevenlabs::TtsChunk| {
        if sound.is_none() && !c.pcm.is_empty() {
            sound = Some(start.elapsed());
            cancel.store(true, Ordering::SeqCst);
        }
    };
    let result = match &voice.voice {
        audio::player::Voice::ElevenLabs { key } => elevenlabs::synthesize(text, &voice.voice_id, &voice.model_id, voice.speed, key, &cancel, &mut heard),
        audio::player::Voice::Mock => audio::mock::synthesize(text, voice.speed, &cancel, &mut heard),
        audio::player::Voice::Off => Ok(()),
    };
    if let Some(v) = sound {
        parts.push(format!("first sound {} ms", v.as_millis()));
    } else if let Err(e) = result {
        return format!("Voice: {}", e.user_message());
    }
    if s.uses_mock("anthropic") {
        parts.push("(demo)".into());
    }
    parts.join(" · ")
}

/// The add (`edit` false) or edit form's fields, read from `St`.
struct Form {
    kind: i32,
    name: String,
    url: String,
    header_name: String,
    header_value: String,
    command: String,
    env: String,
    env_secret: bool,
    spec: i32,
    spec_url: String,
    spec_text: String,
    base_url: String,
    auth: i32,
    auth_header: String,
    auth_value: String,
}

impl Form {
    fn read(st: &St, edit: bool) -> Self {
        macro_rules! get {
            ($a:ident, $e:ident) => {
                if edit { st.$e() } else { st.$a() }
            };
        }
        Self {
            kind: get!(get_a_kind, get_e_kind),
            name: get!(get_a_name, get_e_name).trim().into(),
            url: get!(get_a_url, get_e_url).trim().into(),
            header_name: get!(get_a_header_name, get_e_header_name).trim().into(),
            header_value: get!(get_a_header_value, get_e_header_value).trim().into(),
            command: get!(get_a_command, get_e_command).into(),
            env: get!(get_a_env, get_e_env).into(),
            env_secret: get!(get_a_env_secret, get_e_env_secret),
            spec: get!(get_a_spec, get_e_spec),
            spec_url: get!(get_a_spec_url, get_e_spec_url).trim().into(),
            spec_text: get!(get_a_spec_text, get_e_spec_text).into(),
            base_url: get!(get_a_base_url, get_e_base_url).trim().into(),
            auth: get!(get_a_auth, get_e_auth),
            auth_header: get!(get_a_auth_header, get_e_auth_header).trim().into(),
            auth_value: get!(get_a_auth_value, get_e_auth_value).trim().into(),
        }
    }

    fn write(&self, st: &St, edit: bool) {
        macro_rules! set {
            ($a:ident, $e:ident, $v:expr) => {
                if edit { st.$e($v) } else { st.$a($v) }
            };
        }
        set!(set_a_kind, set_e_kind, self.kind);
        set!(set_a_name, set_e_name, self.name.as_str().into());
        set!(set_a_url, set_e_url, self.url.as_str().into());
        set!(set_a_header_name, set_e_header_name, self.header_name.as_str().into());
        set!(set_a_header_value, set_e_header_value, self.header_value.as_str().into());
        set!(set_a_command, set_e_command, self.command.as_str().into());
        set!(set_a_env, set_e_env, self.env.as_str().into());
        set!(set_a_env_secret, set_e_env_secret, self.env_secret);
        set!(set_a_spec, set_e_spec, self.spec);
        set!(set_a_spec_url, set_e_spec_url, self.spec_url.as_str().into());
        set!(set_a_spec_text, set_e_spec_text, self.spec_text.as_str().into());
        set!(set_a_base_url, set_e_base_url, self.base_url.as_str().into());
        set!(set_a_auth, set_e_auth, self.auth);
        set!(set_a_auth_header, set_e_auth_header, self.auth_header.as_str().into());
        set!(set_a_auth_value, set_e_auth_value, self.auth_value.as_str().into());
    }

    fn empty() -> Self {
        Self {
            kind: 0,
            name: String::new(),
            url: String::new(),
            header_name: String::new(),
            header_value: String::new(),
            command: String::new(),
            env: String::new(),
            env_secret: true,
            spec: 0,
            spec_url: String::new(),
            spec_text: String::new(),
            base_url: String::new(),
            auth: 0,
            auth_header: String::new(),
            auth_value: String::new(),
        }
    }

    /// A saved server, secrets read back from Credential Manager (ToolFormModel(editing:)).
    fn of(server: &ToolServer, registry: &tools::ToolRegistry) -> Self {
        let secret = |field: &str| registry.secret(&server.id, field).unwrap_or_default();
        let mut f = Self { name: server.name.clone(), ..Self::empty() };
        match &server.kind {
            Kind::McpUrl(s) => {
                f.url = s.url.clone();
                if let Some(h) = s.headers.first() {
                    f.header_name = h.name.clone();
                    f.header_value = secret(&tools::header_field(&h.name));
                }
            }
            Kind::McpCommand(s) => {
                f.kind = 1;
                f.command = std::iter::once(&s.command).chain(&s.args).map(|w| if w.contains(' ') { format!("\"{w}\"") } else { w.clone() }).collect::<Vec<_>>().join(" ");
                f.env_secret = s.env.is_empty() || s.env.iter().any(|v| v.secret);
                f.env = s
                    .env
                    .iter()
                    .map(|v| format!("{}={}", v.name, if v.secret { secret(&tools::env_field(&v.name)) } else { v.value.clone().unwrap_or_default() }))
                    .collect::<Vec<_>>()
                    .join("\n");
            }
            Kind::OpenApi(s) => {
                f.kind = 2;
                match &s.spec_url {
                    Some(u) => f.spec_url = u.clone(),
                    None => {
                        f.spec = 1;
                        f.spec_text = registry.pasted_spec(&server.id).unwrap_or_default();
                    }
                }
                f.base_url = s.base_url.clone().unwrap_or_default();
                match &s.auth {
                    Auth::None => {}
                    Auth::Header { name } => {
                        f.auth = 1;
                        f.auth_header = name.clone();
                    }
                    Auth::Bearer => f.auth = 2,
                }
                if s.auth != Auth::None {
                    f.auth_value = secret(tools::AUTH_FIELD);
                }
            }
        }
        f
    }

    fn complete(&self) -> bool {
        match self.kind {
            0 => !self.url.is_empty(),
            1 => !tools::shell_words(&self.command).is_empty(),
            _ => (if self.spec == 0 { !self.spec_url.is_empty() } else { !self.spec_text.trim().is_empty() }) && (self.auth != 1 || !self.auth_header.is_empty()),
        }
    }

    /// The name typed, or one made up from the address or command.
    fn resolved_name(&self) -> String {
        if !self.name.is_empty() {
            return self.name.clone();
        }
        let host = |u: &str| u.split("://").nth(1).and_then(|r| r.split(['/', ':', '?']).next()).filter(|h| !h.is_empty()).map(str::to_owned);
        match self.kind {
            0 => host(&self.url).unwrap_or_else(|| "MCP server".into()),
            1 => {
                let words = tools::shell_words(&self.command);
                let last = words.iter().rev().find(|w| !w.starts_with('-')).or(words.first()).cloned().unwrap_or_else(|| "Command".into());
                last.rsplit(['/', '\\']).next().unwrap_or(&last).to_owned()
            }
            _ => host(if self.spec == 0 { &self.spec_url } else { &self.base_url }).unwrap_or_else(|| "API".into()),
        }
    }

    fn draft(&self, editing: Option<&str>) -> ToolServerDraft {
        let mut secrets = HashMap::new();
        let mut spec_text = None;
        let kind = match self.kind {
            0 => {
                let mut headers = Vec::new();
                let header = if self.header_name.is_empty() && !self.header_value.is_empty() { "Authorization".to_string() } else { self.header_name.clone() };
                if !header.is_empty() {
                    secrets.insert(tools::header_field(&header), self.header_value.clone());
                    headers.push(HeaderSetting { name: header });
                }
                Kind::McpUrl(McpUrlSettings { url: self.url.clone(), headers })
            }
            1 => {
                let words = tools::shell_words(&self.command);
                let mut env = Vec::new();
                for (name, value) in tools::env_lines(&self.env) {
                    if self.env_secret {
                        secrets.insert(tools::env_field(&name), value.clone());
                    }
                    env.push(EnvVar { name, value: (!self.env_secret).then_some(value), secret: self.env_secret });
                }
                Kind::McpCommand(McpCommandSettings { command: words.first().cloned().unwrap_or_default(), args: words.into_iter().skip(1).collect(), env })
            }
            _ => {
                let auth = match self.auth {
                    0 => Auth::None,
                    1 => Auth::Header { name: self.auth_header.clone() },
                    _ => Auth::Bearer,
                };
                if auth != Auth::None {
                    secrets.insert(tools::AUTH_FIELD.to_owned(), self.auth_value.clone());
                }
                if self.spec == 1 {
                    spec_text = Some(self.spec_text.clone());
                }
                Kind::OpenApi(OpenApiSettings {
                    spec_url: (self.spec == 0).then(|| self.spec_url.clone()),
                    base_url: (!self.base_url.is_empty()).then(|| self.base_url.clone()),
                    auth,
                })
            }
        };
        let mut server = ToolServer::new(self.resolved_name(), kind);
        if let Some(id) = editing {
            server.id = id.to_owned();
        }
        ToolServerDraft { server, secrets, spec_text }
    }
}

impl App {
    fn st(&self) -> St<'_> {
        self.screen.global::<St>()
    }

    /// Everything the pages show (at launch, and when Settings or the conversation opens).
    pub(super) fn push_pages(&self) {
        self.push_models();
        self.push_memory();
        self.push_tools();
        self.push_skills();
        self.push_control();
        self.push_voice();
        self.push_chat();
    }

    // ── Models & Keys ──────────────────────────────────────────────────────

    pub(super) fn push_models(&self) {
        let st = self.st();
        let s = settings::get();
        let force = s.force_mock();
        st.set_demo_banner(
            if !s.uses_mock("anthropic") {
                ""
            } else if force {
                "Demo responses are on. Replies are simulated, nothing is sent anywhere."
            } else {
                "Demo mode. Replies are simulated until you add your Anthropic key below."
            }
            .into(),
        );
        let picked = s.brain_model().id;
        st.set_brain_models(model(
            anthropic::models()
                .map(|m| {
                    let (badge, color) = speed_label(m.speed);
                    Choice { id: m.id.into(), title: m.name.into(), detail: m.detail.into(), badge: badge.into(), badge_color: rgb(color), selected: m.id == picked }
                })
                .collect(),
        ));
        st.set_brain_footnote("Faster models answer sooner. For talking, Haiku keeps the wait around a second.".into());
        let voice_model = s.voice_models.get(elevenlabs::PROVIDER_ID).map_or(elevenlabs::DEFAULT_MODEL, String::as_str);
        st.set_voice_models(model(
            elevenlabs::MODELS
                .iter()
                .map(|m| Choice { id: m.id.into(), title: m.name.into(), detail: m.detail.into(), selected: m.id == voice_model, ..Default::default() })
                .collect(),
        ));
        st.set_voice_footnote(
            if !keystore::has_key(elevenlabs::PROVIDER_ID) && !force { "No ElevenLabs key yet, so replies show as text for now. Add one below." } else { "Pick the voice itself in Settings → Voice." }.into(),
        );
        let ears = EARS.iter().find(|e| e.0 == s.ears).unwrap_or(&EARS[0]);
        st.set_ears_options(model(EARS.iter().map(|e| Choice { id: e.0.into(), title: e.1.into(), selected: e.0 == ears.0, ..Default::default() }).collect()));
        st.set_ears_name(ears.1.into());
        st.set_ears_blurb(ears.2.into());
        st.set_ears_cloud(ears.0 == "groq");
        st.set_ears_where(ears.3.into());
        st.set_ears_footnote(
            if ears.0 == "groq" && !keystore::has_key("groq") && !force {
                "No Groq Whisper key yet, so HeyDecent listens with Windows Speech for now. Add one below.".into()
            } else {
                SharedString::new()
            },
        );
        st.set_keys(model(
            KEYED
                .iter()
                .map(|&(id, name, placeholder, _, missing)| {
                    let ui = self.pages.keys.get(id);
                    let has = keystore::has_key(id);
                    let hint = keystore::hint(id).map_or_else(|| "Saved".to_string(), |h| format!("••••{h}"));
                    let (status, kind) = match ui.and_then(|u| u.check.as_ref()) {
                        _ if !has => (missing.to_string(), 0),
                        Some(KeyCheck::Valid) => (format!("{hint} · Works"), 1),
                        Some(KeyCheck::ValidRestricted(n)) => (format!("{hint} · Works ({n})"), 1),
                        Some(KeyCheck::Invalid(m)) => (format!("{hint} · {m}"), 2),
                        Some(KeyCheck::Unreachable(m)) => (format!("{hint} · Couldn't check: {m}"), 4),
                        None => (format!("{hint} · Saved in Credential Manager"), 3),
                    };
                    KeyRow {
                        id: id.into(),
                        name: name.into(),
                        status: status.into(),
                        status_kind: kind,
                        has_key: has,
                        editing: ui.is_some_and(|u| u.editing),
                        checking: ui.is_some_and(|u| u.checking),
                        error: ui.map(|u| u.error.as_str()).unwrap_or_default().into(),
                        note: ui.map(|u| u.note.as_str()).unwrap_or_default().into(),
                        has_url: true,
                        placeholder: placeholder.into(),
                    }
                })
                .collect(),
        ));
        st.set_force_mock(s.force_mock);
        st.set_latency_running(self.pages.latency_running);
        st.set_latency_text(self.pages.latency.as_deref().unwrap_or("Times one short question to the brain and one sentence of voice.").into());
    }

    fn key_ui(&mut self, id: &str) -> Option<&mut KeyUi> {
        let id = KEYED.iter().find(|k| k.0 == id)?.0;
        Some(self.pages.keys.entry(id).or_default())
    }

    fn key_edit(&mut self, id: &str, editing: bool) {
        if let Some(k) = self.key_ui(id) {
            *k = KeyUi { editing, check: k.check.take(), ..Default::default() };
        }
        self.push_models();
    }

    fn key_save(&mut self, id: &str, key: &str) {
        let key = key.trim().to_owned();
        let Some(k) = self.key_ui(id).filter(|k| !k.checking && !key.is_empty()) else { return };
        k.checking = true;
        k.error.clear();
        k.note.clear();
        self.push_models();
        let id = id.to_owned();
        std::thread::spawn(move || {
            let result = validate(&id, &key);
            post(move |a| {
                let speaking_before = voice_settings().can_speak();
                let saved = if let KeyCheck::Invalid(m) = &result { Err(m.clone()) } else { keystore::save_key(&id, &key) };
                if let Some(k) = a.key_ui(&id) {
                    k.checking = false;
                    match saved {
                        Err(m) => k.error = m,
                        Ok(()) => {
                            k.editing = false;
                            k.check = Some(result);
                        }
                    }
                }
                if id == elevenlabs::PROVIDER_ID {
                    elevenlabs::retry_voice(&id, &key);
                    if !speaking_before && voice_settings().can_speak()
                        && let Some(k) = a.key_ui(&id)
                    {
                        k.note = "HeyDecent now speaks with ElevenLabs.".into();
                    }
                }
                a.after_key_change();
            });
        });
    }

    fn key_test(&mut self, id: &str) {
        let Some(key) = keystore::key(id) else { return };
        let Some(k) = self.key_ui(id) else { return };
        k.checking = true;
        k.note.clear();
        self.push_models();
        let id = id.to_owned();
        std::thread::spawn(move || {
            let result = validate(&id, &key);
            post(move |a| {
                if let Some(k) = a.key_ui(&id) {
                    k.checking = false;
                    k.check = Some(result);
                }
                a.push_models();
            });
        });
    }

    fn key_remove(&mut self, id: &str) {
        let result = keystore::remove_key(id);
        if let Some(k) = self.key_ui(id) {
            *k = KeyUi::default();
            if let Err(m) = result {
                k.error = m;
            }
        }
        self.after_key_change();
    }

    /// Keys decide the demo banner, the voice and the ears.
    fn after_key_change(&mut self) {
        stt::prepare(&super::live::ears());
        self.push_models();
        self.push_voice();
    }

    fn run_latency(&mut self) {
        if self.pages.latency_running {
            return;
        }
        self.pages.latency_running = true;
        self.push_models();
        std::thread::spawn(|| {
            let report = measure_latency();
            post(move |a| {
                a.pages.latency_running = false;
                a.pages.latency = Some(report);
                a.push_models();
            });
        });
    }

    // ── Memory ─────────────────────────────────────────────────────────────

    pub(super) fn push_memory(&self) {
        let st = self.st();
        let s = settings::get();
        let (used, limit, live, done, any) = store().with_main(|m| (compactor::prompt_tokens(m), compactor::threshold_tokens().max(1), m.live().len(), m.compactions, !m.entries.is_empty()));
        st.set_memory_meter(format!("{} / {}", short(used), short(limit)).into());
        st.set_memory_fraction((used as f32 / limit as f32).min(1.0));
        let messages = if live == 1 { "1 message".to_string() } else { format!("{live} messages") };
        let compactions = match done {
            0 => "no compactions yet".to_string(),
            1 => "1 compaction so far".to_string(),
            n => format!("{n} compactions so far"),
        };
        st.set_working_memory(format!("{messages} word for word, {compactions}.").into());
        st.set_compact_percent(s.compact_percent as f32);
        st.set_compact_tokens(short((f64::from(s.brain_model().context_window) * s.compact_percent / 100.0) as u64).into());
        st.set_compacting(self.pages.compacting || compactor::running());
        st.set_can_compact(live > 2);
        st.set_has_history(any);
        let file = files()[self.pages.memory_file];
        st.set_memory_file(self.pages.memory_file as i32);
        st.set_memory_blurb(file.blurb().into());
    }

    pub(super) fn load_memory_text(&self) {
        self.st().set_memory_text(files()[self.pages.memory_file].read().into());
    }

    fn memory_edited(&mut self, text: String) {
        self.pages.memory_edits += 1;
        let (edit, file) = (self.pages.memory_edits, files()[self.pages.memory_file]);
        after(0.5, move |a| {
            if a.pages.memory_edits == edit && file.read() != text {
                file.write(&text);
            }
        });
    }

    fn compact_now(&mut self) {
        if self.pages.compacting {
            return;
        }
        self.pages.compacting = true;
        self.push_memory();
        std::thread::spawn(|| {
            compactor::compact_main(2);
            post(|a| {
                a.pages.compacting = false;
                a.push_memory();
                a.push_chat();
            });
        });
    }

    // ── Tools ──────────────────────────────────────────────────────────────

    pub(super) fn push_tools(&self) {
        let registry = &self.live.tools;
        let rows: Vec<ToolServerRow> = registry
            .servers()
            .into_iter()
            .map(|server| {
                let status = registry.status(&server.id);
                let tools = registry.tools_of(&server);
                let failed = server.enabled && matches!(status, ToolServerStatus::Failed(_));
                let status_text = if !server.enabled {
                    "off".to_string()
                } else {
                    match &status {
                        ToolServerStatus::Idle => if tools.is_empty() { "not connected yet" } else { "not connected" }.into(),
                        ToolServerStatus::Connecting => "connecting…".into(),
                        ToolServerStatus::Connected(1) => "connected · 1 tool".into(),
                        ToolServerStatus::Connected(n) => format!("connected · {n} tools"),
                        ToolServerStatus::Failed(m) => m.clone(),
                    }
                };
                let color = match (&status, server.enabled) {
                    (_, false) | (ToolServerStatus::Idle, _) => TERTIARY,
                    (ToolServerStatus::Connecting, _) => YELLOW,
                    (ToolServerStatus::Connected(_), _) => GREEN,
                    (ToolServerStatus::Failed(_), _) => RED,
                };
                let read_only = tools.iter().filter(|t| t.read_only).count();
                let testing = self.pages.testing.contains(&server.id) || status == ToolServerStatus::Connecting;
                let detail = match &server.kind {
                    Kind::McpUrl(s) => s.url.clone(),
                    Kind::McpCommand(s) => std::iter::once(&s.command).chain(&s.args).cloned().collect::<Vec<_>>().join(" "),
                    Kind::OpenApi(s) => s.base_url.clone().or_else(|| s.spec_url.clone()).unwrap_or_else(|| "Pasted spec".into()),
                };
                ToolServerRow {
                    id: server.id.as_str().into(),
                    name: server.name.as_str().into(),
                    kind: match server.kind {
                        Kind::McpUrl(_) => 0,
                        Kind::McpCommand(_) => 1,
                        Kind::OpenApi(_) => 2,
                    },
                    status_line: format!("{} · {status_text}", server.kind_label()).into(),
                    status_color: rgb(color),
                    failed,
                    enabled: server.enabled,
                    trusted: server.trusted,
                    tools: model(tools.iter().map(|t| ToolInfo { name: t.name.as_str().into(), read_only: t.read_only }).collect()),
                    tools_label: if tools.len() == 1 { "1 tool".into() } else { format!("{} tools", tools.len()).into() },
                    read_only_note: if server.trusted {
                        "· all run".into()
                    } else if read_only == 0 {
                        "· none read-only, so none run".into()
                    } else {
                        format!("· {read_only} read-only run").into()
                    },
                    detail: detail.into(),
                    test_title: if testing { "Connecting…" } else if status == ToolServerStatus::Idle { "Test" } else { "Reconnect" }.into(),
                    can_test: !testing && server.enabled,
                    editing: self.pages.editing_tool.as_deref() == Some(server.id.as_str()),
                }
            })
            .collect();
        self.st().set_servers(model(rows));
    }

    fn form_result(&self, edit: bool, working: bool, error: &str, added: &str, anyway: bool) {
        let st = self.st();
        if edit {
            st.set_e_working(working);
            st.set_e_error(error.into());
            st.set_e_added(added.into());
            st.set_e_save_anyway(anyway);
        } else {
            st.set_a_working(working);
            st.set_a_error(error.into());
            st.set_a_added(added.into());
            st.set_a_save_anyway(anyway);
        }
    }

    /// Tests and saves (adds, or saves the edit).
    fn tool_submit(&mut self, edit: bool) {
        let form = Form::read(&self.st(), edit);
        let editing = if edit { self.pages.editing_tool.clone() } else { None };
        if !form.complete() || (edit && editing.is_none()) {
            return;
        }
        let draft = form.draft(editing.as_deref());
        self.form_result(edit, true, "", "", false);
        let registry = self.live.tools.clone();
        std::thread::spawn(move || {
            let result = if edit { registry.update(&draft, true) } else { registry.add(&draft) };
            let count = registry.tools_of(&draft.server).len();
            post(move |a| {
                match result {
                    Err(e) => a.form_result(edit, false, &format!("Couldn't connect: {e}"), "", true),
                    Ok(()) => {
                        let tools = if count == 1 { "1 tool".to_string() } else { format!("{count} tools") };
                        if edit {
                            a.form_result(true, false, "", &format!("Saved · {tools}."), false);
                        } else {
                            Form::empty().write(&a.st(), false);
                            a.form_result(false, false, "", &format!("Added {} · {tools}.", draft.server.name), false);
                        }
                    }
                }
                a.push_tools();
            });
        });
    }

    /// Saves without a working connection.
    fn tool_save_anyway(&mut self, edit: bool) {
        let form = Form::read(&self.st(), edit);
        let editing = if edit { self.pages.editing_tool.clone() } else { None };
        if !form.complete() {
            return;
        }
        let draft = form.draft(editing.as_deref());
        if edit {
            let registry = self.live.tools.clone();
            std::thread::spawn(move || {
                registry.update(&draft, false).ok();
                post(|a| {
                    a.form_result(true, false, "", "Saved. It'll connect when it can.", false);
                    a.push_tools();
                });
            });
        } else {
            self.live.tools.add_without_testing(&draft);
            Form::empty().write(&self.st(), false);
            self.form_result(false, false, "", &format!("Saved {}. It'll connect when it can.", draft.server.name), false);
            self.push_tools();
        }
    }

    fn tool_edit(&mut self, id: &str) {
        if self.pages.editing_tool.as_deref() == Some(id) {
            self.pages.editing_tool = None;
        } else if let Some(server) = self.live.tools.server(id) {
            Form::of(&server, &self.live.tools).write(&self.st(), true);
            self.form_result(true, false, "", "", false);
            self.pages.editing_tool = Some(id.to_owned());
        }
        self.push_tools();
    }

    fn tool_test(&mut self, id: &str) {
        self.pages.testing.insert(id.to_owned());
        self.push_tools();
        let (registry, id) = (self.live.tools.clone(), id.to_owned());
        std::thread::spawn(move || {
            registry.reconnect(&id);
            post(move |a| {
                a.pages.testing.remove(&id);
                a.push_tools();
            });
        });
    }

    // ── Skills ─────────────────────────────────────────────────────────────

    pub(super) fn push_skills(&self) {
        let library = self.live.tools.skills();
        let st = self.st();
        st.set_skills(model(
            library
                .skills()
                .into_iter()
                .map(|s| SkillRow {
                    id: s.id().into(),
                    source: if s.imported {
                        "Imported".into()
                    } else {
                        s.folder.parent().and_then(|p| p.file_name()).map(|n| n.to_string_lossy().to_string()).unwrap_or_default().into()
                    },
                    name: s.name.into(),
                    description: s.description.into(),
                    enabled: s.enabled,
                    imported: s.imported,
                })
                .collect(),
        ));
        let folders = library.folders();
        st.set_skill_folders(model(
            folders
                .iter()
                .map(|f| FolderRow { name: f.file_name().map(|n| n.to_string_lossy().to_string()).unwrap_or_default().into(), path: f.display().to_string().into() })
                .collect(),
        ));
        st.set_suggest_claude_skills(tools::SkillLibrary::suggested_folder().is_some_and(|f| !folders.contains(&f)));
        st.set_skills_note(self.pages.skills_note.0.as_str().into());
        st.set_skills_note_error(self.pages.skills_note.1);
        st.set_importing(self.pages.importing);
    }

    fn skill(&self, id: &str) -> Option<tools::Skill> {
        self.live.tools.skills().skills().into_iter().find(|s| s.id() == id)
    }

    fn skills_note(&mut self, text: String, error: bool) {
        self.pages.skills_note = (text, error);
        self.push_skills();
    }

    fn skill_add_folder(&mut self, folder: std::path::PathBuf) {
        match self.live.tools.skills().add_folder(&folder) {
            Ok(()) => self.skills_note(String::new(), false),
            Err(e) => self.skills_note(e, true),
        }
    }

    // ── Control ────────────────────────────────────────────────────────────

    pub(super) fn push_control(&self) {
        let st = self.st();
        let s = settings::get();
        st.set_control_mode(match s.control_mode {
            settings::ControlMode::Off => 0,
            settings::ControlMode::Ask => 1,
            settings::ControlMode::Auto => 2,
        });
        st.set_move_mouse(s.control_move_mouse);
        st.set_max_steps(s.control_max_steps as f32);
        st.set_control_rules(s.control_instructions.into());
    }

    // ── Voice ──────────────────────────────────────────────────────────────

    pub(super) fn push_voice(&self) {
        let st = self.st();
        let s = settings::get();
        let picked = voice_settings().voice_id;
        let custom = s.custom_voices.get(elevenlabs::PROVIDER_ID).cloned().unwrap_or_default();
        let built_in = elevenlabs::built_in_voices();
        let mut tiles: Vec<VoiceTile> = built_in
            .iter()
            .map(|v| VoiceTile { id: v.id.as_str().into(), name: v.name.as_str().into(), detail: v.detail.as_str().into(), look: voice_look(&v.id), selected: v.id == picked, custom: false })
            .collect();
        tiles.extend(custom.iter().filter(|c| !built_in.iter().any(|b| b.id == c.id)).map(|v| VoiceTile {
            id: v.id.as_str().into(),
            name: v.name.as_str().into(),
            detail: v.detail.as_str().into(),
            look: voice_look(&v.id),
            selected: v.id == picked,
            custom: true,
        }));
        st.set_voices(model(tiles));
        st.set_speed_dimmed(model(SPEEDS.iter().map(|&x| !(0.7..=1.2).contains(&x)).collect()));
        st.set_speed_note("ElevenLabs only goes from 0.7x to 1.2x, so dimmed speeds play at the nearest limit.".into());
        st.set_voice_source_subtitle("Natural voices, streamed as they're written.".into());
        st.set_voice_needs_key(!keystore::has_key(elevenlabs::PROVIDER_ID) && !s.force_mock());
        let broken = keystore::key(elevenlabs::PROVIDER_ID).and_then(|k| elevenlabs::broken_message(elevenlabs::PROVIDER_ID, &k)).unwrap_or_default();
        let mut chars = broken.chars();
        st.set_voice_broken(chars.next().map(|c| c.to_uppercase().chain(chars).collect::<String>()).unwrap_or_default().into());
        st.set_adding_voice(self.pages.adding_voice);
        st.set_add_voice_message(self.pages.add_voice_message.as_str().into());
        let speed = SPEEDS.iter().position(|&x| (x - s.speech_speed).abs() < 0.01).unwrap_or(2);
        self.s().set_speed_index(speed as i32);
        st.set_vocabulary(model(s.vocabulary.iter().map(SharedString::from).collect()));
    }

    fn preview_voice(&mut self, name: &str) {
        self.speak(&format!("hi! i'm {} (ˆ▽ˆ)", name.to_lowercase()), None);
    }

    fn pick_voice(&mut self, id: &str) {
        settings::update(|s| {
            s.voice_choices.insert(elevenlabs::PROVIDER_ID.into(), id.into());
        });
        self.push_voice();
        let s = settings::get();
        let name = elevenlabs::built_in_voices()
            .into_iter()
            .map(|v| (v.id, v.name))
            .chain(s.custom_voices.get(elevenlabs::PROVIDER_ID).into_iter().flatten().map(|v| (v.id.clone(), v.name.clone())))
            .find(|v| v.0 == id)
            .map_or_else(|| "your voice".into(), |v| v.1);
        self.preview_voice(&name);
    }

    fn add_voice(&mut self, id: &str, name: &str) {
        let (id, typed) = (id.trim().to_owned(), name.trim().to_owned());
        if id.is_empty() || self.pages.adding_voice {
            return;
        }
        if !(10..=40).contains(&id.len()) || !id.chars().all(|c| c.is_ascii_alphanumeric()) {
            self.pages.add_voice_message = "That doesn't look like a voice ID (letters and numbers, like yj30vwTGJxSHezdAGsv9).".into();
            self.push_voice();
            return;
        }
        self.pages.adding_voice = true;
        self.pages.add_voice_message.clear();
        self.push_voice();
        std::thread::spawn(move || {
            let s = settings::get();
            let found = s.key(elevenlabs::PROVIDER_ID).and_then(|k| elevenlabs::lookup_voice(&id, &k));
            post(move |a| {
                let name = if !typed.is_empty() { typed } else { found.as_ref().map_or_else(|| "Custom voice".into(), |v| v.name.clone()) };
                let detail = found.as_ref().map_or_else(|| "Custom".into(), |v| v.detail.clone());
                settings::update(|s| {
                    let list = s.custom_voices.entry(elevenlabs::PROVIDER_ID.into()).or_default();
                    list.retain(|v| v.id != id);
                    list.push(settings::CustomVoice { id: id.clone(), name: name.clone(), detail });
                    s.voice_choices.insert(elevenlabs::PROVIDER_ID.into(), id.clone());
                });
                a.pages.adding_voice = false;
                a.pages.add_voice_message = if found.is_none() { "Added. Couldn't look up its name with this key, but it'll be used as-is.".into() } else { format!("Added {name}.") };
                a.push_voice();
                a.preview_voice(&name);
            });
        });
    }

    fn remove_voice(&mut self, id: &str) {
        settings::update(|s| {
            if let Some(list) = s.custom_voices.get_mut(elevenlabs::PROVIDER_ID) {
                list.retain(|v| v.id != id);
            }
            if s.voice_choices.get(elevenlabs::PROVIDER_ID).is_some_and(|v| v == id) {
                s.voice_choices.remove(elevenlabs::PROVIDER_ID);
            }
        });
        self.push_voice();
    }

    // ── conversation ───────────────────────────────────────────────────────

    pub(super) fn push_chat(&self) {
        let st = self.st();
        let store = store();
        match &self.session {
            None => {
                let main = store.main();
                let folded: Vec<&ChatEntry> = main.entries.iter().filter(|e| e.compacted && e.role != Role::Note).collect();
                let live: Vec<&ChatEntry> = main.entries.iter().filter(|e| !e.compacted).collect();
                st.set_chat(model(chat_lines(&live, false)));
                st.set_chat_folded(model(chat_lines(&folded, false)));
                st.set_chat_earlier(if folded.is_empty() && main.summary.is_empty() { SharedString::new() } else { format!("{} earlier messages are summarized in memory", folded.len()).into() });
                st.set_chat_summary(main.summary.as_str().into());
                st.set_chat_streaming(store.streaming_reply().unwrap_or_default().into());
                st.set_chat_thinking(self.voice == ui::Voice::Thinking);
            }
            Some(id) => match store.session(id) {
                Some(s) => {
                    let running = self.live.brain.agents.is_running(id);
                    let entries: Vec<&ChatEntry> = s.entries.iter().filter(|e| !e.compacted).collect();
                    st.set_chat(model(chat_lines(&entries, true)));
                    st.set_session_deleted(false);
                    st.set_session_id(id.as_str().into());
                    st.set_session_title(s.title.as_str().into());
                    st.set_session_status(status_line(&s, running).into());
                    st.set_session_state(if running { 1 } else { run_status(s.status) });
                    st.set_session_running(running);
                    st.set_session_has_report(s.report.is_some());
                    st.set_session_tool_calls(s.tool_calls as i32);
                    st.set_chat_thinking(running);
                    st.set_chat_streaming(SharedString::new());
                }
                None => {
                    st.set_chat(model(Vec::new()));
                    st.set_session_deleted(true);
                }
            },
        }
        st.set_sessions(model(
            store
                .temporary()
                .iter()
                .map(|s| {
                    let running = self.live.brain.agents.is_running(&s.id);
                    SessionRow {
                        id: s.id.as_str().into(),
                        title: s.title.as_str().into(),
                        subtitle: if running { "Working…".into() } else { brain::agents::ago(s.finished_at.unwrap_or(s.updated)).into() },
                        status: if running { 1 } else { run_status(s.status) },
                        unread: s.unread,
                    }
                })
                .collect(),
        ));
        self.push_memory();
    }

    fn send_message(&mut self, text: &str) {
        let text = text.trim().to_owned();
        if text.is_empty() {
            return;
        }
        self.st().set_chat_draft(SharedString::new());
        match self.session.clone() {
            Some(id) => {
                let host = self.live.host.clone();
                self.live.brain.agents.follow_up(&id, &text, None, host, None);
            }
            None => {
                self.clear_annotation();
                self.ask(text);
            }
        }
        self.push_chat();
    }

    // ── preferences that live outside the brain's settings ─────────────────

    /// Restores the switches the user set (settings.json, beside the brain's keys).
    pub(super) fn load_prefs(&mut self) {
        let s = settings::get();
        let flag = |k: &str, d: bool| s.other.get(k).and_then(serde_json::Value::as_bool).unwrap_or(d);
        let int = |k: &str, d: i64| s.other.get(k).and_then(serde_json::Value::as_i64).unwrap_or(d) as i32;
        let ui = self.s();
        ui.set_show_in_taskbar(flag("ui.showInTaskbar", true));
        ui.set_show_in_recordings(flag("ui.showInRecordings", true));
        ui.set_quick_peek(flag("ui.quickPeek", true));
        ui.set_hide_cursor(flag("ui.hideCursor", false));
        ui.set_voice_replies(flag("ui.voiceReplies", false));
        ui.set_cursor_color(int("cursor.color", 1));
        let st = self.st();
        st.set_cursor_style(int("cursor.style", 0));
        st.set_cursor_size(int("cursor.size", 0));
        st.set_prefer_builtin_mic(flag("audio.preferBuiltInMic", true));
        st.set_start_with_windows(os::starts_with_windows());
        match custom_cursor_file().and_then(|p| slint::Image::load_from_path(&p).ok()) {
            Some(image) => {
                st.set_custom_cursor(image);
                st.set_has_custom_cursor(true);
            }
            // "your own" without an image falls back to the classic pointer
            None if st.get_cursor_style() == 5 => st.set_cursor_style(0),
            None => {}
        }
        os::show_taskbar_button(ui.get_show_in_taskbar());
        self.push_cursor_shown();
    }

    /// A switch on a page changed: save it and act on it.
    pub(super) fn save_pref(&mut self, key: &str) {
        let (ui, st) = (self.s(), self.st());
        let json = |v: bool| serde_json::Value::Bool(v);
        let other = match key {
            "show-in-taskbar" => Some(("ui.showInTaskbar", json(ui.get_show_in_taskbar()))),
            "show-in-recordings" => Some(("ui.showInRecordings", json(ui.get_show_in_recordings()))),
            "quick-peek" => Some(("ui.quickPeek", json(ui.get_quick_peek()))),
            "hide-cursor" => Some(("ui.hideCursor", json(ui.get_hide_cursor()))),
            "voice-replies" => Some(("ui.voiceReplies", json(ui.get_voice_replies()))),
            "cursor-color" => Some(("cursor.color", ui.get_cursor_color().into())),
            "cursor-style" => Some(("cursor.style", st.get_cursor_style().into())),
            "cursor-size" => Some(("cursor.size", st.get_cursor_size().into())),
            "prefer-builtin-mic" => Some(("audio.preferBuiltInMic", json(st.get_prefer_builtin_mic()))),
            _ => None,
        };
        match key {
            "force-mock" => {
                let on = st.get_force_mock();
                settings::update(|s| s.force_mock = on);
                self.after_key_change();
            }
            "speed" => {
                let speed = SPEEDS[ui.get_speed_index().clamp(0, 4) as usize];
                settings::update(|s| s.speech_speed = speed);
            }
            "compact-percent" => {
                let p = f64::from(st.get_compact_percent().round()).clamp(2.0, 80.0);
                settings::update(|s| s.compact_percent = p);
                self.push_memory();
            }
            "control-mode" => {
                let mode = match st.get_control_mode() {
                    0 => settings::ControlMode::Off,
                    1 => settings::ControlMode::Ask,
                    _ => settings::ControlMode::Auto,
                };
                settings::update(|s| s.control_mode = mode);
            }
            "move-mouse" => {
                let on = st.get_move_mouse();
                settings::update(|s| s.control_move_mouse = on);
            }
            "max-steps" => {
                let n = st.get_max_steps().round().clamp(3.0, 25.0) as u32;
                settings::update(|s| s.control_max_steps = n);
            }
            "control-rules" => {
                let rules = st.get_control_rules().to_string();
                settings::update(|s| s.control_instructions = rules);
            }
            "start-with-windows" => os::set_start_with_windows(st.get_start_with_windows()),
            _ => {}
        }
        if let Some((k, v)) = other {
            settings::update(|s| {
                s.other.insert(k.into(), v);
            });
        }
    }
}

/// What the Settings pages and the conversation ask for.
pub(super) fn wire(st: &St) {
    st.on_open_chat(|| {
        with(|a| a.open_chat(None));
    });
    st.on_open_session(|id| {
        with(|a| a.open_chat(Some(id.into())));
    });
    // Models & Keys
    st.on_pick_brain_model(|id| {
        with(|a| {
            settings::update(|s| {
                s.brain_models.insert("anthropic".into(), id.into());
            });
            a.push_models();
            a.push_memory();
        });
    });
    st.on_pick_voice_model(|id| {
        with(|a| {
            settings::update(|s| {
                s.voice_models.insert(elevenlabs::PROVIDER_ID.into(), id.into());
            });
            a.push_models();
        });
    });
    st.on_pick_ears(|id| {
        with(|a| {
            settings::update(|s| s.ears = id.into());
            a.after_key_change();
        });
    });
    st.on_key_edit(|id| {
        with(|a| a.key_edit(&id, true));
    });
    st.on_key_cancel(|id| {
        with(|a| a.key_edit(&id, false));
    });
    st.on_key_save(|id, key| {
        with(|a| a.key_save(&id, &key));
    });
    st.on_key_test(|id| {
        with(|a| a.key_test(&id));
    });
    st.on_key_remove(|id| {
        with(|a| a.key_remove(&id));
    });
    st.on_key_get(|id| {
        if let Some(k) = KEYED.iter().find(|k| k.0 == id.as_str()) {
            os::open(k.3);
        }
    });
    st.on_run_latency(|| {
        with(App::run_latency);
    });
    // Memory
    st.on_compact_now(|| {
        with(App::compact_now);
    });
    st.on_memory_pick(|i| {
        with(|a| {
            a.pages.memory_edits += 1;
            let text = a.st().get_memory_text().to_string();
            let file = files()[a.pages.memory_file];
            if file.read() != text {
                file.write(&text);
            }
            a.pages.memory_file = i.clamp(0, 2) as usize;
            a.push_memory();
            a.load_memory_text();
        });
    });
    st.on_memory_edited(|text| {
        with(|a| a.memory_edited(text.into()));
    });
    st.on_reveal_memory(|| {
        with(|a| os::reveal(&files()[a.pages.memory_file].path()));
    });
    st.on_clear_history(|| {
        with(|a| {
            store().clear_main();
            a.s().set_modal(ui::Modal::None);
            a.push_chat();
            a.push_recent();
        });
    });
    // Tools
    st.on_tool_submit(|edit| {
        with(|a| a.tool_submit(edit));
    });
    st.on_tool_save_anyway(|edit| {
        with(|a| a.tool_save_anyway(edit));
    });
    st.on_tool_edit(|id| {
        with(|a| a.tool_edit(&id));
    });
    st.on_tool_close_edit(|| {
        with(|a| {
            a.pages.editing_tool = None;
            a.push_tools();
        });
    });
    st.on_tool_remove(|id| {
        with(|a| {
            a.live.tools.remove(&id);
            if a.pages.editing_tool.as_deref() == Some(id.as_str()) {
                a.pages.editing_tool = None;
            }
            a.push_tools();
        });
    });
    st.on_tool_test(|id| {
        with(|a| a.tool_test(&id));
    });
    st.on_tool_enabled(|id, on| {
        with(|a| {
            a.live.tools.set_enabled(&id, on);
            a.push_tools();
        });
    });
    st.on_tool_trusted(|id, on| {
        with(|a| {
            a.live.tools.set_trusted(&id, on);
            a.push_tools();
        });
    });
    st.on_form_changed(|edit| {
        with(|a| a.form_result(edit, false, "", "", false));
    });
    // Skills
    st.on_skill_import(|| {
        let Some(file) = rfd::FileDialog::new().set_title("Import a skill").add_filter("Skill", &["zip", "skill"]).pick_file() else { return };
        with(|a| {
            a.pages.importing = true;
            a.push_skills();
            let library = a.live.tools.skills().clone();
            std::thread::spawn(move || {
                let result = library.import_archive(&file);
                post(move |a| {
                    a.pages.importing = false;
                    match result {
                        Ok(()) => a.skills_note(String::new(), false),
                        Err(e) => a.skills_note(e, true),
                    }
                });
            });
        });
    });
    st.on_skill_add_folder(|| {
        if let Some(dir) = rfd::FileDialog::new().set_title("Add a skills folder").pick_folder() {
            with(|a| a.skill_add_folder(dir));
        }
    });
    st.on_skill_add_claude(|| {
        if let Some(dir) = tools::SkillLibrary::suggested_folder() {
            with(|a| a.skill_add_folder(dir));
        }
    });
    st.on_skill_enabled(|id, on| {
        with(|a| {
            if let Some(s) = a.skill(&id) {
                a.live.tools.skills().set_enabled(&s, on);
            }
            a.push_skills();
        });
    });
    st.on_skill_reveal(|id| {
        with(|a| {
            if let Some(s) = a.skill(&id) {
                os::reveal(&s.folder);
            }
        });
    });
    st.on_skill_remove(|id| {
        with(|a| {
            if let Some(s) = a.skill(&id) {
                a.live.tools.skills().remove(&s);
            }
            a.push_skills();
        });
    });
    st.on_folder_reveal(|path| os::reveal(std::path::Path::new(path.as_str())));
    st.on_folder_remove(|path| {
        with(|a| {
            a.live.tools.skills().remove_folder(std::path::Path::new(path.as_str()));
            a.push_skills();
        });
    });
    // Voice
    st.on_pick_voice(|id| {
        with(|a| a.pick_voice(&id));
    });
    st.on_remove_voice(|id| {
        with(|a| a.remove_voice(&id));
    });
    st.on_add_voice(|id, name| {
        with(|a| a.add_voice(&id, &name));
    });
    st.on_voice_retry(|| {
        with(|a| {
            if let Some(k) = keystore::key(elevenlabs::PROVIDER_ID) {
                elevenlabs::retry_voice(elevenlabs::PROVIDER_ID, &k);
            }
            a.push_voice();
            let name = voice_settings().voice_id;
            let name = elevenlabs::built_in_voices().into_iter().find(|v| v.id == name).map_or_else(|| "ElevenLabs".into(), |v| v.name);
            a.preview_voice(&name);
        });
    });
    st.on_add_word(|word| {
        with(|a| {
            let word = word.trim().to_owned();
            if !word.is_empty() {
                settings::update(|s| {
                    if !s.vocabulary.iter().any(|w| w.eq_ignore_ascii_case(&word)) {
                        s.vocabulary.push(word);
                    }
                });
            }
            a.push_voice();
        });
    });
    st.on_remove_word(|word| {
        with(|a| {
            settings::update(|s| s.vocabulary.retain(|w| w != word.as_str()));
            a.push_voice();
        });
    });
    // Cursor: your own image, copied into HeyDecent's folder
    st.on_upload_cursor(|| {
        let Some(file) = rfd::FileDialog::new().set_title("Choose a cursor image").add_filter("Image", &["png", "jpg", "jpeg", "gif", "bmp"]).pick_file() else { return };
        with(|a| {
            let ext = file.extension().map(|e| e.to_string_lossy().to_lowercase()).unwrap_or_else(|| "png".into());
            let copied = custom_cursor_file().and_then(|old| {
                std::fs::remove_file(old).ok();
                let dest = brain::data_dir().join(format!("cursor.{ext}"));
                std::fs::copy(&file, &dest).ok().map(|_| dest)
            });
            let image = copied.and_then(|p| slint::Image::load_from_path(&p).ok());
            let st = a.st();
            st.set_cursor_upload_failed(image.is_none());
            if let Some(image) = image {
                st.set_custom_cursor(image);
                st.set_has_custom_cursor(true);
                st.set_cursor_style(5);
                a.save_pref("cursor-style");
            }
        });
    });
    st.on_remove_cursor(|| {
        with(|a| {
            if let Some(p) = custom_cursor_file() {
                std::fs::remove_file(p).ok();
            }
            let st = a.st();
            st.set_has_custom_cursor(false);
            st.set_cursor_upload_failed(false);
            if st.get_cursor_style() == 5 {
                st.set_cursor_style(0);
                a.save_pref("cursor-style");
            }
        });
    });
    // the conversation
    st.on_send_message(|text| {
        with(|a| a.send_message(&text));
    });
    st.on_stop_session(|| {
        with(|a| {
            if let Some(id) = a.session.clone() {
                a.live.brain.agents.stop(&id);
            }
            a.push_chat();
        });
    });
    st.on_copy_report(|| {
        with(|a| {
            if let Some(report) = a.session.as_deref().and_then(|id| store().session(id)).and_then(|s| s.report) {
                os::copy(&report);
            }
        });
    });
    st.on_delete_session(|| {
        with(|a| {
            if let Some(id) = a.session.clone() {
                a.live.brain.agents.delete(&id);
            }
            a.s().set_modal(ui::Modal::None);
            a.open_chat(None);
        });
    });
    st.on_start_task(|task| {
        with(|a| {
            let task = task.trim().to_owned();
            if task.is_empty() {
                return;
            }
            let title: String = task.split_whitespace().take(6).collect::<Vec<_>>().join(" ");
            let host = a.live.host.clone();
            let id = a.live.brain.agents.start(&title, &task, None, host, None);
            a.st().set_new_task(SharedString::new());
            a.s().set_modal(ui::Modal::None);
            a.open_chat(Some(id));
        });
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn markdown_blocks() {
        let b = markdown("# Title\n\nSome text\nmore text\n\n- one\n  - two\n1. first\n---\n```\ncode\n```");
        let roles: Vec<i32> = b.iter().map(|l| l.role).collect();
        assert_eq!(roles, [4, 6, 5, 5, 5, 8, 7]);
        assert_eq!(b[1].text.as_str(), "Some text more text");
        assert_eq!((b[3].level, b[4].marker.as_str()), (1, "1."));
    }

    #[test]
    fn tool_form_names_and_drafts() {
        let mut f = Form::empty();
        f.url = "https://mcp.example.com/sse".into();
        f.header_value = "secret".into();
        assert_eq!(f.resolved_name(), "mcp.example.com");
        let d = f.draft(None);
        assert_eq!(d.secrets.get(&tools::header_field("Authorization")).map(String::as_str), Some("secret"));
        f.kind = 1;
        f.command = r#"npx -y "@scope/server-files" C:\Users"#.into();
        assert_eq!(f.resolved_name(), "Users");
        assert!(f.complete());
    }

    #[test]
    fn voice_looks_are_stable() {
        assert_eq!(voice_look("yj30vwTGJxSHezdAGsv9"), 12);
        assert!((0..12).contains(&voice_look("someOtherVoiceId123")));
    }
}
