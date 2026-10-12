//! The tools agents can use, from the servers and specs added in Settings → Tools, plus the skills tool.
//! Agents depend only on `agent_tools()` / `ready_tools()`, `call()` and `summary()`; the rest is for the
//! page. Every method blocks (connecting can take a minute): call from worker threads.

use super::mcp::{HttpTransport, McpClient, StdioTransport, ToolDescriptor, Transport, lock};
use super::openapi::{OpenApiConnection, OpenApiSpec};
use super::server::{
    AUTH_FIELD, Auth, Kind, KnownTool, Secrets, ToolServer, ToolServerDraft, ToolServerStatus, env_field, header_field, one_line,
};
use super::skills::{SKILLS_SERVER_ID, SkillLibrary, write_atomic};
use super::{AgentTool, ToolCallResult, app_dir, qualify};
use serde_json::Value;
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::mpsc::{self, RecvTimeoutError};
use std::sync::{Arc, Condvar, Mutex, MutexGuard};
use std::time::{Duration, Instant};

/// Output longer than this is cut, with a note.
pub const MAX_OUTPUT: usize = 40_000;
/// How long a failed server waits before agents try it again.
const RETRY_AFTER: Duration = Duration::from_secs(30);
/// How long one tool call may take.
const CALL_TIMEOUT: Duration = Duration::from_secs(120);
/// The app's own tools (the Mac's `mac__…`): never the user's search tool.
pub const BUILTIN_PREFIX: &str = "win__";

/// A live connection to one server or spec.
pub enum Connection {
    Mcp(Arc<McpClient>),
    OpenApi(OpenApiConnection),
}

impl Connection {
    /// `Err` when the connection itself failed (the registry reconnects next time); a tool that ran and
    /// failed comes back as an error result.
    fn call(&self, name: &str, input: &Value) -> Result<ToolCallResult, String> {
        match self {
            Self::Mcp(client) => client.call(name, input),
            Self::OpenApi(spec) => spec.call(name, input),
        }
    }

    pub fn close(&self) {
        if let Self::Mcp(client) = self {
            client.close();
        }
    }
}

type Observer = Arc<dyn Fn() + Send + Sync>;

/// The registry. Cheap to clone; every clone is the same registry.
#[derive(Clone)]
pub struct ToolRegistry(Arc<Inner>);

struct Inner {
    directory: PathBuf,
    secrets: Secrets,
    skills: SkillLibrary,
    state: Mutex<State>,
    /// Signalled when a connection attempt finishes or is dropped.
    settled: Condvar,
    observer: Mutex<Option<Observer>>,
}

#[derive(Default)]
struct State {
    /// Everything the user added, in order.
    servers: Vec<ToolServer>,
    /// Live status per server (idle until first used).
    statuses: HashMap<String, ToolServerStatus>,
    /// Tools seen on the current connection, per server.
    live_tools: HashMap<String, Vec<ToolDescriptor>>,
    connections: HashMap<String, Arc<Connection>>,
    /// Servers being connected, with the generation the attempt belongs to.
    connecting: HashMap<String, u64>,
    /// Bumped when a server is changed or removed, so a connection that finishes late is dropped.
    generations: HashMap<String, u64>,
    last_failure: HashMap<String, Instant>,
}

impl State {
    fn server(&self, id: &str) -> Option<&ToolServer> {
        self.servers.iter().find(|s| s.id == id)
    }

    fn generation(&self, id: &str) -> u64 {
        self.generations.get(id).copied().unwrap_or(0)
    }

    /// The server's tools: live if connected, else the ones seen last time.
    fn tools_of(&self, server: &ToolServer) -> Vec<KnownTool> {
        match self.live_tools.get(&server.id) {
            Some(live) => live.iter().map(|t| KnownTool { name: t.name.clone(), read_only: t.read_only }).collect(),
            None => server.known_tools.clone(),
        }
    }

    fn needs_connection(&self, id: &str) -> bool {
        if self.connections.contains_key(id) {
            return false;
        }
        let failed = matches!(self.statuses.get(id), Some(ToolServerStatus::Failed(_)));
        !(failed && self.last_failure.get(id).is_some_and(|t| t.elapsed() < RETRY_AFTER))
    }

    /// Closes a connection (returned, to close outside the lock) and forgets its live tools.
    fn drop_connection(&mut self, id: &str, status: Option<ToolServerStatus>) -> Option<Arc<Connection>> {
        *self.generations.entry(id.to_owned()).or_default() += 1;
        self.connecting.remove(id);
        self.live_tools.remove(id);
        match status {
            Some(status) => {
                self.statuses.insert(id.to_owned(), status);
                self.last_failure.insert(id.to_owned(), Instant::now());
            }
            None => {
                self.statuses.remove(id);
            }
        }
        self.connections.remove(id)
    }

    fn agent_tools(&self, only_connected: bool) -> Vec<AgentTool> {
        let mut taken = HashSet::new();
        let mut out = Vec::new();
        for server in self.servers.iter().filter(|s| s.enabled && (!only_connected || self.connections.contains_key(&s.id))) {
            for tool in self.live_tools.get(&server.id).into_iter().flatten().filter(|t| server.trusted || t.read_only) {
                let name = qualified_name(&server.name, &tool.name, &taken);
                taken.insert(name.clone());
                out.push(AgentTool {
                    server_id: server.id.clone(),
                    server_name: server.name.clone(),
                    name: tool.name.clone(),
                    qualified_name: name,
                    description: tool.description.clone(),
                    input_schema: tool.input_schema.clone(),
                    read_only: tool.read_only,
                });
            }
        }
        out
    }
}

