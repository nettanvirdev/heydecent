//! Fake api.anthropic.com (MockAnthropic.swift): /v1/models and /v1/messages (streaming SSE or a JSON
//! message) answered in-process with the real wire format, error shapes and per-model request rules, so
//! the real client runs end to end without a key or a network.
//!
//! Test hooks in the last user message: `mock:overloaded` (529 once, then success on retry),
//! `mock:ratelimit` (429), `mock:refuse` (stop_reason "refusal"), `mock:slow` (2 s to first token),
//! `mock:error` (an `event: error` mid-stream).

use super::anthropic::{FALLBACK_BETA, TABLE};
use super::http::{Request, Response};
use base64::Engine as _;
use serde_json::{Map, Value, json};
use std::collections::HashSet;
use std::io::{Cursor, ErrorKind, Read};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{Receiver, RecvTimeoutError, Sender, channel};
use std::sync::{Arc, Mutex};
use std::time::Duration;

static OVERLOADED_ONCE: Mutex<Option<HashSet<String>>> = Mutex::new(None);
const SIGNATURE: &str = "EqQBCkgIARABGAIiQMockSignatureNotARealOne";

pub fn handle(req: &Request) -> Response {
    #[cfg(test)]
    CAPTURED.lock().unwrap().push((req.url.clone(), req.headers.clone(), String::from_utf8_lossy(&req.body).into_owned()));
    // Auth first, like the real API.
    let Some(key) = req.header("x-api-key").filter(|k| !k.is_empty()) else {
        return error(401, "authentication_error", "x-api-key header is required");
    };
    if key.starts_with("bad") || key.starts_with("sk-ant-invalid") {
        return error(401, "authentication_error", "invalid x-api-key");
    }
    if req.header("anthropic-version").is_none() {
        return error(400, "invalid_request_error", "anthropic-version: header is required");
    }
    let rest = req.url.split_once("://").map_or(req.url.as_str(), |(_, r)| r);
    let path_query = rest.find('/').map_or("/", |i| &rest[i..]);
    let (path, query) = path_query.split_once('?').unwrap_or((path_query, ""));
    match (req.method, path) {
        ("HEAD", "/v1/models" | "/v1/messages") => Response { status: 405, body: Box::new(Cursor::new(Vec::new())) },
        ("GET", "/v1/models") => {
            let limit = query.split('&').find_map(|p| p.strip_prefix("limit=")).and_then(|v| v.parse::<i64>().ok()).unwrap_or(20);
            let data: Vec<Value> = TABLE
                .iter()
                .take(limit.max(1) as usize)
                .map(|c| json!({ "type": "model", "id": c.model.id, "display_name": c.model.name, "created_at": "2026-09-01T00:00:00Z" }))
                .collect();
            let first = data.first().map_or(Value::Null, |d| d["id"].clone());
            let last = data.last().map_or(Value::Null, |d| d["id"].clone());
            json_response(200, &json!({ "data": data, "has_more": limit < TABLE.len() as i64, "first_id": first, "last_id": last }))
        }
        ("POST", "/v1/messages") => messages(req),
        _ => error(404, "not_found_error", "Not found"),
    }
}

// MARK: /v1/messages

