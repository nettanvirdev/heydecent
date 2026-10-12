//! A small Model Context Protocol client: JSON-RPC 2.0 over Streamable HTTP or stdio.
//! Only what agents need: initialize, tools/list and tools/call.

use super::ToolCallResult;
use super::server::one_line;
use super::win;
use serde_json::{Map, Value, json};
use std::collections::HashMap;
use std::io::{BufRead, BufReader, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::sync::mpsc::{self, RecvTimeoutError, Sender};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock, PoisonError};
use std::time::{Duration, Instant};
use ureq::ResponseExt;

pub const PROTOCOL_VERSION: &str = "2025-06-18";

pub(crate) fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

/// A tool as a server describes it.
#[derive(Clone, Debug, PartialEq)]
pub struct ToolDescriptor {
    pub name: String,
    pub description: String,
    /// JSON Schema for the input (an object schema).
    pub input_schema: Value,
    pub read_only: bool,
}

/// Why a request didn't get a result.
pub(crate) enum Fail {
    /// The transport lost its session (HTTP 404 with a session ID): initialize again and retry.
    Expired,
    /// A JSON-RPC error the server answered with: the tool failed, the connection is fine.
    Remote(String),
    /// The connection itself failed.
    Broken(String),
}

impl From<Fail> for String {
    fn from(fail: Fail) -> Self {
        match fail {
            Fail::Expired => "The server ended the session.".into(),
            Fail::Remote(m) | Fail::Broken(m) => m,
        }
    }
}

/// Speaks MCP over a transport.
pub struct McpClient {
    transport: Transport,
    next_id: AtomicU64,
    connect_timeout: Duration,
    call_timeout: Duration,
}

impl McpClient {
    pub(crate) fn new(transport: Transport, connect_timeout: Duration, call_timeout: Duration) -> Self {
        Self { transport, next_id: AtomicU64::new(0), connect_timeout, call_timeout }
    }

    /// `initialize`, then the `notifications/initialized` notification.
    pub fn start(&self) -> Result<(), String> {
        self.start_session().map_err(String::from)
    }

    fn start_session(&self) -> Result<(), Fail> {
        let hello = json!({
            "protocolVersion": PROTOCOL_VERSION,
            "capabilities": {},
            "clientInfo": { "name": "HeyDecent", "version": "1.0" },
        });
        let result = self.rpc("initialize", Some(hello), self.connect_timeout, "initialize", false)?;
        self.transport.did_initialize(result["protocolVersion"].as_str().unwrap_or(PROTOCOL_VERSION));
        let note = json!({ "jsonrpc": "2.0", "method": "notifications/initialized" });
        self.transport.notify(&note, self.connect_timeout, "notifications/initialized")
    }

    pub fn tools(&self) -> Result<Vec<ToolDescriptor>, String> {
        let mut out = Vec::new();
        let mut cursor: Option<String> = None;
        for _ in 0..50 {
            let params = cursor.take().map(|c| json!({ "cursor": c }));
            let result = self.rpc("tools/list", params, self.connect_timeout, "tools/list", true)?;
            for tool in result["tools"].as_array().into_iter().flatten() {
                let Some(name) = tool["name"].as_str().filter(|n| !n.is_empty()) else { continue };
                let annotations = &tool["annotations"];
                let mut schema = tool["inputSchema"].as_object().cloned().unwrap_or_default();
                schema.entry("type").or_insert_with(|| json!("object"));
                let title = tool["title"].as_str().or_else(|| annotations["title"].as_str());
                let description = tool["description"].as_str().or(title).unwrap_or_default();
                out.push(ToolDescriptor {
                    name: name.to_owned(),
                    description: description.to_owned(),
                    input_schema: Value::Object(schema),
                    read_only: annotations["readOnlyHint"].as_bool() == Some(true),
                });
            }
            cursor = result["nextCursor"].as_str().filter(|c| !c.is_empty()).map(str::to_owned);
            if cursor.is_none() {
                break;
            }
        }
        Ok(out)
    }

    /// `Err` when the connection itself failed (the registry reconnects next time); a tool that ran and
    /// failed comes back as an error result.
    pub fn call(&self, name: &str, arguments: &Value) -> Result<ToolCallResult, String> {
        let args = if arguments.is_null() { json!({}) } else { arguments.clone() };
        if !args.is_object() {
            return Ok(ToolCallResult::error(format!("The input for {name} must be a JSON object.")));
        }
        let params = json!({ "name": name, "arguments": args });
        match self.rpc("tools/call", Some(params), self.call_timeout, name, true) {
            Ok(result) => Ok(tool_result(&result)),
            Err(Fail::Remote(message)) => Ok(ToolCallResult::error(message)),
            Err(fail) => Err(fail.into()),
        }
    }

    pub fn close(&self) {
        self.transport.close();
    }

    /// Sends a request and returns its `result`. `what` names it in a timeout message.
    fn rpc(&self, method: &str, params: Option<Value>, timeout: Duration, what: &str, retry_on_expiry: bool) -> Result<Value, Fail> {
        let id = self.next_id.fetch_add(1, Ordering::SeqCst) + 1;
        let mut message = json!({ "jsonrpc": "2.0", "id": id, "method": method });
        if let Some(params) = &params {
            message["params"] = params.clone();
        }
        let response = match self.transport.request(&message, id, timeout, what) {
            Err(Fail::Expired) if retry_on_expiry => {
                self.start_session()?;
                return self.rpc(method, params, timeout, what, false);
            }
            other => other?,
        };
        if let Some(error) = response.get("error").filter(|e| e.is_object()) {
            let text = error["message"].as_str().unwrap_or("Unknown error");
            return Err(Fail::Remote(match error["code"].as_i64() {
                Some(code) => format!("{text} (code {code})"),
                None => text.to_owned(),
            }));
        }
        Ok(response.get("result").filter(|r| r.is_object()).cloned().unwrap_or_else(|| json!({})))
    }
}

