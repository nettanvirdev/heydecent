//! Claude through the Messages API, streamed over SSE (AnthropicProvider.swift). `key == None` sends
//! the same requests to the in-process mock (`mock.rs`).

use super::http::{self, SseEvent, SseParser};
use super::{KeyCheck, LlmEvent, LlmMessage, LlmModel, LlmPart, LlmRequest, LlmRole, ProviderError, Speed};
use base64::Engine as _;
use serde_json::{Map, Value, json};
use std::collections::{BTreeMap, HashMap};
use std::io::ErrorKind;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

pub const BASE_URL: &str = "https://api.anthropic.com";
pub const API_VERSION: &str = "2023-06-01";
pub const FALLBACK_BETA: &str = "server-side-fallback-2026-07-01";
pub const MOCK_KEY: &str = "mock-key";
pub const DEFAULT_MODEL: &str = "claude-haiku-5-5";

// MARK: Models

/// How a model wants thinking configured. These are strict API rules; a wrong combination is a 400.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Thinking {
    /// Don't send `thinking` (the model always thinks; disabling is a 400).
    Omit,
    /// `{"type":"disabled"}`.
    Disabled,
    /// `{"type":"between_tools"}` (no other fields allowed).
    BetweenTools,
}

pub struct ModelConfig {
    pub model: LlmModel,
    pub thinking: Thinking,
    pub effort: &'static str,
    /// Send `fallbacks: "default"` + the server-side-fallback beta (re-runs refusals on another model).
    pub server_fallback: bool,
}

const fn model(id: &'static str, name: &'static str, detail: &'static str, speed: Speed) -> LlmModel {
    LlmModel { id, name, detail, speed, supports_images: true, context_window: 1_000_000 }
}

/// Add a row here when adding a model.
pub static TABLE: [ModelConfig; 4] = [
    ModelConfig {
        model: model("claude-haiku-5-5", "Claude Haiku 5.5", "Fastest. Best for talking.", Speed::Fastest),
        thinking: Thinking::Disabled,
        effort: "low",
        server_fallback: false,
    },
    ModelConfig {
        model: model("claude-sonnet-5-5", "Claude Sonnet 5.5", "Smarter, still quick.", Speed::Fast),
        thinking: Thinking::BetweenTools,
        effort: "low",
        server_fallback: true,
    },
    ModelConfig {
        model: model("claude-opus-5-5", "Claude Opus 5.5", "Smartest. Thinks first, so slower.", Speed::Slow),
        thinking: Thinking::Omit,
        effort: "low",
        server_fallback: true,
    },
    ModelConfig {
        model: model("claude-fable-5-1", "Claude Fable 5.1", "Most capable. Slowest and priciest.", Speed::Slow),
        thinking: Thinking::Omit,
        effort: "low",
        server_fallback: true,
    },
];

pub fn config(model_id: &str) -> Option<&'static ModelConfig> {
    TABLE.iter().find(|c| c.model.id == model_id)
}

pub fn models() -> impl Iterator<Item = &'static LlmModel> {
    TABLE.iter().map(|c| &c.model)
}

// MARK: Request