impl ToolRegistry {
    /// The app's registry: `%APPDATA%\HeyDecent\tools`, secrets in Credential Manager, the app's skills.
    pub fn app() -> Self {
        Self::new(app_dir().join("tools"), Secrets::default(), SkillLibrary::app())
    }

    /// A registry saving to `directory` (tests use a temporary one).
    pub fn new(directory: PathBuf, secrets: Secrets, skills: SkillLibrary) -> Self {
        let servers = std::fs::read(directory.join("servers.json")).ok().and_then(|d| serde_json::from_slice(&d).ok()).unwrap_or_default();
        Self(Arc::new(Inner {
            directory,
            secrets,
            skills,
            state: Mutex::new(State { servers, ..State::default() }),
            settled: Condvar::new(),
            observer: Mutex::default(),
        }))
    }

    /// Called (on whatever thread made the change) whenever servers, statuses or tools change.
    pub fn set_observer(&self, observer: Box<dyn Fn() + Send + Sync>) {
        *lock(&self.0.observer) = Some(Arc::from(observer));
    }

    pub fn skills(&self) -> &SkillLibrary {
        &self.0.skills
    }

    pub fn secrets(&self) -> &Secrets {
        &self.0.secrets
    }

    fn state(&self) -> MutexGuard<'_, State> {
        lock(&self.0.state)
    }

    fn changed(&self) {
        let observer = lock(&self.0.observer).clone();
        if let Some(observer) = observer {
            observer();
        }
    }

    // MARK: Agents

    /// Tools agents may call right now: every tool on enabled, trusted servers, and only the read-only ones
    /// on enabled servers that aren't trusted, plus the skills tool. Connects what isn't yet (in parallel).
    pub fn agent_tools(&self) -> Vec<AgentTool> {
        let wanted: Vec<String> = {
            let state = self.state();
            state.servers.iter().filter(|s| s.enabled && state.needs_connection(&s.id)).map(|s| s.id.clone()).collect()
        };
        std::thread::scope(|scope| {
            for id in &wanted {
                scope.spawn(move || self.connect(id));
            }
        });
        let mut out = self.state().agent_tools(false);
        out.extend(self.0.skills.tools());
        out
    }

    /// The tools agents may call that are connected right now, without waiting to connect anything (for
    /// voice answers, which can't wait). Same trust rules as `agent_tools()`.
    pub fn ready_tools(&self) -> Vec<AgentTool> {
        let mut out = self.state().agent_tools(true);
        out.extend(self.0.skills.tools());
        out
    }

    /// Runs a tool. Never fails: failures come back as an error result the model can read.
    pub fn call(&self, tool: &AgentTool, input: &Value) -> ToolCallResult {
        if tool.server_id == SKILLS_SERVER_ID {
            return self.0.skills.read(input);
        }
        let (server, read_only) = {
            let state = self.state();
            match state.server(&tool.server_id).filter(|s| s.enabled) {
                Some(s) => (s.clone(), state.tools_of(s).iter().any(|t| t.name == tool.name && t.read_only)),
                None => return ToolCallResult::error(format!("Tool {} isn't available: its server was removed or turned off.", tool.name)),
            }
        };
        if !server.trusted && !read_only {
            return ToolCallResult::error(format!(
                "Tool {} isn't allowed: {} isn't trusted, so only read-only tools run.",
                tool.name, server.name
            ));
        }
        if !self.state().connections.contains_key(&server.id) {
            self.connect(&server.id);
        }
        let (connection, generation) = {
            let state = self.state();
            let Some(connection) = state.connections.get(&server.id).cloned() else {
                return ToolCallResult::error(match state.statuses.get(&server.id) {
                    Some(ToolServerStatus::Failed(message)) => format!("{} isn't connected: {message}", server.name),
                    _ => format!("{} isn't connected.", server.name),
                });
            };
            if !state.live_tools.get(&server.id).is_some_and(|tools| tools.iter().any(|t| t.name == tool.name)) {
                return ToolCallResult::error(format!("{} no longer has a tool named {}.", server.name, tool.name));
            }
            (connection, state.generation(&server.id))
        };
        match call_with_timeout(&connection, &tool.name, input) {
            Ok(result) => truncated(result),
            Err(error) => {
                // The connection broke (process quit, network gone, timeout): reconnect next time.
                let dropped = {
                    let mut state = self.state();
                    (state.generation(&server.id) == generation)
                        .then(|| state.drop_connection(&server.id, Some(ToolServerStatus::Failed(one_line(&error, 160)))))
                        .flatten()
                };
                if let Some(c) = dropped {
                    c.close();
                }
                self.0.settled.notify_all();
                self.changed();
                ToolCallResult::error(format!("{} failed: {error}", tool.name))
            }
        }
    }

    /// One line for the main AI's prompt, e.g. "Agents can use: Brave Search (web search), Docs API (3 tools)."
    pub fn summary(&self) -> String {
        let state = self.state();
        let parts: Vec<String> = state
            .servers
            .iter()
            .filter(|s| s.enabled)
            .filter_map(|server| {
                let usable: Vec<String> =
                    state.tools_of(server).into_iter().filter(|t| server.trusted || t.read_only).map(|t| t.name).collect();
                if usable.is_empty() {
                    return None;
                }
                let detail = if usable.len() <= 3 { usable.join(", ") } else { format!("{} tools", usable.len()) };
                Some(format!("{} ({detail})", server.name))
            })
            .collect();
        if parts.is_empty() { String::new() } else { format!("Agents can use: {}.", parts.join(", ")) }
    }

    /// Like the Mac's `-ask`: starts connecting, then waits up to `timeout` until some server's tools are
    /// ready, there are no servers, or every one failed. True when tools are ready.
    pub fn wait_until_ready(&self, timeout: Duration) -> bool {
        self.connect_idle();
        let deadline = Instant::now() + timeout;
        let mut state = self.state();
        loop {
            let enabled: Vec<&ToolServer> = state.servers.iter().filter(|s| s.enabled).collect();
            if !state.agent_tools(true).is_empty() {
                return true;
            }
            let all_failed = enabled.iter().all(|s| matches!(state.statuses.get(&s.id), Some(ToolServerStatus::Failed(_))));
            let now = Instant::now();
            if enabled.is_empty() || all_failed || now >= deadline {
                return false;
            }
            state = self.0.settled.wait_timeout(state, (deadline - now).min(Duration::from_millis(300))).map_or_else(|e| e.into_inner().0, |r| r.0);
        }
    }

    // MARK: Servers

    pub fn servers(&self) -> Vec<ToolServer> {
        self.state().servers.clone()
    }

    pub fn server(&self, id: &str) -> Option<ToolServer> {
        self.state().server(id).cloned()
    }

    /// The server's tools: live if connected, else the ones seen last time.
    pub fn tools_of(&self, server: &ToolServer) -> Vec<KnownTool> {
        self.state().tools_of(server)
    }

    pub fn status(&self, id: &str) -> ToolServerStatus {
        self.state().statuses.get(id).cloned().unwrap_or_default()
    }

    /// A saved secret, for the edit form.
    pub fn secret(&self, id: &str, field: &str) -> Option<String> {
        self.0.secrets.get(id, field)
    }

    /// The pasted OpenAPI spec saved for a server, if any (for editing).
    pub fn pasted_spec(&self, id: &str) -> Option<String> {
        std::fs::read_to_string(self.spec_file(id)).ok()
    }

    /// Tests a new server and saves it if it connects. Nothing is saved when it fails.
    pub fn add(&self, draft: &ToolServerDraft) -> Result<(), String> {
        let (connection, tools) =
            Self::open(&draft.server, &draft.secrets, draft.spec_text.as_deref()).map_err(|e| one_line(&e, 300))?;
        if let Err(e) = self.save(draft) {
            connection.close();
            return Err(one_line(&e, 300));
        }
        {
            let mut state = self.state();
            let id = draft.server.id.clone();
            let mut saved = draft.server.clone();
            saved.known_tools = known(&tools);
            replace(&mut state.servers, saved);
            self.persist(&state.servers);
            state.statuses.insert(id.clone(), ToolServerStatus::Connected(tools.len()));
            state.connections.insert(id.clone(), Arc::new(connection));
            state.live_tools.insert(id, tools);
        }
        self.changed();
        Ok(())
    }

    /// Changes a saved server (same id; Enabled and Trusted kept). Tests the new settings first unless
    /// `test` is false; changes nothing if the test fails.
    pub fn update(&self, draft: &ToolServerDraft, test: bool) -> Result<(), String> {
        let Some(old) = self.server(&draft.server.id) else { return Err("That tool was removed.".into()) };
        let mut draft = draft.clone();
        draft.server.enabled = old.enabled;
        draft.server.trusted = old.trusted;
        draft.server.known_tools = old.known_tools.clone();
        let opened = if test {
            Some(Self::open(&draft.server, &draft.secrets, draft.spec_text.as_deref()).map_err(|e| one_line(&e, 300))?)
        } else {
            None
        };
        let dropped = self.state().drop_connection(&old.id, None);
        if let Some(c) = dropped {
            c.close();
        }
        self.0.settled.notify_all();
        // Secrets and a pasted spec the new settings no longer use.
        let fields = draft.server.secret_fields();
        for field in old.secret_fields().into_iter().filter(|f| !fields.contains(f)) {
            self.0.secrets.remove(&old.id, &field);
        }
        if draft.spec_text.as_deref().is_none_or(str::is_empty) {
            std::fs::remove_file(self.spec_file(&old.id)).ok();
        }
        if let Err(e) = self.save(&draft) {
            if let Some((c, _)) = opened {
                c.close();
            }
            self.changed();
            return Err(e);
        }
        match opened {
            Some((connection, tools)) => {
                let mut state = self.state();
                if let Some(s) = state.servers.iter_mut().find(|s| s.id == old.id) {
                    s.known_tools = known(&tools);
                }
                self.persist(&state.servers);
                if draft.server.enabled {
                    state.statuses.insert(old.id.clone(), ToolServerStatus::Connected(tools.len()));
                    state.connections.insert(old.id.clone(), Arc::new(connection));
                    state.live_tools.insert(old.id.clone(), tools);
                } else {
                    connection.close();
                }
            }
            None if draft.server.enabled => self.connect_in_background(&old.id),
            None => {}
        }
        self.changed();
        Ok(())
    }

    /// Saves a server without a working connection ("Save anyway").
    pub fn add_without_testing(&self, draft: &ToolServerDraft) {
        if let Err(e) = self.save(draft) {
            self.state().statuses.insert(draft.server.id.clone(), ToolServerStatus::Failed(e));
        }
        self.changed();
    }

    pub fn remove(&self, id: &str) {
        let Some(server) = self.server(id) else { return };
        let dropped = self.state().drop_connection(id, None);
        if let Some(c) = dropped {
            c.close();
        }
        self.0.settled.notify_all();
        for field in server.secret_fields() {
            self.0.secrets.remove(id, &field);
        }
        std::fs::remove_file(self.spec_file(id)).ok();
        {
            let mut state = self.state();
            state.servers.retain(|s| s.id != id);
            self.persist(&state.servers);
        }
        self.changed();
    }

    pub fn set_enabled(&self, id: &str, on: bool) {
        self.edit(id, |s| s.enabled = on);
        if on {
            self.connect_in_background(id);
        } else {
            let dropped = self.state().drop_connection(id, None);
            if let Some(c) = dropped {
                c.close();
            }
            self.0.settled.notify_all();
        }
        self.changed();
    }

    pub fn set_trusted(&self, id: &str, on: bool) {
        self.edit(id, |s| s.trusted = on);
        self.changed();
    }

    /// Closes the connection and opens a new one (blocking).
    pub fn reconnect(&self, id: &str) {
        let dropped = self.state().drop_connection(id, None);
        if let Some(c) = dropped {
            c.close();
        }
        self.0.settled.notify_all();
        self.changed();
        self.connect(id);
    }

    /// Connects every enabled server that hasn't been tried yet, in the background (at startup, and when
    /// the page opens).
    pub fn connect_idle(&self) {
        let idle: Vec<String> = {
            let state = self.state();
            state.servers.iter().filter(|s| s.enabled && !state.statuses.contains_key(&s.id)).map(|s| s.id.clone()).collect()
        };
        for id in idle {
            self.connect_in_background(&id);
        }
    }

    fn connect_in_background(&self, id: &str) {
        let (registry, id) = (self.clone(), id.to_owned());
        std::thread::spawn(move || registry.connect(&id));
    }

    // MARK: Connecting

    /// Opens a connection (or waits for the one already opening).
    fn connect(&self, id: &str) {
        let mut state = self.state();
        if state.connecting.contains_key(id) {
            while state.connecting.contains_key(id) {
                state = self.0.settled.wait(state).unwrap_or_else(std::sync::PoisonError::into_inner);
            }
            return;
        }
        let Some(server) = state.server(id).filter(|s| s.enabled).cloned() else { return };
        if state.connections.contains_key(id) {
            return;
        }
        let generation = state.generation(id);
        state.statuses.insert(id.to_owned(), ToolServerStatus::Connecting);
        state.connecting.insert(id.to_owned(), generation);
        drop(state);
        self.changed();

        let secrets = self.0.secrets.all(&server);
        let spec = std::fs::read_to_string(self.spec_file(id)).ok();
        let result = Self::open(&server, &secrets, spec.as_deref());

        let mut state = self.state();
        if state.connecting.get(id) == Some(&generation) {
            state.connecting.remove(id);
        }
        self.0.settled.notify_all();
        let current = state.generation(id) == generation && state.server(id).is_some_and(|s| s.enabled);
        if !current {
            drop(state);
            if let Ok((connection, _)) = result {
                connection.close();
            }
            return;
        }
        match result {
            Ok((connection, tools)) => {
                let known = known(&tools);
                state.statuses.insert(id.to_owned(), ToolServerStatus::Connected(tools.len()));
                state.connections.insert(id.to_owned(), Arc::new(connection));
                state.live_tools.insert(id.to_owned(), tools);
                state.last_failure.remove(id);
                if let Some(s) = state.servers.iter_mut().find(|s| s.id == id)
                    && s.known_tools != known
                {
                    s.known_tools = known;
                    self.persist(&state.servers);
                }
            }
            Err(error) => {
                state.statuses.insert(id.to_owned(), ToolServerStatus::Failed(one_line(&error, 300)));
                state.last_failure.insert(id.to_owned(), Instant::now());
            }
        }
        drop(state);
        self.changed();
    }

    /// Builds the connection for a server and lists its tools (blocking; for `-probeMCP` too).
    pub fn open(server: &ToolServer, secrets: &HashMap<String, String>, spec_text: Option<&str>) -> Result<(Connection, Vec<ToolDescriptor>), String> {
        let secret = |field: String| secrets.get(&field).cloned().unwrap_or_default();
        match &server.kind {
            Kind::McpUrl(s) => {
                let url = s.url.trim();
                let valid = url.split_once("://").is_some_and(|(scheme, rest)| {
                    scheme.to_ascii_lowercase().starts_with("http") && !rest.split(['/', '?', '#']).next().unwrap_or("").is_empty()
                });
                if !valid {
                    return Err(format!("“{}” isn't an http(s) URL.", s.url));
                }
                let headers = s.headers.iter().map(|h| (h.name.clone(), secret(header_field(&h.name)))).collect();
                let client = McpClient::new(Transport::Http(HttpTransport::new(url.to_owned(), headers)), Duration::from_secs(15), CALL_TIMEOUT);
                handshake(client, Duration::from_secs(15))
            }
            Kind::McpCommand(s) => {
                let env: Vec<(String, String)> = s
                    .env
                    .iter()
                    .map(|v| (v.name.clone(), if v.secret { secret(env_field(&v.name)) } else { v.value.clone().unwrap_or_default() }))
                    .collect();
                let transport = StdioTransport::launch(&s.command, &s.args, &env)?;
                // First runs of npx/uvx download the server, so commands get longer than URLs.
                let client = McpClient::new(Transport::Stdio(transport), Duration::from_secs(60), CALL_TIMEOUT);
                handshake(client, Duration::from_secs(60))
            }
            Kind::OpenApi(s) => {
                let spec: OpenApiSpec = OpenApiConnection::load(spec_text, s.spec_url.as_deref())?;
                if spec.operations.is_empty() {
                    return Err("The spec has no operations.".into());
                }
                let headers = match &s.auth {
                    Auth::None => Vec::new(),
                    Auth::Header { name } => vec![(name.clone(), secret(AUTH_FIELD.into()))],
                    Auth::Bearer => vec![("Authorization".to_owned(), format!("Bearer {}", secret(AUTH_FIELD.into())))],
                };
                let base_url = s.base_url.as_deref().map(str::trim).filter(|b| !b.is_empty()).map(str::to_owned);
                if base_url.is_none() && spec.server_url.is_none() {
                    return Err("The spec doesn't say where the API lives. Add a base URL.".into());
                }
                let connection = OpenApiConnection { spec, base_url, headers };
                let tools = connection.tools();
                Ok((Connection::OpenApi(connection), tools))
            }
        }
    }

    // MARK: Saving

    fn spec_file(&self, id: &str) -> PathBuf {
        self.0.directory.join("specs").join(format!("{id}.json"))
    }

    fn persist(&self, servers: &[ToolServer]) {
        let file = self.0.directory.join("servers.json");
        let saved = std::fs::create_dir_all(&self.0.directory)
            .and_then(|()| write_atomic(&file, &serde_json::to_vec_pretty(servers).unwrap_or_default()));
        if let Err(e) = saved {
            eprintln!("tools: couldn't save servers.json: {e}");
        }
    }

    /// Writes a draft's secrets and pasted spec, then adds its server.
    fn save(&self, draft: &ToolServerDraft) -> Result<(), String> {
        let id = &draft.server.id;
        for (field, value) in draft.secrets.iter().filter(|(_, v)| !v.is_empty()) {
            self.0.secrets.set(id, field, value)?;
        }
        if let Some(text) = draft.spec_text.as_deref().filter(|t| !t.is_empty()) {
            let file = self.spec_file(id);
            write_file(&file, text).map_err(|e| format!("Couldn't save the spec: {e}"))?;
        }
        let mut state = self.state();
        replace(&mut state.servers, draft.server.clone());
        self.persist(&state.servers);
        Ok(())
    }

    fn edit(&self, id: &str, change: impl FnOnce(&mut ToolServer)) {
        let mut state = self.state();
        if let Some(s) = state.servers.iter_mut().find(|s| s.id == id) {
            change(s);
            self.persist(&state.servers);
        }
    }
}