impl Drop for McpClient {
    fn drop(&mut self) {
        self.close();
    }
}

/// A `tools/call` result as text: text blocks as-is, other blocks as a short note.
pub fn tool_result(result: &Value) -> ToolCallResult {
    let mut parts: Vec<String> = Vec::new();
    for block in result["content"].as_array().into_iter().flatten() {
        let kind = block["type"].as_str();
        match kind {
            Some("text") => parts.push(block["text"].as_str().unwrap_or_default().to_owned()),
            Some(kind @ ("image" | "audio")) => {
                let mime = block["mimeType"].as_str().unwrap_or("unknown type");
                let size = block["data"].as_str().map_or(0, str::len) * 3 / 4;
                parts.push(format!("[{kind}: {mime}, {size} bytes, not shown]"));
            }
            Some("resource") => {
                let resource = &block["resource"];
                let uri = resource["uri"].as_str().unwrap_or_default();
                parts.push(match resource["text"].as_str() {
                    Some(text) if uri.is_empty() => text.to_owned(),
                    Some(text) => format!("[resource {uri}]\n{text}"),
                    None => format!("[resource: {uri} ({}, not shown)]", resource["mimeType"].as_str().unwrap_or("binary")),
                });
            }
            Some("resource_link") => parts.push(format!(
                "[link: {} {}]",
                block["name"].as_str().unwrap_or_default(),
                block["uri"].as_str().unwrap_or_default()
            )),
            other => parts.push(format!("[{} content, not shown]", other.unwrap_or("unknown"))),
        }
    }
    if parts.is_empty()
        && let Some(structured) = result.get("structuredContent")
    {
        parts.push(structured.to_string());
    }
    let is_error = result["isError"].as_bool().unwrap_or(false);
    let text = parts.join("\n");
    let text = match text.is_empty() {
        true if is_error => "The tool failed without a message.".to_owned(),
        true => "(no output)".to_owned(),
        false => text,
    };
    ToolCallResult { text, is_error, image: None }
}

/// The response with `id` in a JSON-RPC message or batch.
fn mcp_response(message: &Value, id: u64) -> Option<Value> {
    let messages = match message {
        Value::Array(list) => list.as_slice(),
        Value::Object(_) => std::slice::from_ref(message),
        _ => &[],
    };
    messages
        .iter()
        .find(|m| m["id"].as_u64() == Some(id) && (m.get("result").is_some() || m.get("error").is_some()))
        .cloned()
}

/// Carries one JSON-RPC message each way.
pub(crate) enum Transport {
    Http(HttpTransport),
    Stdio(StdioTransport),
}

impl Transport {
    /// Sends a request and returns the response message with the same `id`.
    fn request(&self, message: &Value, id: u64, timeout: Duration, what: &str) -> Result<Value, Fail> {
        match self {
            Self::Http(t) => t.request(message, id, timeout, what),
            Self::Stdio(t) => t.request(message, id, timeout, what),
        }
    }

    fn notify(&self, message: &Value, timeout: Duration, what: &str) -> Result<(), Fail> {
        match self {
            Self::Http(t) => t.notify(message, timeout, what),
            Self::Stdio(t) => t.write(message).map_err(Fail::Broken),
        }
    }

    /// After `initialize` succeeds, with the version the server agreed to.
    fn did_initialize(&self, version: &str) {
        if let Self::Http(t) = self {
            *lock(&t.version) = Some(version.to_owned());
        }
    }

    fn close(&self) {
        match self {
            Self::Http(t) => t.close(),
            Self::Stdio(t) => t.close(),
        }
    }
}

// MARK: - HTTP

/// The agent tool requests go through: no cookies, refusals handed back, `HeyDecent/1.0 (Windows)`.
pub(crate) fn agent() -> &'static ureq::Agent {
    static AGENT: OnceLock<ureq::Agent> = OnceLock::new();
    AGENT.get_or_init(|| {
        ureq::Agent::config_builder()
            .http_status_as_error(false)
            .timeout_global(Some(Duration::from_secs(120)))
            .user_agent("HeyDecent/1.0 (Windows)")
            .build()
            .into()
    })
}

/// Sends a request: `timeout` for all of it, and never to a plain-http address that isn't on this
/// computer or the local network (the Mac's App Transport Security rule), redirects included.
pub(crate) fn send<B: ureq::AsSendBody>(request: ureq::http::Request<B>, timeout: Duration) -> Result<ureq::http::Response<ureq::Body>, ureq::Error> {
    let local = is_local(&request.uri().to_string());
    let request = agent().configure_request(request).timeout_global(Some(timeout)).https_only(!local).build();
    agent().run(request)
}

/// Localhost, IP addresses, `.local` and single-label names: plain http is fine there.
pub(crate) fn is_local(url: &str) -> bool {
    let host = host(url);
    let host = host.rsplit_once('@').map_or(host, |(_, h)| h);
    let name = if host.starts_with('[') { host } else { host.split(':').next().unwrap_or(host) };
    let name = name.to_ascii_lowercase();
    name == "localhost"
        || name.starts_with('[')
        || name.ends_with(".local")
        || !name.contains('.')
        || name.parse::<std::net::Ipv4Addr>().is_ok()
}