/// The JSON body and the `anthropic-beta` values for one request.
pub fn body(r: &LlmRequest, stream: bool) -> (Value, Vec<&'static str>) {
    let messages: Vec<Value> = r.messages.iter().enumerate().map(|(i, m)| wire_message(m, r.cache_through == Some(i))).collect();
    let mut body = json!({ "model": r.model, "max_tokens": r.max_tokens, "stream": stream, "messages": messages });
    let mut system = Vec::new();
    if !r.system.is_empty() {
        system.push(json!({ "type": "text", "text": r.system, "cache_control": { "type": "ephemeral" } }));
    }
    if !r.memory.is_empty() {
        system.push(json!({ "type": "text", "text": r.memory, "cache_control": { "type": "ephemeral" } }));
    }
    if !system.is_empty() {
        body["system"] = system.into();
    }
    if !r.tools.is_empty() {
        let mut tools: Vec<Value> = r
            .tools
            .iter()
            .map(|t| {
                let schema = if t.input_schema.is_object() { t.input_schema.clone() } else { json!({ "type": "object" }) };
                let mut entry = json!({ "name": t.qualified_name, "description": super::prefix(&t.description, 1000), "input_schema": schema });
                if r.deferred_tools.contains(&t.qualified_name) {
                    entry["defer_loading"] = true.into();
                }
                entry
            })
            .collect();
        // Deferred tools are found with the server-side tool search when needed.
        if r.tools.iter().any(|t| r.deferred_tools.contains(&t.qualified_name)) {
            tools.push(json!({ "type": "tool_search_tool_bm25_20251119", "name": "tool_search_tool_bm25" }));
        }
        body["tools"] = tools.into();
    }
    let mut betas = Vec::new();
    // Unknown models get no thinking/effort fields (safest for anything not in the table).
    if let Some(c) = config(&r.model) {
        match c.thinking {
            Thinking::Omit => {}
            Thinking::Disabled => body["thinking"] = json!({ "type": "disabled" }),
            Thinking::BetweenTools => body["thinking"] = json!({ "type": "between_tools" }),
        }
        if c.thinking != Thinking::BetweenTools && !r.tools.is_empty() {
            if let Some(name) = r.force_tool_name.as_ref().filter(|n| r.tools.iter().any(|t| &t.qualified_name == *n)) {
                body["tool_choice"] = json!({ "type": "tool", "name": name });
            } else if r.force_tool {
                body["tool_choice"] = json!({ "type": "any" });
            }
        }
        body["output_config"] = json!({ "effort": c.effort });
        if c.server_fallback {
            body["fallbacks"] = "default".into();
            betas.push(FALLBACK_BETA);
        }
    }
    (body, betas)
}

fn wire_message(m: &LlmMessage, cache: bool) -> Value {
    let mut content: Vec<Value> = Vec::new();
    for part in &m.parts {
        match part {
            LlmPart::Text(t) if !t.is_empty() => content.push(json!({ "type": "text", "text": t })),
            LlmPart::Text(_) => {}
            LlmPart::Image(data, media_type) => content.push(json!({
                "type": "image",
                "source": { "type": "base64", "media_type": media_type, "data": base64::engine::general_purpose::STANDARD.encode(&**data) },
            })),
            LlmPart::Blocks(v) => content.extend(v.as_array().into_iter().flatten().cloned()),
        }
    }
    if content.is_empty() {
        content.push(json!({ "type": "text", "text": "…" })); // empty content is a 400
    }
    if cache && let Some(last) = content.last_mut() {
        last["cache_control"] = json!({ "type": "ephemeral" });
    }
    let role = if m.role == LlmRole::User { "user" } else { "assistant" };
    json!({ "role": role, "content": content })
}

pub fn request(r: &LlmRequest, key: &str) -> http::Request {
    let (json, betas) = body(r, true);
    let mut headers = vec![
        ("x-api-key", key.to_owned()),
        ("anthropic-version", API_VERSION.to_owned()),
        ("content-type", "application/json".to_owned()),
        ("accept", "text/event-stream".to_owned()),
    ];
    if !betas.is_empty() {
        headers.push(("anthropic-beta", betas.join(",")));
    }
    http::Request {
        method: "POST",
        url: format!("{BASE_URL}/v1/messages"),
        headers,
        body: serde_json::to_vec(&json).unwrap_or_default(),
        timeout: Duration::from_secs(30),
    }
}

// MARK: Streaming

/// Streams one reply into `emit`, on the calling thread. Returns after `Done`, or with a `ProviderError`
/// (`Cancelled` soon after `cancel` is set). `key == None` talks to the mock.
pub fn stream(r: &LlmRequest, key: Option<&str>, cancel: &AtomicBool, emit: &mut dyn FnMut(LlmEvent)) -> Result<(), ProviderError> {
    stream_with(r, key.unwrap_or(MOCK_KEY), key.is_none(), cancel, emit)
}

/// Streams with an explicit key against the mock or the network (tests use the mock with chosen keys).
pub fn stream_with(r: &LlmRequest, key: &str, mock: bool, cancel: &AtomicBool, emit: &mut dyn FnMut(LlmEvent)) -> Result<(), ProviderError> {
    let req = request(r, key);
    let cancelled = || cancel.load(Ordering::SeqCst);
    let mut yielded_text = false;
    let mut attempt = 0;
    loop {
        let result = run_once(&req, mock, cancel, &mut |e| {
            if matches!(e, LlmEvent::Text(_)) {
                yielded_text = true;
            }
            emit(e);
        });
        match result {
            Ok(()) => return Ok(()),
            Err(e) => {
                if e != ProviderError::Cancelled && attempt == 0 && !yielded_text && http::is_retryable(&e) {
                    attempt += 1;
                    sleep(Duration::from_millis(400), cancel);
                    if !cancelled() {
                        continue;
                    }
                }
                return Err(if cancelled() { ProviderError::Cancelled } else { e });
            }
        }
    }
}