fn write_file(file: &Path, text: &str) -> std::io::Result<()> {
    if let Some(dir) = file.parent() {
        std::fs::create_dir_all(dir)?;
    }
    write_atomic(file, text.as_bytes())
}

fn replace(servers: &mut Vec<ToolServer>, server: ToolServer) {
    match servers.iter_mut().find(|s| s.id == server.id) {
        Some(s) => *s = server,
        None => servers.push(server),
    }
}

fn known(tools: &[ToolDescriptor]) -> Vec<KnownTool> {
    tools.iter().map(|t| KnownTool { name: t.name.clone(), read_only: t.read_only }).collect()
}

/// Says hello and lists the tools, all within `timeout` (the process is stopped if it takes longer).
fn handshake(client: McpClient, timeout: Duration) -> Result<(Connection, Vec<ToolDescriptor>), String> {
    let client = Arc::new(client);
    let (done, finished) = mpsc::channel();
    let worker = Arc::clone(&client);
    std::thread::spawn(move || done.send(worker.start().and_then(|()| worker.tools())).ok());
    match finished.recv_timeout(timeout) {
        Ok(Ok(tools)) => Ok((Connection::Mcp(client), tools)),
        Ok(Err(e)) => {
            client.close();
            Err(e)
        }
        Err(RecvTimeoutError::Timeout | RecvTimeoutError::Disconnected) => {
            client.close();
            Err(format!("Connecting timed out after {} s.", timeout.as_secs()))
        }
    }
}