/// The host (and port) of a URL.
pub(crate) fn host(url: &str) -> &str {
    let rest = url.split_once("://").map_or(url, |(_, r)| r);
    rest.split(['/', '?', '#']).next().unwrap_or(rest)
}

/// A transport failure in words, like the Mac's network errors.
pub(crate) fn net_error(error: &ureq::Error, what: &str, timeout: Duration) -> String {
    match error {
        ureq::Error::Timeout(_) => format!("{what} timed out after {} s.", timeout.as_secs()),
        ureq::Error::RequireHttpsOnly(target) => format!(
            "This URL redirects to {target}, which isn't a secure address and probably not an MCP server. Check the URL (MCP servers often end in /mcp)."
        ),
        ureq::Error::HostNotFound => "A server with the specified hostname could not be found.".into(),
        ureq::Error::ConnectionFailed => "Could not connect to the server.".into(),
        ureq::Error::Io(e) if e.kind() == std::io::ErrorKind::TimedOut => format!("{what} timed out after {} s.", timeout.as_secs()),
        ureq::Error::Io(_) => "The network connection was lost.".into(),
        other => other.to_string(),
    }
}

/// POSTs each message to the server URL. Responses come back as JSON or as an SSE stream; the
/// `Mcp-Session-Id` the server hands out is sent on every later request.
pub(crate) struct HttpTransport {
    url: String,
    headers: Vec<(String, String)>,
    session: Mutex<Option<String>>,
    version: Mutex<Option<String>>,
}

impl HttpTransport {
    pub(crate) fn new(url: String, headers: Vec<(String, String)>) -> Self {
        Self { url, headers, session: Mutex::default(), version: Mutex::default() }
    }

    fn request(&self, message: &Value, id: u64, timeout: Duration, what: &str) -> Result<Value, Fail> {
        let (response, sent_session) = self.post(message, timeout, what)?;
        let status = response.status().as_u16();
        if status == 404 && sent_session {
            *lock(&self.session) = None;
            return Err(Fail::Expired);
        }
        let mut response = check(response)?;
        let streamed = content_type(&response).to_ascii_lowercase().contains("text/event-stream");
        if streamed {
            let mut parser = SseParser::default();
            let reader = BufReader::new(response.into_body().into_reader());
            for byte in reader.bytes() {
                let byte = byte.map_err(|e| Fail::Broken(io_error(&e, what, timeout)))?;
                if let Some(found) = parser.push(byte).and_then(|event| find_in(&event.data, id)) {
                    return Ok(found);
                }
            }
            if let Some(found) = parser.finish().and_then(|event| find_in(&event.data, id)) {
                return Ok(found);
            }
            return Err(Fail::Broken("The server closed the stream without answering.".into()));
        }
        let body = response.body_mut().with_config().limit(32 * 1024 * 1024).read_to_vec().unwrap_or_default();
        serde_json::from_slice(&body)
            .ok()
            .and_then(|m| mcp_response(&m, id))
            .ok_or_else(|| Fail::Broken(format!("The server's answer wasn't a JSON-RPC response (HTTP {status}).")))
    }

    fn notify(&self, message: &Value, timeout: Duration, what: &str) -> Result<(), Fail> {
        let (response, _) = self.post(message, timeout, what)?;
        check(response).map(drop)
    }

    /// Ends the session on the server (best effort, in the background).
    fn close(&self) {
        let Some(id) = lock(&self.session).take() else { return };
        let mut request = ureq::http::Request::delete(&self.url).header("Mcp-Session-Id", id);
        for (k, v) in &self.headers {
            request = request.header(k, v);
        }
        if let Ok(request) = request.body(()) {
            std::thread::spawn(move || send(request, Duration::from_secs(5)).ok());
        }
    }

    fn post(&self, body: &Value, timeout: Duration, what: &str) -> Result<(ureq::http::Response<ureq::Body>, bool), Fail> {
        let mut request = ureq::http::Request::post(&self.url);
        for (k, v) in &self.headers {
            request = request.header(k, v);
        }
        request = request
            .header("Content-Type", "application/json")
            .header("Accept", "application/json, text/event-stream");
        let session = lock(&self.session).clone();
        if let Some(id) = &session {
            request = request.header("Mcp-Session-Id", id);
        }
        if let Some(version) = lock(&self.version).clone() {
            request = request.header("MCP-Protocol-Version", version);
        }
        let request = request.body(body.to_string()).map_err(|_| Fail::Broken("One of its headers isn't valid.".into()))?;
        let response = send(request, timeout).map_err(|e| Fail::Broken(net_error(&e, what, timeout)))?;
        let status = response.status().as_u16();
        // Redirected to an ordinary web page instead of an MCP endpoint.
        let mime = content_type(&response).split(';').next().unwrap_or_default().trim().to_ascii_lowercase();
        if (200..300).contains(&status) && mime == "text/html" {
            let landed = response.get_uri().to_string();
            let landed = if landed.trim_end_matches('/') == self.url.trim_end_matches('/') {
                String::new()
            } else {
                format!(" (it redirects to {landed})")
            };
            return Err(Fail::Broken(format!("This URL returns a web page, not an MCP server{landed}. Check the address.")));
        }
        if let Some(id) = response.headers().get("mcp-session-id").and_then(|v| v.to_str().ok()).filter(|v| !v.is_empty()) {
            *lock(&self.session) = Some(id.to_owned());
        }
        Ok((response, session.is_some()))
    }
}