/// Sleeps in small steps; returns early once cancelled.
pub(crate) fn sleep(d: Duration, cancel: &AtomicBool) {
    let end = std::time::Instant::now() + d;
    while !cancel.load(Ordering::SeqCst) {
        let left = end.saturating_duration_since(std::time::Instant::now());
        if left.is_zero() {
            break;
        }
        std::thread::sleep(left.min(Duration::from_millis(10)));
    }
}

/// One HTTP attempt.
// ponytail: a stalled real socket read can't be interrupted, so a cancel lands at the next byte (or the timeout).
fn run_once(req: &http::Request, mock: bool, cancel: &AtomicBool, emit: &mut dyn FnMut(LlmEvent)) -> Result<(), ProviderError> {
    let mut response = http::send(req, mock)?;
    if !(200..300).contains(&response.status) {
        let status = response.status;
        return Err(api_error(status, &http::read_body(response)));
    }
    let mut parser = SseParser::default();
    let mut state = StreamState::default();
    let mut buf = [0u8; 4096];
    loop {
        if cancel.load(Ordering::SeqCst) {
            return Err(ProviderError::Cancelled);
        }
        let n = match response.body.read(&mut buf) {
            Ok(0) => break,
            Ok(n) => n,
            Err(e) if e.kind() == ErrorKind::Interrupted => continue,
            Err(e) => return Err(ProviderError::Network(e.to_string())),
        };
        for &b in &buf[..n] {
            if let Some(event) = parser.push(b)
                && state.handle(&event, emit)?
            {
                // read to the end, so the connection goes back to the pool for the next request
                http::read_body(response);
                return Ok(());
            }
            if cancel.load(Ordering::SeqCst) {
                return Err(ProviderError::Cancelled);
            }
        }
    }
    if let Some(event) = parser.finish()
        && state.handle(&event, emit)?
    {
        return Ok(());
    }
    if cancel.load(Ordering::SeqCst) {
        return Err(ProviderError::Cancelled);
    }
    Err(ProviderError::Network("The connection closed before the reply finished.".into()))
}

/// Per-attempt SSE state. Blocks are tracked by index and type, never by position: thinking (or fallback)
/// blocks can come before the text.
#[derive(Default)]
struct StreamState {
    block_types: HashMap<i64, String>,
    /// Every block as it started, plus what streamed into it, to rebuild the full answer.
    blocks: BTreeMap<i64, Value>,
    texts: HashMap<i64, String>,
    inputs: HashMap<i64, String>,
    thinking: HashMap<i64, String>,
    signatures: HashMap<i64, String>,
    input_tokens: Option<u64>,
    output_tokens: Option<u64>,
    stop_reason: Option<String>,
}

impl StreamState {
    /// The answer's content blocks, rebuilt from the stream (thinking blocks kept with their signature).
    fn assembled_content(&self) -> Value {
        let mut out = Vec::new();
        for (index, block) in &self.blocks {
            let mut block = block.clone();
            match block["type"].as_str().unwrap_or("") {
                "text" => {
                    let text = self.texts.get(index).cloned().unwrap_or_default();
                    if text.is_empty() {
                        continue;
                    }
                    block["text"] = text.into();
                }
                // (server_tool_use: the tool search's query, sent back as it was.)
                "tool_use" | "server_tool_use" => {
                    if let Some(raw) = self.inputs.get(index).filter(|s| !s.is_empty()) {
                        block["input"] = serde_json::from_str(raw).unwrap_or_else(|_| Value::Object(Map::new()));
                    } else if block.get("input").is_none() {
                        block["input"] = Value::Object(Map::new());
                    }
                }
                "thinking" => {
                    let previous = block["thinking"].as_str().unwrap_or("").to_owned();
                    block["thinking"] = self.thinking.get(index).cloned().unwrap_or(previous).into();
                    if let Some(signature) = self.signatures.get(index) {
                        block["signature"] = signature.clone().into();
                    }
                }
                _ => {}
            }
            out.push(block);
        }
        Value::Array(out)
    }