/// A call that gives up after 120 s even if the connection doesn't.
fn call_with_timeout(connection: &Arc<Connection>, name: &str, input: &Value) -> Result<ToolCallResult, String> {
    let (done, finished) = mpsc::channel();
    let (worker, tool, args) = (Arc::clone(connection), name.to_owned(), input.clone());
    std::thread::spawn(move || done.send(worker.call(&tool, &args)).ok());
    finished.recv_timeout(CALL_TIMEOUT).unwrap_or_else(|_| Err(format!("{name} timed out after {} s.", CALL_TIMEOUT.as_secs())))
}

// MARK: Names and output

/// `server__tool`, only `[a-zA-Z0-9_-]`, at most 64 characters, unique among `taken`.
pub fn qualified_name(server: &str, tool: &str, taken: &HashSet<String>) -> String {
    let ascii: String =
        qualify(server, tool).chars().map(|c| if c.is_ascii_alphanumeric() || c == '_' || c == '-' { c } else { '_' }).collect();
    let mut name = if ascii.is_empty() { "tool".to_owned() } else { ascii.clone() };
    let mut n = 2;
    while taken.contains(&name) {
        let suffix = format!("_{n}");
        name = format!("{}{suffix}", &ascii[..ascii.len().min(64 - suffix.len())]);
        n += 1;
    }
    name
}