fn content_type(response: &ureq::http::Response<ureq::Body>) -> String {
    response.headers().get("content-type").and_then(|v| v.to_str().ok()).unwrap_or_default().to_owned()
}

fn io_error(error: &std::io::Error, what: &str, timeout: Duration) -> String {
    if error.kind() == std::io::ErrorKind::TimedOut || error.to_string().contains("timeout") {
        format!("{what} timed out after {} s.", timeout.as_secs())
    } else {
        "The network connection was lost.".into()
    }
}

fn find_in(data: &str, id: u64) -> Option<Value> {
    mcp_response(&serde_json::from_str(data).ok()?, id)
}

/// A 2xx response as is, anything else as an error in words.
fn check(mut response: ureq::http::Response<ureq::Body>) -> Result<ureq::http::Response<ureq::Body>, Fail> {
    let status = response.status().as_u16();
    if (200..300).contains(&status) {
        return Ok(response);
    }
    let body = response.body_mut().with_config().limit(4096).read_to_vec().unwrap_or_default();
    Err(Fail::Broken(match status {
        401 | 403 => format!("The server refused access (HTTP {status}). Check the header or token."),
        404 => "Nothing found at this URL (HTTP 404). Check the address.".into(),
        405 => "This URL doesn't accept MCP requests (HTTP 405). It may be an old SSE-only server.".into(),
        _ => {
            let detail = one_line(&String::from_utf8_lossy(&body), 200);
            if detail.is_empty() {
                format!("The server answered HTTP {status}.")
            } else {
                format!("The server answered HTTP {status}: {detail}")
            }
        }
    }))
}

// MARK: - Server-Sent Events

#[derive(Debug, PartialEq)]
pub(crate) struct SseEvent {
    /// The `event:` field, or None when the event had none (then it's a "message").
    pub event: Option<String>,
    /// `data:` lines joined with "\n".
    pub data: String,
}

/// Incremental SSE parser (https://html.spec.whatwg.org/multipage/server-sent-events.html). Feed it
/// bytes in pieces of any size; it returns each event when its blank line arrives. Handles LF, CRLF and
/// CR line endings, comments, multi-line data and a UTF-8 BOM.
#[derive(Default)]
pub(crate) struct SseParser {
    line: Vec<u8>,
    last_was_cr: bool,
    event: Option<String>,
    data_lines: Vec<String>,
    has_data: bool,
    saw_first_line: bool,
}

impl SseParser {
    pub fn push(&mut self, byte: u8) -> Option<SseEvent> {
        if self.last_was_cr {
            self.last_was_cr = false;
            if byte == b'\n' {
                return None; // the LF of a CRLF
            }
        }
        match byte {
            b'\n' => self.end_line(),
            b'\r' => {
                self.last_was_cr = true;
                self.end_line()
            }
            _ => {
                self.line.push(byte);
                None
            }
        }
    }

    /// At the end of the stream: a final event that wasn't followed by a blank line.
    pub fn finish(&mut self) -> Option<SseEvent> {
        if !self.line.is_empty() {
            self.end_line();
        }
        self.dispatch()
    }

    fn end_line(&mut self) -> Option<SseEvent> {
        let mut line = std::mem::take(&mut self.line);
        if !self.saw_first_line {
            self.saw_first_line = true;
            if line.starts_with(&[0xEF, 0xBB, 0xBF]) {
                line.drain(..3);
            }
        }
        if line.is_empty() {
            return self.dispatch();
        }
        if line[0] == b':' {
            return None; // comment
        }
        let text = String::from_utf8_lossy(&line);
        let (field, value) = text.split_once(':').map_or((&*text, ""), |(f, v)| (f, v.strip_prefix(' ').unwrap_or(v)));
        match field {
            "event" => self.event = Some(value.to_owned()),
            "data" => {
                self.data_lines.push(value.to_owned());
                self.has_data = true;
            }
            _ => {} // id, retry: not used here
        }
        None
    }

    fn dispatch(&mut self) -> Option<SseEvent> {
        let event = self.event.take();
        let data = std::mem::take(&mut self.data_lines).join("\n");
        let had = std::mem::take(&mut self.has_data);
        (had || event.is_some()).then_some(SseEvent { event, data })
    }
}

// MARK: - stdio

/// Every stdio server process running now (for tests and diagnostics).
static LIVE: AtomicUsize = AtomicUsize::new(0);

pub(crate) fn live_processes() -> usize {
    LIVE.load(Ordering::SeqCst)
}

/// MCP over stdio: the server is a local process; newline-delimited JSON-RPC on stdin/stdout, stderr
/// kept only for error messages. The process (and anything it starts, like the node behind `npx.cmd`)
/// lives in a job object, so it ends with the transport or with the app.
pub(crate) struct StdioTransport {
    label: String,
    stdin: Arc<Mutex<Option<ChildStdin>>>,
    shared: Arc<Shared>,
    child: Arc<Mutex<Option<(Child, Option<win::Job>)>>>,
}

#[derive(Default)]
struct Shared {
    state: Mutex<Waiting>,
    stderr_tail: Mutex<Vec<u8>>,
}