fn messages(req: &Request) -> Response {
    let Ok(body) = serde_json::from_slice::<Value>(&req.body) else {
        return error(400, "invalid_request_error", "There was an issue with the request body: invalid JSON");
    };
    let Some(model) = body["model"].as_str() else { return error(400, "invalid_request_error", "model: Field required") };
    if !TABLE.iter().any(|c| c.model.id == model) {
        return error(404, "not_found_error", &format!("model: {model}"));
    }
    let Some(max_tokens) = body["max_tokens"].as_i64() else { return error(400, "invalid_request_error", "max_tokens: Field required") };
    if max_tokens < 1 {
        return error(400, "invalid_request_error", "max_tokens: must be greater than or equal to 1");
    }
    let messages = body["messages"].as_array().cloned().unwrap_or_default();
    if messages.is_empty() {
        return error(400, "invalid_request_error", "messages: at least one message is required");
    }
    if let Some(problem) = rule_violation(model, &body, req).or_else(|| tool_violation(model, &body, &messages)) {
        return error(400, "invalid_request_error", &problem);
    }
    // Agents: tools in the request (or the agent system prompt) get a tool-use conversation.
    if body["stream"] != true && is_agent_request(&body) {
        return agent_message(model, &body, &messages);
    }

    let last = messages.iter().rev().find(|m| m["role"] == "user").cloned().unwrap_or_default();
    let (text, image) = user_content(&last);
    let lower = text.to_lowercase();

    if lower.contains("mock:ratelimit") {
        return error(429, "rate_limit_error", "Number of request tokens has exceeded your per-minute rate limit");
    }
    if lower.contains("mock:overloaded") {
        let first = {
            let mut once = OVERLOADED_ONCE.lock().unwrap();
            let set = once.get_or_insert_with(HashSet::new);
            if set.remove(&text) { false } else { set.insert(text.clone()) }
        };
        if first {
            return error(529, "overloaded_error", "Overloaded");
        }
    }

    let refuse = lower.contains("mock:refuse");
    let reply = if refuse { String::new() } else { reply_text(&text, image) };
    let input_tokens = estimate_input_tokens(&body);
    let thinks = thinking_on(&body);

    if body["stream"] == true {
        return stream(model.to_owned(), reply, refuse, max_tokens, input_tokens, thinks, lower.contains("mock:slow"), lower.contains("mock:error"));
    }
    let (visible, stop, out_tokens) = truncate(&reply, max_tokens);
    let mut content = Vec::new();
    if thinks {
        content.push(json!({ "type": "thinking", "thinking": "", "signature": SIGNATURE }));
    }
    if !visible.is_empty() {
        content.push(json!({ "type": "text", "text": visible }));
    }
    std::thread::sleep(Duration::from_millis(350));
    json_response(200, &json!({
        "id": message_id(), "type": "message", "role": "assistant", "model": model, "content": content,
        "stop_reason": if refuse { "refusal" } else { stop }, "stop_sequence": null,
        "usage": { "input_tokens": input_tokens, "output_tokens": out_tokens, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0 },
    }))
}

/// The strict request rules of the real API for these models.
fn rule_violation(model: &str, body: &Value, req: &Request) -> Option<String> {
    for p in ["temperature", "top_p", "top_k"] {
        if body.get(p).is_some() {
            return Some(format!("{p}: sampling parameters are not supported for this model"));
        }
    }
    if body["messages"].as_array().and_then(|m| m.last()).is_some_and(|m| m["role"] == "assistant") {
        return Some("This model does not support assistant message prefill. The conversation must end with a user message.".into());
    }
    if let Some(thinking) = body["thinking"].as_object() {
        match thinking.get("type").and_then(Value::as_str).unwrap_or("") {
            "adaptive" => {}
            "enabled" => return Some("thinking.type.enabled: budget_tokens is not supported for this model; use thinking.type.adaptive".into()),
            "disabled" if model != "claude-haiku-5-5" => {
                return Some(if model == "claude-sonnet-5-5" {
                    "thinking.type.disabled is not supported for this model; use thinking.type.between_tools".into()
                } else {
                    "thinking.type.disabled is not supported for this model".into()
                });
            }
            "disabled" => {}
            "between_tools" => {
                if model != "claude-sonnet-5-5" {
                    return Some("thinking.type.between_tools is not supported for this model".into());
                }
                if thinking.len() > 1 {
                    return Some("thinking.between_tools: Extra inputs are not permitted".into());
                }
            }
            _ => return Some("thinking.type: Input should be 'adaptive', 'enabled', 'disabled' or 'between_tools'".into()),
        }
    }
    if let Some(effort) = body["output_config"]["effort"].as_str()
        && !["low", "medium", "high", "xhigh", "max"].contains(&effort)
    {
        return Some("output_config.effort: Input should be 'low', 'medium', 'high', 'xhigh' or 'max'".into());
    }
    if let Some(fallbacks) = body.get("fallbacks") {
        let betas: Vec<&str> = req.header("anthropic-beta").unwrap_or("").split(',').map(str::trim).collect();
        if let Some(s) = fallbacks.as_str() {
            if s != "default" {
                return Some("fallbacks: Input should be 'default' or a list".into());
            }
            if !betas.contains(&FALLBACK_BETA) {
                return Some(format!("fallbacks: Extra inputs are not permitted (requires anthropic-beta: {FALLBACK_BETA})"));
            }
        } else {
            if model == "claude-haiku-5-5" {
                return Some("fallbacks: this model has no fallback models".into());
            }
            if !betas.contains(&"server-side-fallback-2026-06-01") {
                return Some("fallbacks: Extra inputs are not permitted".into());
            }
        }
    }
    None
}