fn truncated(result: ToolCallResult) -> ToolCallResult {
    let count = result.text.chars().count();
    if count <= MAX_OUTPUT {
        return result;
    }
    let text: String = result.text.chars().take(MAX_OUTPUT).collect();
    ToolCallResult {
        text: format!("{text}\n\n[Output cut: showed the first {MAX_OUTPUT} of {count} characters.]"),
        is_error: result.is_error,
        image: None,
    }
}

// MARK: Tool search (the brain keeps big tool sets small)

/// Servers whose name, tool names or descriptions share words with the question (best three), so a
/// weather question keeps the weather tools loaded.
pub fn relevant_servers(text: &str, tools: &[AgentTool]) -> HashSet<String> {
    const STOP: [&str; 26] = [
        "the", "and", "for", "you", "can", "what", "how", "with", "this", "that", "from", "about", "please", "right", "now",
        "today", "tell", "show", "get", "find", "want", "need", "like", "some", "into", "your",
    ];
    let lower = text.to_lowercase();
    let words: HashSet<&str> =
        lower.split(|c: char| !c.is_alphanumeric()).filter(|w| w.chars().count() >= 3 && !STOP.contains(w)).collect();
    if words.is_empty() {
        return HashSet::new();
    }
    let mut scores: HashMap<&str, usize> = HashMap::new();
    for tool in tools {
        let hay = format!("{} {} {}", tool.server_name, tool.name, tool.description).to_lowercase();
        let hits = words.iter().filter(|w| hay.contains(**w)).count();
        if hits > 0 {
            *scores.entry(tool.server_id.as_str()).or_default() += hits;
        }
    }
    let mut ranked: Vec<(&str, usize)> = scores.into_iter().collect();
    ranked.sort_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(b.0)));
    ranked.into_iter().take(3).map(|(id, _)| id.to_owned()).collect()
}