#[derive(Default)]
struct Waiting {
    pending: HashMap<u64, Sender<Value>>,
    /// Set once the process has quit: why, for every later request.
    exit: Option<String>,
}

impl StdioTransport {
    /// Finds `command` on PATH (as saved now) and starts it in the home folder, without a window.
    pub(crate) fn launch(command: &str, args: &[String], env: &[(String, String)]) -> Result<Self, String> {
        let path = search_path();
        let executable = find(command, &path)
            .ok_or_else(|| format!("Couldn't find “{command}” on your PATH. Install it or use its full path."))?;
        let label = Path::new(command).file_name().map_or_else(|| command.to_owned(), |n| n.to_string_lossy().into_owned());
        let mut process = Command::new(&executable);
        process
            .args(args)
            .env("PATH", &path)
            .envs(env.iter().map(|(k, v)| (k, v)))
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        if let Some(home) = std::env::var_os("USERPROFILE") {
            process.current_dir(home);
        }
        {
            use std::os::windows::process::CommandExt;
            const CREATE_NO_WINDOW: u32 = 0x0800_0000;
            process.creation_flags(CREATE_NO_WINDOW);
        }
        let mut child = process.spawn().map_err(|e| format!("Couldn't start {label}: {e}"))?;
        let job = {
            use std::os::windows::io::AsRawHandle;
            win::Job::for_process(child.as_raw_handle())
        };
        let (Some(stdin), Some(stdout), Some(stderr)) = (child.stdin.take(), child.stdout.take(), child.stderr.take()) else {
            child.kill().ok();
            return Err(format!("Couldn't start {label}: no pipes."));
        };
        LIVE.fetch_add(1, Ordering::SeqCst);
        let transport = Self {
            label,
            stdin: Arc::new(Mutex::new(Some(stdin))),
            shared: Arc::default(),
            child: Arc::new(Mutex::new(Some((child, job)))),
        };
        let shared = Arc::clone(&transport.shared);
        std::thread::spawn(move || {
            let mut stderr = stderr;
            let mut buf = [0u8; 1024];
            while let Ok(n) = stderr.read(&mut buf) {
                if n == 0 {
                    break;
                }
                let mut tail = lock(&shared.stderr_tail);
                tail.extend_from_slice(&buf[..n]);
                let extra = tail.len().saturating_sub(4096);
                tail.drain(..extra);
            }
        });
        let (shared, stdin, child, label) =
            (Arc::clone(&transport.shared), Arc::clone(&transport.stdin), Arc::clone(&transport.child), transport.label.clone());
        std::thread::spawn(move || {
            for line in BufReader::new(stdout).split(b'\n') {
                let Ok(line) = line else { break };
                handle_line(&line, &shared, &stdin);
            }
            exited(&label, &shared, &child);
        });
        Ok(transport)
    }

    fn request(&self, message: &Value, id: u64, timeout: Duration, what: &str) -> Result<Value, Fail> {
        let (answer, answered) = mpsc::channel();
        {
            let mut state = lock(&self.shared.state);
            if let Some(exit) = &state.exit {
                return Err(Fail::Broken(exit.clone()));
            }
            state.pending.insert(id, answer);
        }
        if let Err(e) = self.write(message) {
            lock(&self.shared.state).pending.remove(&id);
            return Err(Fail::Broken(e));
        }
        match answered.recv_timeout(timeout) {
            Ok(response) => Ok(response),
            Err(RecvTimeoutError::Timeout) => {
                lock(&self.shared.state).pending.remove(&id);
                Err(Fail::Broken(format!("{what} timed out after {} s.", timeout.as_secs())))
            }
            Err(RecvTimeoutError::Disconnected) => {
                let exit = lock(&self.shared.state).exit.clone();
                Err(Fail::Broken(exit.unwrap_or_else(|| format!("{} quit.", self.label))))
            }
        }
    }

    fn write(&self, message: &Value) -> Result<(), String> {
        write_line(&self.stdin, message).map_err(|_| format!("Couldn't write to {}: it may have quit.", self.label))
    }

    /// Closes stdin (well-behaved servers quit), then after half a second ends the whole process tree.
    fn close(&self) {
        lock(&self.stdin).take();
        let Some((mut child, job)) = lock(&self.child).take() else { return };
        std::thread::spawn(move || {
            let deadline = Instant::now() + Duration::from_millis(500);
            while Instant::now() < deadline && matches!(child.try_wait(), Ok(None)) {
                std::thread::sleep(Duration::from_millis(25));
            }
            match &job {
                Some(job) => job.terminate(),
                None => drop(child.kill()),
            }
            child.wait().ok();
        });
    }
}

impl Drop for StdioTransport {
    fn drop(&mut self) {
        self.close();
    }
}

fn write_line(stdin: &Mutex<Option<ChildStdin>>, message: &Value) -> std::io::Result<()> {
    let mut stdin = lock(stdin);
    let stdin = stdin.as_mut().ok_or_else(|| std::io::Error::other("closed"))?;
    let mut line = message.to_string();
    line.push('\n');
    stdin.write_all(line.as_bytes())?;
    stdin.flush()
}