    /// Returns true when the message is complete.
    fn handle(&mut self, event: &SseEvent, emit: &mut dyn FnMut(LlmEvent)) -> Result<bool, ProviderError> {
        let Ok(json) = serde_json::from_str::<Value>(&event.data) else { return Ok(false) };
        let kind = json["type"].as_str().or(event.event.as_deref()).unwrap_or("");
        let index = json["index"].as_i64().unwrap_or(-1);
        match kind {
            "message_start" => {
                if let Some(usage) = json["message"]["usage"].as_object() {
                    // Total prompt size, cached or not.
                    let parts: Vec<u64> = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"]
                        .iter()
                        .filter_map(|k| usage.get(*k).and_then(Value::as_u64))
                        .collect();
                    if !parts.is_empty() {
                        self.input_tokens = Some(parts.iter().sum());
                    }
                    if let Some(out) = usage.get("output_tokens").and_then(Value::as_u64) {
                        self.output_tokens = Some(out);
                    }
                }
            }
            "content_block_start" => {
                let block = if json["content_block"].is_object() { json["content_block"].clone() } else { json!({}) };
                let block_type = block["type"].as_str().unwrap_or("").to_owned();
                if block_type == "text"
                    && let Some(text) = block["text"].as_str().filter(|t| !t.is_empty())
                {
                    self.texts.entry(index).or_default().push_str(text);
                    emit(LlmEvent::Text(text.to_owned()));
                }
                self.block_types.insert(index, block_type);
                self.blocks.insert(index, block);
            }
            "content_block_delta" => {
                let delta = &json["delta"];
                let piece = |k: &str| delta[k].as_str().unwrap_or("").to_owned();
                // text_delta only is spoken; thinking_delta / signature_delta / input_json_delta are kept.
                match delta["type"].as_str() {
                    Some("text_delta") => {
                        if self.block_types.get(&index).is_none_or(|t| t == "text")
                            && let Some(text) = delta["text"].as_str().filter(|t| !t.is_empty())
                        {
                            self.texts.entry(index).or_default().push_str(text);
                            emit(LlmEvent::Text(text.to_owned()));
                        }
                    }
                    Some("input_json_delta") => self.inputs.entry(index).or_default().push_str(&piece("partial_json")),
                    Some("thinking_delta") => self.thinking.entry(index).or_default().push_str(&piece("thinking")),
                    Some("signature_delta") => self.signatures.entry(index).or_default().push_str(&piece("signature")),
                    _ => {}
                }
            }
            "content_block_stop" => {
                if self.block_types.get(&index).map(String::as_str) == Some("tool_use")
                    && let Some(block) = self.blocks.get(&index)
                {
                    let raw = self.inputs.get(&index).filter(|s| !s.is_empty()).map_or("{}", String::as_str);
                    emit(LlmEvent::ToolUse {
                        id: block["id"].as_str().unwrap_or("").to_owned(),
                        name: block["name"].as_str().unwrap_or("").to_owned(),
                        input: serde_json::from_str(raw).unwrap_or_else(|_| json!({})),
                    });
                }
            }
            "message_delta" => {
                if let Some(reason) = json["delta"]["stop_reason"].as_str() {
                    self.stop_reason = Some(reason.to_owned());
                }
                if let Some(out) = json["usage"]["output_tokens"].as_u64() {
                    self.output_tokens = Some(out);
                }
            }
            "message_stop" => {
                if self.stop_reason.as_deref() == Some("refusal") {
                    emit(LlmEvent::Refusal);
                }
                emit(LlmEvent::AssistantContent(self.assembled_content()));
                emit(LlmEvent::Done {
                    stop_reason: self.stop_reason.clone(),
                    input_tokens: self.input_tokens,
                    output_tokens: self.output_tokens,
                });
                return Ok(true);
            }
            "error" => {
                let err = &json["error"];
                return Err(api_error_type(err["type"].as_str().unwrap_or(""), err["message"].as_str().unwrap_or("Stream error")));
            }
            _ => {} // ping, unknown future events
        }
        Ok(false)
    }
}

// MARK: Errors