/// The user's web search tool, if one is attached (Tavily, Firecrawl, Exa…).
pub fn search_tool(tools: &[AgentTool]) -> Option<&AgentTool> {
    let candidates: Vec<&AgentTool> = tools
        .iter()
        .filter(|t| t.name.to_lowercase().contains("search") && !t.qualified_name.starts_with(BUILTIN_PREFIX) && t.server_id != SKILLS_SERVER_ID)
        .collect();
    candidates.iter().find(|t| t.name.to_lowercase().contains("web")).or(candidates.first()).copied()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tools::mcp::live_processes;
    use crate::tools::openapi::tests::PET_SPEC;
    use crate::tools::server::{EnvVar, McpCommandSettings, OpenApiSettings, new_id};
    use serde_json::json;

    fn valid(name: &str) -> bool {
        (1..=64).contains(&name.len()) && name.chars().all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-')
    }

    #[test]
    fn names() {
        let none = HashSet::new();
        let a = qualified_name("Brave Search", "web.search", &none);
        assert_eq!(a, "Brave_Search__web_search", "server__tool, cleaned");
        let b = qualified_name("Café ☕️ Docs", "größe/lesen", &none);
        assert!(valid(&b), "non-ASCII becomes _: {b}");
        let long = qualified_name(&"s".repeat(50), &"t".repeat(90), &none);
        assert!(long.len() == 64 && valid(&long), "at most 64");
        let dup = qualified_name("Brave Search", "web.search", &HashSet::from([a]));
        assert_eq!(dup, "Brave_Search__web_search_2", "duplicates get a suffix");
        let dup_long = qualified_name(&"s".repeat(50), &"t".repeat(90), &HashSet::from([long]));
        assert!(dup_long.len() == 64 && dup_long.ends_with("_2") && valid(&dup_long), "suffix stays within 64");
    }

    #[test]
    fn truncation() {
        let small = ToolCallResult::ok("hi");
        assert_eq!(truncated(small.clone()), small);
        let big = truncated(ToolCallResult { text: "x".repeat(50_000), is_error: true, image: Some(vec![1]) });
        assert!(big.text.chars().count() < 40_200 && big.text.ends_with("[Output cut: showed the first 40000 of 50000 characters.]"));
        assert!(big.is_error && big.image.is_none());
    }

    fn tool(server: &str, server_name: &str, name: &str, description: &str) -> AgentTool {
        AgentTool {
            server_id: server.into(),
            server_name: server_name.into(),
            name: name.into(),
            qualified_name: name.into(),
            description: description.into(),
            input_schema: json!({ "type": "object" }),
            read_only: true,
        }
    }

    #[test]
    fn tool_search() {
        let weather = tool("w", "OpenWeather", "current_weather", "Current weather for coordinates.");
        let docs = tool("c", "Context7", "get_docs", "Library documentation.");
        let picked = relevant_servers("what's the weather in dhaka right now?", &[weather.clone(), docs.clone()]);
        assert_eq!(picked, HashSet::from(["w".to_owned()]), "the question's servers stay loaded");
        assert!(relevant_servers("tell me a joke", &[weather, docs]).is_empty(), "unrelated questions load none up front");
        let tools = [
            tool("a", "Docs", "search_docs", ""),
            tool("b", "Tavily", "tavily_web_search", ""),
            tool(SKILLS_SERVER_ID, "Skills", "search", ""),
            AgentTool { qualified_name: format!("{BUILTIN_PREFIX}web_search"), ..tool("x", "PC", "web_search", "") },
        ];
        assert_eq!(search_tool(&tools).map(|t| t.name.as_str()), Some("tavily_web_search"), "prefers web search");
        assert_eq!(search_tool(&tools[..1]).map(|t| t.name.as_str()), Some("search_docs"));
        assert!(search_tool(&tools[2..]).is_none(), "never skills or built-in tools");
    }

    struct Scratch(PathBuf);
    impl Drop for Scratch {
        fn drop(&mut self) {
            std::fs::remove_dir_all(&self.0).ok();
        }
    }

    fn scratch() -> (Scratch, Secrets, SkillLibrary) {
        let dir = std::env::temp_dir().join(format!("heydecent-tools-test-{}", new_id()));
        let skills = SkillLibrary::new(dir.join("skills"), dir.join("skills.json"));
        (Scratch(dir), Secrets::new(format!("com.heydecent.selftest.tools.{}", new_id())), skills)
    }

    #[test]
    fn registry_with_an_openapi_spec() {
        let (dir, secrets, skills) = scratch();
        let registry = ToolRegistry::new(dir.0.clone(), secrets.clone(), skills);
        let changes = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let counter = Arc::clone(&changes);
        registry.set_observer(Box::new(move || {
            counter.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        }));
        assert!(registry.summary().is_empty());
        let server = ToolServer::new("Pets API", Kind::OpenApi(OpenApiSettings { spec_url: None, base_url: None, auth: Auth::Bearer }));
        let mut draft = ToolServerDraft::new(server.clone());
        draft.secrets.insert(AUTH_FIELD.into(), "tok-xyz".into());
        draft.spec_text = Some(PET_SPEC.into());
        registry.add(&draft).unwrap();
        assert!(changes.load(std::sync::atomic::Ordering::SeqCst) > 0, "observer told");
        let names: Vec<String> = registry.agent_tools().into_iter().map(|t| t.name).collect();
        assert_eq!(names, ["getPet"], "untrusted spec → GET only");
        assert_eq!(registry.summary(), "Agents can use: Pets API (getPet).");
        assert_eq!(registry.status(&server.id), ToolServerStatus::Connected(3));
        assert!(dir.0.join("specs").join(format!("{}.json", server.id)).exists(), "spec saved beside servers.json");
        let saved = std::fs::read_to_string(dir.0.join("servers.json")).unwrap();
        assert!(!saved.contains("tok-xyz") && secrets.get(&server.id, AUTH_FIELD).as_deref() == Some("tok-xyz"), "token in Credential Manager only");
        let refused = registry.call(&tool(&server.id, "Pets API", "createPet", ""), &json!({}));
        assert!(refused.is_error && refused.text.contains("isn't trusted"), "{}", refused.text);
        registry.set_trusted(&server.id, true);
        assert_eq!(registry.agent_tools().len(), 3, "trusted spec → every operation");
        let missing = registry.call(&tool(&server.id, "Pets API", "nope", ""), &json!({}));
        assert!(missing.text.contains("no longer has a tool named nope"), "{}", missing.text);
        registry.remove(&server.id);
        assert!(registry.servers().is_empty() && secrets.get(&server.id, AUTH_FIELD).is_none(), "removed with its secret");
        let gone = registry.call(&tool(&server.id, "Pets API", "getPet", ""), &json!({}));
        assert!(gone.text.contains("isn't available"));
    }

    /// A fake MCP server in PowerShell (Windows always has it): the Mac self-test's python server.
    const SERVER_SCRIPT: &str = r#"
        $ProgressPreference = 'SilentlyContinue'
        $tools = @(
            @{ name = 'echo'; description = 'Echo text'; annotations = @{ readOnlyHint = $true }; inputSchema = @{ type = 'object'; properties = @{ text = @{ type = 'string' } }; required = @('text') } },
            @{ name = 'env'; description = 'Read an env var'; annotations = @{ readOnlyHint = $true }; inputSchema = @{ type = 'object' } },
            @{ name = 'big'; description = 'Lots of output'; annotations = @{ readOnlyHint = $true }; inputSchema = @{ type = 'object' } },
            @{ name = 'write_note'; description = 'Writes'; inputSchema = @{ type = 'object' } },
            @{ name = 'crash'; description = 'Quits'; inputSchema = @{ type = 'object' } }
        )
        function Send($m) { [Console]::Out.WriteLine(($m | ConvertTo-Json -Compress -Depth 10)); [Console]::Out.Flush() }
        while ($null -ne ($line = [Console]::In.ReadLine())) {
            $m = $line | ConvertFrom-Json
            if ($null -eq $m.id) { continue }
            $p = $m.params
            if ($m.method -eq 'initialize') {
                [Console]::Error.WriteLine('selftest server starting')
                Send @{ jsonrpc = '2.0'; id = $m.id; result = @{ protocolVersion = $p.protocolVersion; capabilities = @{ tools = @{} }; serverInfo = @{ name = 'selftest'; version = '1' } } }
            } elseif ($m.method -eq 'tools/list') {
                if ($null -eq $p.cursor) { Send @{ jsonrpc = '2.0'; id = $m.id; result = @{ tools = @($tools[0..1]); nextCursor = 'page2' } } }
                else { Send @{ jsonrpc = '2.0'; id = $m.id; result = @{ tools = @($tools[2..4]) } } }
            } elseif ($m.method -eq 'tools/call') {
                $name = $p.name; $a = $p.arguments
                if ($name -eq 'crash') { [Console]::Error.WriteLine('crashing on purpose'); exit 3 }
                Send @{ jsonrpc = '2.0'; method = 'notifications/message'; params = @{ level = 'info'; data = 'working' } }
                $text = $null
                if ($name -eq 'echo') { $text = 'echo: ' + $a.text }
                elseif ($name -eq 'env') { $text = [Environment]::GetEnvironmentVariable($a.name); if ($null -eq $text) { $text = '(unset)' } }
                elseif ($name -eq 'big') { $text = 'x' * 50000 }
                elseif ($name -eq 'write_note') { $text = 'wrote it' }
                if ($null -eq $text) { Send @{ jsonrpc = '2.0'; id = $m.id; error = @{ code = -32602; message = 'Unknown tool ' + $name } } }
                else { Send @{ jsonrpc = '2.0'; id = $m.id; result = @{ content = @(@{ type = 'text'; text = $text }); isError = $false } } }
            } else {
                Send @{ jsonrpc = '2.0'; id = $m.id; error = @{ code = -32601; message = 'Method not found' } }
            }
        }
    "#;

    fn base64(bytes: &[u8]) -> String {
        const ABC: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
        let mut out = String::new();
        for chunk in bytes.chunks(3) {
            let n = chunk.iter().enumerate().fold(0u32, |n, (i, b)| n | u32::from(*b) << (16 - 8 * i));
            for i in 0..4 {
                out.push(if i <= chunk.len() { ABC[(n >> (18 - 6 * i) & 63) as usize] as char } else { '=' });
            }
        }
        out
    }

    fn powershell_args() -> Vec<String> {
        let script: Vec<u8> = SERVER_SCRIPT.encode_utf16().flat_map(u16::to_le_bytes).collect();
        vec!["-NoProfile".into(), "-NonInteractive".into(), "-EncodedCommand".into(), base64(&script)]
    }

    fn wait_for(what: impl Fn() -> bool) -> bool {
        let deadline = Instant::now() + Duration::from_secs(5);
        while !what() && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(50));
        }
        what()
    }

    #[test]
    fn registry_with_a_stdio_server() {
        assert_eq!(base64(b"Man"), "TWFu");
        assert_eq!(base64(b"Ma"), "TWE=");
        let (dir, secrets, skills) = scratch();
        let registry = ToolRegistry::new(dir.0.clone(), secrets.clone(), skills);
        let server = ToolServer::new(
            "Local Test",
            Kind::McpCommand(McpCommandSettings {
                command: "powershell".into(),
                args: powershell_args(),
                env: vec![
                    EnvVar { name: "HD_SECRET".into(), value: None, secret: true },
                    EnvVar { name: "HD_PLAIN".into(), value: Some("plain".into()), secret: false },
                ],
            }),
        );
        let mut draft = ToolServerDraft::new(server.clone());
        draft.secrets.insert(env_field("HD_SECRET"), "s3cret-value".into());
        registry.add(&draft).unwrap();
        assert_eq!(live_processes(), 1, "one live process");
        let saved = std::fs::read_to_string(dir.0.join("servers.json")).unwrap();
        assert!(saved.contains("HD_SECRET") && !saved.contains("s3cret-value"), "secret kept out of servers.json");
        assert_eq!(secrets.get(&server.id, &env_field("HD_SECRET")).as_deref(), Some("s3cret-value"));
        assert!(registry.server(&server.id).is_some_and(|s| s.enabled && !s.trusted), "new servers are on, not trusted");

        let tools = registry.agent_tools();
        let names: HashSet<&str> = tools.iter().map(|t| t.name.as_str()).collect();
        assert_eq!(names, HashSet::from(["echo", "env", "big"]), "untrusted → read-only tools only (two pages)");
        assert!(tools.iter().all(|t| valid(&t.qualified_name) && t.qualified_name.starts_with("Local_Test__")));
        let by_name = |name: &str| tools.iter().find(|t| t.name == name).cloned().unwrap_or_else(|| tool(&server.id, "Local Test", name, ""));
        let r = registry.call(&by_name("echo"), &json!({ "text": "hi" }));
        assert_eq!((r.is_error, r.text.as_str()), (false, "echo: hi"), "call skips notifications");
        assert_eq!(registry.call(&by_name("env"), &json!({ "name": "HD_SECRET" })).text, "s3cret-value", "secret env reaches the process");
        assert_eq!(registry.call(&by_name("env"), &json!({ "name": "HD_PLAIN" })).text, "plain", "plain env reaches the process");
        let r = registry.call(&by_name("write_note"), &Value::Null);
        assert!(r.is_error && r.text.contains("isn't trusted"), "untrusted refuses write tools");
        let r = registry.call(&by_name("big"), &Value::Null);
        assert!(r.text.chars().count() < 40_200 && r.text.contains("[Output cut"), "huge output truncated");
        assert_eq!(registry.summary(), "Agents can use: Local Test (echo, env, big).");

        registry.set_trusted(&server.id, true);
        assert_eq!(registry.agent_tools().len(), 5, "trusted → every tool");
        assert_eq!(registry.call(&by_name("write_note"), &Value::Null).text, "wrote it");
        assert_eq!(registry.summary(), "Agents can use: Local Test (5 tools).");

        let r = registry.call(&by_name("crash"), &Value::Null);
        assert!(r.is_error && r.text.contains("crashing on purpose") && r.text.contains("exit code 3"), "a crash is an error with stderr: {}", r.text);
        assert!(matches!(registry.status(&server.id), ToolServerStatus::Failed(_)));
        assert_eq!(registry.call(&by_name("echo"), &json!({ "text": "again" })).text, "echo: again", "reconnects after a crash");

        // Another registry on the same folder knows the tools before connecting.
        let reloaded = ToolRegistry::new(dir.0.clone(), secrets.clone(), SkillLibrary::new(dir.0.join("skills"), dir.0.join("skills.json")));
        assert_eq!(reloaded.summary(), "Agents can use: Local Test (5 tools).", "tools remembered across launches");
        assert!(wait_for(|| live_processes() == 1), "one live process after the crash: {}", live_processes());

        registry.set_enabled(&server.id, false);
        assert!(registry.agent_tools().is_empty() && registry.summary().is_empty(), "disabled → no tools");
        assert!(wait_for(|| live_processes() == 0), "disabled → process stopped");
        assert!(registry.call(&by_name("echo"), &json!({ "text": "x" })).is_error, "disabled server refuses calls");

        registry.set_enabled(&server.id, true);
        assert!(registry.wait_until_ready(Duration::from_secs(30)), "comes back on");
        registry.remove(&server.id);
        assert!(registry.servers().is_empty() && secrets.get(&server.id, &env_field("HD_SECRET")).is_none(), "remove deletes the secret");
        assert!(wait_for(|| live_processes() == 0));

        // A command that doesn't exist fails clearly, and nothing is saved.
        let missing = ToolServer::new("Nope", Kind::McpCommand(McpCommandSettings { command: format!("hd-no-such-command-{}", &new_id()[..6]), args: vec![], env: vec![] }));
        let error = registry.add(&ToolServerDraft::new(missing)).unwrap_err();
        assert!(error.contains("PATH") && registry.servers().is_empty(), "{error}");
        assert!(!registry.wait_until_ready(Duration::from_secs(1)), "nothing to wait for");
    }
}