fn handle_line(line: &[u8], shared: &Shared, stdin: &Mutex<Option<ChildStdin>>) {
    let Ok(Value::Object(object)) = serde_json::from_slice::<Value>(line) else { return };
    if let Some(method) = object.get("method").and_then(Value::as_str) {
        // A request from the server: answer pings, refuse the rest (we offer no capabilities).
        let Some(id) = object.get("id") else { return };
        let reply = if method == "ping" {
            json!({ "jsonrpc": "2.0", "id": id, "result": {} })
        } else {
            json!({ "jsonrpc": "2.0", "id": id, "error": { "code": -32601, "message": "Method not found" } })
        };
        write_line(stdin, &reply).ok();
        return;
    }
    let Some(id) = object.get("id").and_then(Value::as_u64) else { return };
    if let Some(waiting) = lock(&shared.state).pending.remove(&id) {
        waiting.send(Value::Object(object)).ok();
    }
}

/// The process closed its output: say why to everyone waiting and to every later request.
fn exited(label: &str, shared: &Shared, child: &Mutex<Option<(Child, Option<win::Job>)>>) {
    LIVE.fetch_sub(1, Ordering::SeqCst);
    // Let the process finish and the last stderr bytes land before quoting them.
    let deadline = Instant::now() + Duration::from_millis(500);
    let mut code = None;
    while Instant::now() < deadline {
        match lock(child).as_mut().map(|(c, _)| c.try_wait()) {
            Some(Ok(Some(status))) => {
                code = status.code();
                break;
            }
            Some(Ok(None)) => std::thread::sleep(Duration::from_millis(20)),
            _ => break,
        }
    }
    std::thread::sleep(Duration::from_millis(50));
    let tail = one_line(&String::from_utf8_lossy(&lock(&shared.stderr_tail)), 300);
    let code = code.map_or_else(|| "?".to_owned(), |c| c.to_string());
    let message = format!("{label} quit (exit code {code}){}", if tail.is_empty() { ".".into() } else { format!(": {tail}") });
    let mut state = lock(&shared.state);
    state.exit = Some(message);
    state.pending.clear(); // dropping the senders wakes every waiter
}

/// PATH as saved now (machine and user), then whatever this process had that isn't in it.
fn search_path() -> String {
    let mut dirs: Vec<String> = Vec::new();
    let process = std::env::var("PATH").unwrap_or_default();
    for dir in win::saved_path().split(';').chain(process.split(';')) {
        let dir = dir.trim().trim_matches('"');
        if !dir.is_empty() && !dirs.iter().any(|d| d.eq_ignore_ascii_case(dir)) {
            dirs.push(dir.to_owned());
        }
    }
    dirs.join(";")
}