pub fn api_error(status: u16, body: &[u8]) -> ProviderError {
    let json: Value = serde_json::from_slice(body).unwrap_or_default();
    let err = &json["error"];
    let message = err["message"]
        .as_str()
        .map_or_else(|| String::from_utf8_lossy(&body[..body.len().min(300)]).into_owned(), str::to_owned);
    if status == 404 {
        return ProviderError::BadRequest(message);
    }
    if status == 500 && err["type"].as_str() == Some("overloaded_error") {
        return ProviderError::Overloaded;
    }
    http::provider_error(status, message)
}

/// Mid-stream `event: error` payloads carry a type instead of a status.
pub fn api_error_type(kind: &str, message: &str) -> ProviderError {
    match kind {
        "overloaded_error" => ProviderError::Overloaded,
        "rate_limit_error" => ProviderError::RateLimited,
        "authentication_error" => ProviderError::Unauthorized,
        "permission_error" => ProviderError::Forbidden,
        "invalid_request_error" | "not_found_error" | "request_too_large" => ProviderError::BadRequest(message.to_owned()),
        "api_error" => ProviderError::Server(500, message.to_owned()),
        _ => ProviderError::Server(0, message.to_owned()),
    }
}

// MARK: Key check & preconnect

/// Cheap check that a key works (lists one model; no tokens spent).
pub fn validate(key: &str) -> KeyCheck {
    validate_with(key, false)
}

pub fn validate_with(key: &str, mock: bool) -> KeyCheck {
    let req = http::Request {
        method: "GET",
        url: format!("{BASE_URL}/v1/models?limit=1"),
        headers: vec![("x-api-key", key.to_owned()), ("anthropic-version", API_VERSION.to_owned())],
        body: Vec::new(),
        timeout: Duration::from_secs(15),
    };
    let Ok(response) = http::send(&req, mock) else {
        return KeyCheck::Unreachable("Couldn't reach Anthropic. Check your internet connection.".into());
    };
    let status = response.status;
    match status {
        200..=299 => {
            http::read_body(response);
            KeyCheck::Valid
        }
        401 => KeyCheck::Invalid("Anthropic rejected that key.".into()),
        403 => KeyCheck::ValidRestricted("This key can't list models, but it may still be able to chat.".into()),
        429 | 500..=599 => KeyCheck::Unreachable("Anthropic is busy right now. Try again in a moment.".into()),
        _ => {
            let json: Value = serde_json::from_slice(&http::read_body(response)).unwrap_or_default();
            KeyCheck::Invalid(json["error"]["message"].as_str().map_or_else(|| format!("Anthropic answered with HTTP {status}."), str::to_owned))
        }
    }
}

/// Opens the TLS connection before the first real request (called when the talk keys go down).
/// A no-op when mocked (`key == None`).
pub fn preconnect(key: Option<&str>) {
    if key.is_some() {
        http::warm(&format!("{BASE_URL}/v1/models"));
    }
}

#[cfg(test)]
mod tests {
    use super::super::mock;
    use super::*;
    use std::time::Instant;

    #[derive(Default)]
    struct Run {
        text: String,
        events: Vec<LlmEvent>,
        error: Option<ProviderError>,
        first_text_ms: Option<u128>,
    }

    impl Run {
        fn done(&self) -> Option<(Option<String>, Option<u64>, Option<u64>)> {
            self.events.iter().find_map(|e| match e {
                LlmEvent::Done { stop_reason, input_tokens, output_tokens } => Some((stop_reason.clone(), *input_tokens, *output_tokens)),
                _ => None,
            })
        }
    }

    fn collect(r: &LlmRequest, key: &str) -> Run {
        let mut run = Run::default();
        let start = Instant::now();
        let cancel = AtomicBool::new(false);
        let result = stream_with(r, key, true, &cancel, &mut |e| {
            if let LlmEvent::Text(t) = &e {
                run.first_text_ms.get_or_insert(start.elapsed().as_millis());
                run.text.push_str(t);
            }
            run.events.push(e);
        });
        run.error = result.err();
        run
    }