/// Tool-use rules: no forced tool_choice on these models, every tool_use answered by a tool_result (results
/// first) in the next user turn, thinking blocks echoed with their signature, at most 4 cache breakpoints.
fn tool_violation(model: &str, body: &Value, messages: &[Value]) -> Option<String> {
    if let Some(kind) = body["tool_choice"]["type"].as_str()
        && (kind == "any" || kind == "tool")
        && model != "claude-haiku-5-5"
    {
        return Some("tool_choice: type \"tool\" and \"any\" are not supported for this model.".into());
    }
    let empty = Vec::new();
    let tools = body["tools"].as_array().unwrap_or(&empty);
    for tool in tools {
        let name = tool["name"].as_str().unwrap_or("");
        let valid = (1..=64).contains(&name.len()) && name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-');
        if !valid {
            return Some("tools: name must match ^[a-zA-Z0-9_-]{1,64}$".into());
        }
        if !tool["input_schema"].is_object() && tool.get("type").is_none() {
            return Some(format!("tools.{name}.input_schema: Field required"));
        }
    }
    let cached = |list: &Value| list.as_array().map_or(0, |a| a.iter().filter(|b| b.get("cache_control").is_some()).count());
    let mut breakpoints = cached(&body["system"]) + cached(&body["tools"]);
    for (i, message) in messages.iter().enumerate() {
        let content = message["content"].as_array().unwrap_or(&empty);
        breakpoints += cached(&message["content"]);
        if message["role"] != "assistant" {
            continue;
        }
        if content.iter().any(|b| b["type"] == "thinking" && !b["signature"].is_string()) {
            return Some(format!("messages.{i}.content: thinking blocks must be passed back with their signature"));
        }
        let ids: Vec<&str> = content.iter().filter(|b| b["type"] == "tool_use").filter_map(|b| b["id"].as_str()).collect();
        if ids.is_empty() || i + 1 >= messages.len() {
            continue;
        }
        let next = messages[i + 1]["content"].as_array().unwrap_or(&empty);
        let result_ids: Vec<&str> = next.iter().filter(|b| b["type"] == "tool_result").filter_map(|b| b["tool_use_id"].as_str()).collect();
        if let Some(missing) = ids.iter().find(|id| !result_ids.contains(id)) {
            return Some(format!("messages.{}: `tool_use` ids were found without `tool_result` blocks immediately after: {missing}.", i + 1));
        }
        if let Some(first_other) = next.iter().position(|b| b["type"] != "tool_result")
            && first_other < result_ids.len()
        {
            return Some(format!("messages.{}: tool_result blocks must come before any other content.", i + 1));
        }
    }
    (breakpoints > 4).then(|| format!("A maximum of 4 blocks with cache_control may be provided. Found {breakpoints}."))
}