/// The executable for `command`: a path as given, else the first match on `path` the way cmd.exe finds
/// it (`npx` is `npx.cmd`: Windows only adds `.exe` by itself).
fn find(command: &str, path: &str) -> Option<PathBuf> {
    let exts = std::env::var("PATHEXT").unwrap_or_else(|_| ".COM;.EXE;.BAT;.CMD".into());
    let exts: Vec<&str> = exts.split(';').filter(|e| !e.is_empty()).collect();
    let lower = command.to_ascii_lowercase();
    let has_ext = exts.iter().any(|e| lower.ends_with(&e.to_ascii_lowercase()));
    let candidates = |base: PathBuf| -> Option<PathBuf> {
        if has_ext {
            return base.is_file().then_some(base);
        }
        exts.iter().map(|e| PathBuf::from(format!("{}{e}", base.display()))).find(|p| p.is_file())
    };
    if command.contains(['/', '\\']) {
        let expanded = match command.strip_prefix('~') {
            Some(rest) => PathBuf::from(std::env::var_os("USERPROFILE")?).join(rest.trim_start_matches(['/', '\\'])),
            None => PathBuf::from(command),
        };
        return if expanded.is_file() { Some(expanded) } else { candidates(expanded) };
    }
    path.split(';').filter(|d| !d.is_empty()).find_map(|dir| candidates(Path::new(dir).join(command)))
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use std::net::TcpListener;

    #[test]
    fn sse_parsing() {
        let mut parser = SseParser::default();
        let stream = b"\xEF\xBB\xBF: keep-alive\r\n\r\nevent: message\r\ndata: {\"a\":1}\r\n\r\ndata: one\ndata: two\n\nid: 3\rdata: cr\r\rdata: tail";
        let events: Vec<SseEvent> = stream.iter().filter_map(|b| parser.push(*b)).collect();
        assert_eq!(
            events,
            [
                SseEvent { event: Some("message".into()), data: r#"{"a":1}"#.into() },
                SseEvent { event: None, data: "one\ntwo".into() },
                SseEvent { event: None, data: "cr".into() },
            ]
        );
        assert_eq!(parser.finish(), Some(SseEvent { event: None, data: "tail".into() }));
        assert_eq!(parser.finish(), None);
    }

    #[test]
    fn results_become_text() {
        let r = tool_result(&json!({ "content": [
            { "type": "text", "text": "found" },
            { "type": "image", "mimeType": "image/png", "data": "iVBORw0KGgo=" },
            { "type": "resource", "resource": { "uri": "file:///a", "text": "two" } },
            { "type": "resource_link", "name": "doc", "uri": "https://x" },
            { "type": "weird" },
        ]}));
        assert_eq!(r.text, "found\n[image: image/png, 9 bytes, not shown]\n[resource file:///a]\ntwo\n[link: doc https://x]\n[weird content, not shown]");
        assert!(!r.is_error);
        assert_eq!(tool_result(&json!({ "content": [], "isError": true })).text, "The tool failed without a message.");
        assert_eq!(tool_result(&json!({ "structuredContent": { "a": 1 } })).text, r#"{"a":1}"#);
        assert_eq!(tool_result(&json!({})).text, "(no output)");
    }

    #[test]
    fn finds_responses_in_batches() {
        let batch = json!([{ "jsonrpc": "2.0", "method": "x" }, { "jsonrpc": "2.0", "id": 2, "result": {} }]);
        assert!(mcp_response(&batch, 2).is_some());
        assert!(mcp_response(&batch, 3).is_none());
    }

    #[test]
    fn local_addresses() {
        assert!(is_local("http://localhost:3000/mcp"));
        assert!(is_local("http://127.0.0.1:8080"));
        assert!(is_local("http://[::1]:9/x"));
        assert!(is_local("http://printer.local/x"));
        assert!(!is_local("http://example.com/mcp"));
        assert!(!is_local("https://user@api.example.com"));
    }

    #[test]
    fn commands_are_found_with_their_extension() {
        let path = std::env::var("PATH").unwrap();
        assert!(find("cmd", &path).unwrap().to_string_lossy().to_ascii_lowercase().ends_with("cmd.exe"));
        assert!(find("cmd.exe", &path).is_some());
        assert!(find("surely-not-a-command", &path).is_none());
        assert!(find(r"C:\nope\x.exe", &path).is_none());
    }

    // MARK: A tiny HTTP server for tests

    pub struct Captured {
        pub method: String,
        pub path: String,
        pub headers: HashMap<String, String>,
        pub body: String,
    }

    impl Captured {
        pub fn rpc(&self) -> String {
            serde_json::from_str::<Value>(&self.body).ok().and_then(|v| v["method"].as_str().map(str::to_owned)).unwrap_or_default()
        }
    }

    pub type Reply = (u16, Vec<(&'static str, String)>, String);

    /// Serves one request per connection on 127.0.0.1; returns the base URL and what it received.
    pub fn serve(handler: impl Fn(&Captured) -> Reply + Send + Sync + 'static) -> (String, Arc<Mutex<Vec<Captured>>>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let log: Arc<Mutex<Vec<Captured>>> = Arc::default();
        let (handler, seen) = (Arc::new(handler), Arc::clone(&log));
        std::thread::spawn(move || {
            for stream in listener.incoming().flatten() {
                let (handler, seen) = (Arc::clone(&handler), Arc::clone(&seen));
                std::thread::spawn(move || {
                    let mut reader = BufReader::new(stream.try_clone().unwrap());
                    let mut line = String::new();
                    reader.read_line(&mut line).ok();
                    let mut parts = line.split_whitespace();
                    let (method, path) = (parts.next().unwrap_or("").to_owned(), parts.next().unwrap_or("").to_owned());
                    let mut headers = HashMap::new();
                    loop {
                        let mut h = String::new();
                        if reader.read_line(&mut h).unwrap_or(0) == 0 || h.trim().is_empty() {
                            break;
                        }
                        if let Some((k, v)) = h.split_once(':') {
                            headers.insert(k.trim().to_ascii_lowercase(), v.trim().to_owned());
                        }
                    }
                    let length = headers.get("content-length").and_then(|l| l.parse().ok()).unwrap_or(0);
                    let mut body = vec![0; length];
                    reader.read_exact(&mut body).ok();
                    let captured = Captured { method, path, headers, body: String::from_utf8_lossy(&body).into() };
                    let (status, extra, text) = handler(&captured);
                    lock(&seen).push(captured);
                    let mut out = format!("HTTP/1.1 {status} X\r\nContent-Length: {}\r\nConnection: close\r\n", text.len());
                    for (k, v) in extra {
                        out.push_str(&format!("{k}: {v}\r\n"));
                    }
                    out.push_str("\r\n");
                    out.push_str(&text);
                    let mut stream = stream;
                    stream.write_all(out.as_bytes()).ok();
                });
            }
        });
        (url, log)
    }

    /// A Streamable HTTP MCP server, just enough for the test (the Mac self-test's mock).
    #[derive(Default)]
    struct MockMcp {
        inits: usize,
        session: Option<String>,
        expired_once: bool,
    }

    fn mock_reply(state: &Mutex<MockMcp>, request: &Captured) -> Reply {
        let json_type = || vec![("Content-Type", "application/json".to_owned())];
        if request.method != "POST" {
            return (200, vec![], String::new());
        }
        let message: Value = serde_json::from_str(&request.body).unwrap_or_default();
        let method = message["method"].as_str().unwrap_or_default();
        let id = message["id"].clone();
        let params = &message["params"];
        let result = |r: Value| json!({ "jsonrpc": "2.0", "id": id, "result": r }).to_string();
        let sse = |messages: Vec<Value>| -> Reply {
            let text: String = messages.iter().map(|m| format!("event: message\ndata: {m}\n\n")).collect();
            (200, vec![("Content-Type", "text/event-stream".into())], format!(": keep-alive\n\n{text}"))
        };
        if method == "initialize" {
            let mut s = lock(state);
            s.inits += 1;
            let sid = format!("sess-{}", s.inits);
            s.session = Some(sid.clone());
            let mut headers = json_type();
            headers.push(("Mcp-Session-Id", sid));
            return (200, headers, result(json!({ "protocolVersion": PROTOCOL_VERSION, "capabilities": { "tools": {} }, "serverInfo": { "name": "mock", "version": "1" } })));
        }
        let current = lock(state).session.clone();
        match request.headers.get("mcp-session-id") {
            None => return (400, vec![("Content-Type", "text/plain".into())], "missing session".into()),
            Some(sent) if Some(sent) != current.as_ref() => return (404, vec![], String::new()),
            _ => {}
        }
        match method {
            "notifications/initialized" => (202, vec![], String::new()),
            "tools/list" if params.get("cursor").is_none() => sse(vec![json!({ "jsonrpc": "2.0", "id": id, "result": {
                "tools": [{ "name": "search", "description": "Search", "inputSchema": { "type": "object" }, "annotations": { "readOnlyHint": true } }],
                "nextCursor": "c2" } })]),
            "tools/list" => (200, json_type(), result(json!({ "tools": [{ "name": "delete_all", "inputSchema": { "type": "object" } }] }))),
            "tools/call" => {
                let q = params["arguments"]["q"].as_str().unwrap_or_default().to_owned();
                match params["name"].as_str().unwrap_or_default() {
                    "search" => {
                        // The second search finds its session gone once, like after a server restart.
                        let mut s = lock(state);
                        if q == "after" && !s.expired_once {
                            s.expired_once = true;
                            s.session = None;
                            return (404, vec![], String::new());
                        }
                        drop(s);
                        sse(vec![
                            json!({ "jsonrpc": "2.0", "method": "notifications/progress", "params": { "progress": 1 } }),
                            json!({ "jsonrpc": "2.0", "id": 999, "method": "ping" }),
                            json!({ "jsonrpc": "2.0", "id": id, "result": { "content": [
                                { "type": "text", "text": format!("found: {q}") },
                                { "type": "image", "mimeType": "image/png", "data": "iVBORw0KGgo=" }] } }),
                        ])
                    }
                    "boom" => (200, json_type(), json!({ "jsonrpc": "2.0", "id": id, "error": { "code": -32000, "message": "kaboom" } }).to_string()),
                    _ => (200, json_type(), result(json!({ "content": [{ "type": "text", "text": "not allowed" }], "isError": true }))),
                }
            }
            _ => (200, json_type(), result(json!({}))),
        }
    }

    fn client(url: &str, headers: Vec<(String, String)>) -> McpClient {
        McpClient::new(Transport::Http(HttpTransport::new(url.into(), headers)), Duration::from_secs(15), Duration::from_secs(120))
    }

    #[test]
    fn http_mcp_round_trip() {
        let state = Arc::new(Mutex::new(MockMcp::default()));
        let mock = Arc::clone(&state);
        let (base, log) = serve(move |r| mock_reply(&mock, r));
        let url = format!("{base}/mcp");
        let client = client(&url, vec![("Authorization".into(), "Bearer tok-1".into())]);
        client.start().unwrap();
        let tools = client.tools().unwrap();
        assert_eq!(tools.iter().map(|t| t.name.as_str()).collect::<Vec<_>>(), ["search", "delete_all"], "tools over SSE + JSON pages");
        assert!(tools[0].read_only && !tools[1].read_only, "readOnlyHint");
        let result = client.call("search", &json!({ "q": "swift" })).unwrap();
        assert!(!result.is_error && result.text.starts_with("found: swift"), "skips notifications in the stream: {}", result.text);
        assert!(result.text.contains("[image: image/png"), "images become a note");
        let failed = client.call("boom", &Value::Null).unwrap();
        assert!(failed.is_error && failed.text == "kaboom (code -32000)", "JSON-RPC error is an error result: {}", failed.text);
        let flagged = client.call("delete_all", &Value::Null).unwrap();
        assert!(flagged.is_error && flagged.text == "not allowed", "isError passes through");
        let renewed = client.call("search", &json!({ "q": "after" })).unwrap();
        assert!(!renewed.is_error && renewed.text.starts_with("found: after"), "expired session re-initializes: {}", renewed.text);
        assert_eq!(lock(&state).inits, 2);

        let posts: Vec<_> = lock(&log).iter().filter(|c| c.method == "POST").map(|c| (c.rpc(), c.headers.clone())).collect();
        assert!(posts.len() >= 6, "{} posts", posts.len());
        assert!(posts.iter().filter(|(m, _)| m != "initialize").all(|(_, h)| h.contains_key("mcp-session-id")), "session ID sent after initialize");
        assert!(posts.iter().all(|(_, h)| h.get("authorization").map(String::as_str) == Some("Bearer tok-1")), "custom header on every request");
        assert!(posts.iter().all(|(_, h)| h.get("accept").is_some_and(|a| a.contains("text/event-stream"))), "accepts JSON and SSE");
        assert!(posts.iter().skip(1).all(|(m, h)| m == "initialize" || h.contains_key("mcp-protocol-version")), "protocol version header");
        drop(client);

        // A server that refuses the token.
        let (refusing, _) = serve(|_| (401, vec![("Content-Type", "application/json".into())], r#"{"error":"bad token"}"#.into()));
        let error = client_err(&refusing);
        assert!(error.contains("refused access"), "{error}");
        // A web page instead of an MCP server.
        let (page, _) = serve(|_| (200, vec![("Content-Type", "text/html; charset=utf-8".into())], "<html></html>".into()));
        assert!(client_err(&page).contains("returns a web page"));
        // Plain http to a public address is refused before anything is sent.
        let error = client_err("http://example.com/mcp");
        assert!(error.contains("isn't a secure address"), "{error}");
    }

    fn client_err(url: &str) -> String {
        client(url, vec![]).start().unwrap_err()
    }
}