    pub(crate) fn request(text: &str, model: &str, image: Option<Vec<u8>>, max_tokens: u32) -> LlmRequest {
        let mut parts = Vec::new();
        if let Some(image) = image {
            parts.push(LlmPart::Image(image.into(), "image/png"));
        }
        parts.push(LlmPart::Text(text.into()));
        LlmRequest::new(
            model,
            "You are HeyDecent, a tiny buddy in the notch. Speak briefly.",
            vec![LlmMessage::user("hi"), LlmMessage::assistant("hey!"), LlmMessage { role: LlmRole::User, parts }],
            max_tokens,
        )
    }

    fn req(text: &str) -> LlmRequest {
        request(text, DEFAULT_MODEL, None, 1024)
    }

    /// Just a PNG header: all the mock reads.
    pub(crate) fn png(width: u32, height: u32) -> Vec<u8> {
        let mut b = vec![0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, b'I', b'H', b'D', b'R'];
        b.extend(width.to_be_bytes());
        b.extend(height.to_be_bytes());
        b.extend([8, 6, 0, 0, 0, 0, 0, 0, 0]);
        b
    }

    #[test]
    fn mock_stream() {
        let plain = collect(&req("what's the capital of france?"), MOCK_KEY);
        let expected = mock::reply_text("what's the capital of france?", None);
        assert!(plain.error.is_none() && plain.text == expected, "{:?}", plain.error);
        let (stop, input, output) = plain.done().expect("done");
        assert!(stop.as_deref() == Some("end_turn") && input.unwrap_or(0) > 0 && output.unwrap_or(0) > 0);
        assert!(plain.first_text_ms.unwrap_or(0) >= 300, "realistic pacing");
        assert!(matches!(plain.events.iter().rev().nth(1), Some(LlmEvent::AssistantContent(_))));

        let point = collect(&request("where is the start button?", DEFAULT_MODEL, Some(png(1512, 982)), 1024), MOCK_KEY);
        assert!(point.text.contains("[[point:547,960,30|start button]]") && point.text.starts_with("found something!"), "{}", point.text);
        let circled = collect(&request("what's this circled thing?", DEFAULT_MODEL, Some(png(1512, 982)), 1024), MOCK_KEY);
        assert!(circled.text.starts_with("ooh, that circled bit?"));
        assert!(collect(&req("hello! my name is sam"), MOCK_KEY).text.starts_with("hey, nice to meet you!"));
    }

    #[test]
    fn mock_errors() {
        assert_eq!(collect(&req("hi"), "bad-key").error, Some(ProviderError::Unauthorized));
        let before = mock::captured_count("/v1/messages", "mock:overloaded");
        let overloaded = collect(&req("tell me a joke mock:overloaded"), MOCK_KEY);
        assert!(overloaded.error.is_none() && !overloaded.text.is_empty());
        assert_eq!(mock::captured_count("/v1/messages", "mock:overloaded") - before, 2, "retried once");
        assert_eq!(collect(&req("mock:ratelimit"), MOCK_KEY).error, Some(ProviderError::RateLimited));
        let refused = collect(&req("mock:refuse"), MOCK_KEY);
        assert!(refused.events.contains(&LlmEvent::Refusal) && refused.done().unwrap().0.as_deref() == Some("refusal") && refused.text.is_empty());
        let mid = collect(&req("tell me something mock:error"), MOCK_KEY);
        assert!(mid.error == Some(ProviderError::Overloaded) && !mid.text.is_empty(), "no retry after text");
        let short = collect(&request("what's the capital of france?", DEFAULT_MODEL, None, 5), MOCK_KEY);
        assert!(short.done().unwrap().0.as_deref() == Some("max_tokens") && short.text.len() < mock::reply_text("what's the capital of france?", None).len());
        match collect(&request("hi", "claude-nope-1", None, 1024), MOCK_KEY).error {
            Some(ProviderError::BadRequest(m)) => assert!(m.contains("claude-nope-1")),
            other => panic!("{other:?}"),
        }
    }