fn is_agent_request(body: &Value) -> bool {
    if body["tools"].as_array().is_some_and(|t| !t.is_empty()) {
        return true;
    }
    let system: String = body["system"].as_array().into_iter().flatten().filter_map(|b| b["text"].as_str()).collect();
    system.contains(super::agents::MARKER)
}

/// One agent step: with tools and no results yet, call the first tool; otherwise write the report from what
/// the tools returned.
fn agent_message(model: &str, body: &Value, messages: &[Value]) -> Response {
    let empty = Vec::new();
    let tools = body["tools"].as_array().unwrap_or(&empty);
    let last = messages.last().cloned().unwrap_or_default();
    let last_content = last["content"].as_array().unwrap_or(&empty);
    let results: Vec<&Value> = last_content.iter().filter(|b| b["type"] == "tool_result").collect();
    let first_text = user_content(messages.first().unwrap_or(&Value::Null)).0;
    let topic = first_text
        .split('\n')
        .find_map(|l| l.strip_prefix("Task: "))
        .map_or_else(|| super::prefix(&user_content(&last).0, 60).to_owned(), str::to_owned);

    let mut content = Vec::new();
    if thinking_on(body) {
        content.push(json!({ "type": "thinking", "thinking": "", "signature": SIGNATURE }));
    }
    let stop;
    if let Some(tool) = tools.first().filter(|_| results.is_empty() && last["role"] == "user") {
        let mut input = Map::new();
        let schema = &tool["input_schema"];
        let properties = schema["properties"].as_object().cloned().unwrap_or_default();
        let names: Vec<String> = match schema["required"].as_array() {
            Some(r) => r.iter().filter_map(|v| v.as_str().map(str::to_owned)).collect(),
            None => properties.keys().take(1).cloned().collect(),
        };
        for name in names {
            let kind = properties.get(&name).and_then(|p| p["type"].as_str());
            let value = if matches!(kind, Some("integer" | "number")) { json!(3) } else { json!(topic) };
            input.insert(name, value);
        }
        content.push(json!({ "type": "text", "text": "Let me look that up." }));
        content.push(json!({ "type": "tool_use", "id": format!("toolu_mock_{}", short_id()), "name": tool["name"].as_str().unwrap_or("tool"), "input": input }));
        stop = "tool_use";
    } else {
        let found: Vec<String> = results
            .iter()
            .map(|b| match &b["content"] {
                Value::String(s) => s.clone(),
                Value::Array(a) => a.iter().filter_map(|x| x["text"].as_str()).collect::<Vec<_>>().join(" "),
                _ => String::new(),
            })
            .collect();
        let mut report = format!(
            "Summary: here's the gist on {}: in demo mode i can only pretend, but the pieces are all here.\n\n## {topic}\n\n",
            topic.to_lowercase()
        );
        if found.is_empty() {
            report += "_No tools were available, so this is unverified._\n\n- Demo mode answers from nothing in particular.\n- Add your Anthropic key in Settings for a real report.\n";
        } else {
            report += &found.iter().map(|f| format!("- Found: {}", super::prefix(f, 200).replace('\n', " "))).collect::<Vec<_>>().join("\n");
            report += "\n\n## Sources\n\n- https://example.com/demo-source\n";
        }
        content.push(json!({ "type": "text", "text": report }));
        stop = "end_turn";
    }
    std::thread::sleep(Duration::from_millis(350));
    let out_text: String = content.iter().filter_map(|b| b["text"].as_str()).collect();
    json_response(200, &json!({
        "id": message_id(), "type": "message", "role": "assistant", "model": model, "content": content,
        "stop_reason": stop, "stop_sequence": null,
        "usage": { "input_tokens": estimate_input_tokens(body), "output_tokens": tokens(&out_text) + 20,
                   "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0 },
    }))
}

fn thinking_on(body: &Value) -> bool {
    !matches!(body["thinking"]["type"].as_str(), Some("disabled" | "between_tools"))
}

/// Text of a message and the pixel size of its first image, if any.
fn user_content(message: &Value) -> (String, Option<(f64, f64)>) {
    if let Some(s) = message["content"].as_str() {
        return (s.to_owned(), None);
    }
    let mut texts = Vec::new();
    let mut size = None;
    for block in message["content"].as_array().into_iter().flatten() {
        match block["type"].as_str() {
            Some("text") => texts.extend(block["text"].as_str().map(str::to_owned)),
            Some("image") if size.is_none() => {
                if let Some(b64) = block["source"]["data"].as_str() {
                    size = Some(image_size(b64).unwrap_or((1512.0, 982.0)));
                }
            }
            _ => {}
        }
    }
    (texts.join("\n"), size)
}

/// Reads just the PNG or JPEG header for its pixel size.
fn image_size(b64: &str) -> Option<(f64, f64)> {
    let d = base64::engine::general_purpose::STANDARD.decode(b64).ok()?;
    let be = |i: usize, n: usize| d.get(i..i + n).map(|b| b.iter().fold(0u32, |a, &x| a << 8 | x as u32));
    if d.starts_with(&[0x89, b'P', b'N', b'G']) {
        return Some((be(16, 4)? as f64, be(20, 4)? as f64));
    }
    if !d.starts_with(&[0xFF, 0xD8]) {
        return None;
    }
    let mut i = 2;
    while i + 9 < d.len() {
        if d[i] != 0xFF {
            return None;
        }
        let marker = d[i + 1];
        if (0xC0..=0xCF).contains(&marker) && ![0xC4, 0xC8, 0xCC].contains(&marker) {
            return Some((be(i + 7, 2)? as f64, be(i + 5, 2)? as f64));
        }
        i += 2 + be(i + 2, 2)? as usize;
    }
    None
}

// MARK: Replies

/// Deterministic demo reply in the app's spoken style.
pub fn reply_text(text: &str, image_size: Option<(f64, f64)>) -> String {
    let lower = text.to_lowercase();
    let words: HashSet<&str> = lower.split(|c: char| !c.is_alphabetic() && c != '\'' && c != '’').filter(|w| !w.is_empty()).collect();
    if lower.contains("circled") {
        return "ooh, that circled bit? looks like something worth a closer look. in demo mode i can't really see it yet, add your anthropic key and i'll tell you for real (ˆ▽ˆ)".into();
    }
    let point_words = ["draw", "circle", "point", "show", "where", "find", "interesting"];
    if let Some((w, h)) = image_size
        && point_words.iter().any(|p| words.contains(p))
    {
        // Windows 11's Start button: the first of the centered taskbar icons (snapping lands it exactly)
        let x = (w * 0.362).round() as i64;
        let y = (h - h * 0.022).round() as i64;
        let r = 8.max((w * 0.02).round() as i64);
        return format!("found something! [[point:{x},{y},{r}|start button]] that's the start button, it has sleep, restart and settings (ˆ▽ˆ)");
    }
    if ["hi", "hello", "hey", "hiya", "howdy"].iter().any(|g| words.contains(g))
        || lower.contains("my name is")
        || words.contains("i'm")
        || words.contains("i’m")
        || lower.contains("i am ")
    {
        return "hey, nice to meet you! (^‿^) i'm your little buddy up in the notch.".into();
    }
    "good question! i'm in demo mode right now, so i can only give you pretend answers, but add your anthropic key in settings and i'll really dig into it.".into()
}

/// Splits a reply into stream deltas of 1–3 words (spaces kept, so they concatenate exactly).
pub fn deltas(reply: &str) -> Vec<String> {
    let mut pieces = Vec::new();
    let mut current = String::new();
    let (mut words, mut target, mut i) = (0, 1, 0);
    for ch in reply.chars() {
        current.push(ch);
        if ch == ' ' {
            words += 1;
            if words >= target {
                pieces.push(std::mem::take(&mut current));
                words = 0;
                i += 1;
                target = [1, 3, 2, 2, 1, 3][i % 6];
            }
        }
    }
    if !current.is_empty() {
        pieces.push(current);
    }
    pieces
}

fn tokens(s: &str) -> i64 {
    1.max((s.chars().count() as f64 / 3.6).ceil() as i64)
}

fn truncate(reply: &str, max_tokens: i64) -> (String, &'static str, i64) {
    let (mut out, mut used) = (String::new(), 0);
    for piece in deltas(reply) {
        let t = tokens(&piece);
        if used + t > max_tokens {
            return (out, "max_tokens", used);
        }
        out += &piece;
        used += t;
    }
    (out, "end_turn", used.max(1))
}

fn estimate_input_tokens(body: &Value) -> i64 {
    let (mut chars, mut images) = (0usize, 0i64);
    let count = |v: &Value| v.as_str().map_or(0, |s| s.chars().count());
    for s in body["system"].as_array().into_iter().flatten() {
        chars += count(&s["text"]);
    }
    chars += count(&body["system"]);
    for m in body["messages"].as_array().into_iter().flatten() {
        chars += count(&m["content"]);
        for b in m["content"].as_array().into_iter().flatten() {
            chars += count(&b["text"]);
            images += i64::from(b["type"] == "image");
        }
    }
    1.max(chars as i64 / 4) + images * 1_600
}

fn short_id() -> String {
    uuid::Uuid::new_v4().simple().to_string()[..20].to_owned()
}

fn message_id() -> String {
    format!("msg_mock_{}", short_id())
}

// MARK: SSE

/// The client's end of a streamed response. Dropping it tells the handler to stop.
struct Pipe {
    rx: Receiver<Vec<u8>>,
    chunk: Cursor<Vec<u8>>,
    gone: Arc<AtomicBool>,
}

impl Read for Pipe {
    fn read(&mut self, out: &mut [u8]) -> std::io::Result<usize> {
        if self.chunk.position() as usize >= self.chunk.get_ref().len() {
            match self.rx.recv_timeout(Duration::from_millis(20)) {
                Ok(next) => self.chunk = Cursor::new(next),
                // nothing yet: let the reader look at its cancel flag, then read again
                Err(RecvTimeoutError::Timeout) => return Err(ErrorKind::Interrupted.into()),
                Err(RecvTimeoutError::Disconnected) => return Ok(0),
            }
        }
        self.chunk.read(out)
    }
}

impl Drop for Pipe {
    fn drop(&mut self) {
        self.gone.store(true, Ordering::SeqCst);
    }
}

/// The handler's end: writes are dropped once the client is gone; `sleep` returns false then.
struct Conn {
    tx: Sender<Vec<u8>>,
    gone: Arc<AtomicBool>,
}

impl Conn {
    fn event(&self, name: &str, object: Value) {
        self.tx.send(format!("event: {name}\ndata: {object}\n\n").into_bytes()).ok();
    }

    fn sleep(&self, seconds: f64) -> bool {
        let end = std::time::Instant::now() + Duration::from_secs_f64(seconds);
        while std::time::Instant::now() < end {
            if self.gone.load(Ordering::SeqCst) {
                return false;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        !self.gone.load(Ordering::SeqCst)
    }
}

#[allow(clippy::too_many_arguments)]
fn stream(model: String, reply: String, refuse: bool, max_tokens: i64, input_tokens: i64, thinks: bool, slow: bool, mid_error: bool) -> Response {
    let (tx, rx) = channel();
    let gone = Arc::new(AtomicBool::new(false));
    let c = Conn { tx, gone: gone.clone() };
    std::thread::spawn(move || {
        if !c.sleep(if slow { 0.15 } else { 0.12 }) {
            return;
        }
        c.event("message_start", json!({ "type": "message_start", "message": {
            "id": message_id(), "type": "message", "role": "assistant", "model": model, "content": [],
            "stop_reason": null, "stop_sequence": null,
            "usage": { "input_tokens": input_tokens, "output_tokens": 1, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0 },
        }}));
        c.event("ping", json!({ "type": "ping" }));
        let mut index = 0;
        if thinks {
            // Omitted-display thinking: an empty thinking block with only a signature.
            c.event("content_block_start", json!({ "type": "content_block_start", "index": index,
                "content_block": { "type": "thinking", "thinking": "", "signature": "" } }));
            if !c.sleep(0.05) {
                return;
            }
            c.event("content_block_delta", json!({ "type": "content_block_delta", "index": index,
                "delta": { "type": "signature_delta", "signature": SIGNATURE } }));
            c.event("content_block_stop", json!({ "type": "content_block_stop", "index": index }));
            index += 1;
        }
        if !c.sleep(if slow { 1.85 } else { 0.23 }) {
            return; // ≈350 ms (2 s with mock:slow) to the first text
        }
        let mut stop = if refuse { "refusal" } else { "end_turn" };
        let mut used = 0;
        if !reply.is_empty() {
            c.event("content_block_start", json!({ "type": "content_block_start", "index": index, "content_block": { "type": "text", "text": "" } }));
            for (n, piece) in deltas(&reply).into_iter().enumerate() {
                let t = tokens(&piece);
                if used + t > max_tokens {
                    stop = "max_tokens";
                    break;
                }
                used += t;
                if n > 0 && !c.sleep(0.03) {
                    return;
                }
                c.event("content_block_delta", json!({ "type": "content_block_delta", "index": index, "delta": { "type": "text_delta", "text": piece } }));
                if mid_error && n == 3 {
                    c.event("error", json!({ "type": "error", "error": { "type": "overloaded_error", "message": "Overloaded" } }));
                    return;
                }
            }
            c.event("content_block_stop", json!({ "type": "content_block_stop", "index": index }));
        }
        c.event("message_delta", json!({ "type": "message_delta", "delta": { "stop_reason": stop, "stop_sequence": null }, "usage": { "output_tokens": used.max(1) } }));
        c.event("message_stop", json!({ "type": "message_stop" }));
    });
    Response { status: 200, body: Box::new(Pipe { rx, chunk: Cursor::new(Vec::new()), gone }) }
}

// MARK: Responses

fn json_response(status: u16, object: &Value) -> Response {
    Response { status, body: Box::new(Cursor::new(serde_json::to_vec(object).unwrap_or_default())) }
}

fn error(status: u16, kind: &str, message: &str) -> Response {
    json_response(status, &json!({ "type": "error", "error": { "type": kind, "message": message }, "request_id": format!("req_mock_{}", &short_id()[..8]) }))
}

// MARK: Test capture

/// Requests the mock received: (url, headers, body).
#[cfg(test)]
pub(crate) static CAPTURED: Mutex<Vec<(String, Vec<(&'static str, String)>, String)>> = Mutex::new(Vec::new());

/// How many requests to `path` had `needle` in their body.
#[cfg(test)]
pub(crate) fn captured_count(path: &str, needle: &str) -> usize {
    CAPTURED.lock().unwrap().iter().filter(|(u, _, b)| u.contains(path) && b.contains(needle)).count()
}

/// Bodies of the requests to `path` whose body has `needle`, oldest first, with their headers.
#[cfg(test)]
pub(crate) fn captured(path: &str, needle: &str) -> Vec<(Vec<(&'static str, String)>, Value)> {
    CAPTURED
        .lock()
        .unwrap()
        .iter()
        .filter(|(u, _, b)| u.contains(path) && b.contains(needle))
        .map(|(_, h, b)| (h.clone(), serde_json::from_str(b).unwrap_or_default()))
        .collect()
}