    #[test]
    fn mock_cancellation() {
        // Cancel while the mock is still "thinking".
        let cancel = std::sync::Arc::new(AtomicBool::new(false));
        let start = Instant::now();
        let c = cancel.clone();
        let consumer = std::thread::spawn(move || {
            let mut text = String::new();
            let r = stream_with(&req("mock:slow hello"), MOCK_KEY, true, &c, &mut |e| {
                if let LlmEvent::Text(t) = e {
                    text += &t;
                }
            });
            (r, text)
        });
        std::thread::sleep(Duration::from_millis(300));
        cancel.store(true, Ordering::SeqCst);
        let (result, text) = consumer.join().unwrap();
        assert!(result == Err(ProviderError::Cancelled) && text.is_empty() && start.elapsed() < Duration::from_millis(900));

        // Stopping after the first piece doesn't hang.
        let start = Instant::now();
        let stop = AtomicBool::new(false);
        let mut first = String::new();
        let _ = stream_with(&req("what's the capital of france?"), MOCK_KEY, true, &stop, &mut |e| {
            if let LlmEvent::Text(t) = e {
                first = t;
                stop.store(true, Ordering::SeqCst);
            }
        });
        assert!(!first.is_empty() && start.elapsed() < Duration::from_millis(1500));
    }

    #[test]
    fn mock_validate() {
        assert_eq!(validate_with("sk-ant-mock", true), KeyCheck::Valid);
        assert_eq!(validate_with("bad-key", true), KeyCheck::Invalid("Anthropic rejected that key.".into()));
    }

    /// The exact request JSON per model (the mock also enforces the API's rules).
    #[test]
    fn request_shapes() {
        for config in &TABLE {
            let id = config.model.id;
            let r = request("hello", id, Some(png(64, 40)), 1024);
            let (body, betas) = body(&r, true);
            let run = collect(&r, MOCK_KEY);
            assert!(run.error.is_none(), "{id}: {:?}", run.error);
            let thinking = &body["thinking"];
            let beta = betas.join(",");
            match id {
                "claude-haiku-5-5" => assert!(thinking == &json!({"type": "disabled"}) && body.get("fallbacks").is_none() && beta.is_empty()),
                "claude-sonnet-5-5" => {
                    assert!(thinking == &json!({"type": "between_tools"}) && body["fallbacks"] == "default" && beta == FALLBACK_BETA)
                }
                _ => assert!(body.get("thinking").is_none() && body["fallbacks"] == "default" && beta == FALLBACK_BETA),
            }
            let messages = body["messages"].as_array().unwrap();
            let image = messages.last().unwrap()["content"].as_array().unwrap().iter().find(|b| b["type"] == "image").unwrap();
            assert!(body["output_config"]["effort"] == "low" && body["stream"] == true && body["max_tokens"] == 1024);
            assert!(body.get("temperature").is_none() && body["system"][0]["cache_control"]["type"] == "ephemeral");
            assert!(messages.len() == 3 && messages[2]["role"] == "user");
            assert!(image["source"]["type"] == "base64" && image["source"]["media_type"] == "image/png");
            let req = super::request(&r, MOCK_KEY);
            assert!(req.header("anthropic-version") == Some("2023-06-01") && req.header("x-api-key") == Some("mock-key"));
            assert_eq!(req.header("content-type"), Some("application/json"));
        }
    }

    /// The URL, headers and TLS reach the real API (free: an invalid key). `cargo test -- --ignored`.
    #[test]
    #[ignore = "network"]
    fn real_api_rejects_an_invalid_key() {
        assert_eq!(validate("sk-ant-invalid-selftest"), KeyCheck::Invalid("Anthropic rejected that key.".into()));
        let r = stream(&req("hi"), Some("sk-ant-invalid-selftest"), &AtomicBool::new(false), &mut |_| {});
        assert_eq!(r, Err(ProviderError::Unauthorized));
    }

    #[test]
    fn tool_choice_and_deferred_tools() {
        let tool = |name: &str| super::super::ToolDef {
            server_id: "s".into(),
            server_name: "S".into(),
            name: name.into(),
            qualified_name: name.into(),
            description: "d".into(),
            input_schema: json!({"type": "object"}),
            read_only: true,
        };
        let mut r = req("hi");
        r.tools = vec![tool("web__search"), tool("other__x")];
        r.force_tool_name = Some("web__search".into());
        r.deferred_tools.insert("other__x".into());
        let (b, _) = body(&r, true);
        assert_eq!(b["tool_choice"], json!({"type": "tool", "name": "web__search"}));
        assert_eq!(b["tools"][1]["defer_loading"], true);
        assert_eq!(b["tools"][2]["type"], "tool_search_tool_bm25_20251119");
        r.model = "claude-sonnet-5-5".into(); // thinking between tools: forcing is a 400
        assert!(body(&r, true).0.get("tool_choice").is_none());
    }
}
