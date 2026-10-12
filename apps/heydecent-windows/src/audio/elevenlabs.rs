//! ElevenLabs text to speech, streamed with character timestamps as raw 24 kHz PCM (port of
//! `ElevenLabsProvider`). Blocking: call from a worker thread. Each piece of audio is handed on the
//! moment it's decoded, so playback starts with the first chunk.

use super::{KeyCheck, ProviderError, http};
use base64::Engine as _;
use serde_json::{Value, json};
use std::collections::HashMap;
use std::io::Read as _;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::Duration;

pub const PROVIDER_ID: &str = "elevenlabs";
pub const SAMPLE_RATE: u32 = 24_000;
/// ElevenLabs accepts voice_settings.speed in 0.7…1.2 (the app's range is 0.5…1.5, so it's clamped).
pub const SPEED_RANGE: (f64, f64) = (0.7, 1.2);
pub const DEFAULT_MODEL: &str = "eleven_v4_turbo";
pub const DEFAULT_VOICE: &str = "yj30vwTGJxSHezdAGsv9";
const ORIGIN: &str = "https://api.elevenlabs.io";

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TtsModel {
    pub id: &'static str,
    pub name: &'static str,
    pub detail: &'static str,
}

/// v4 Turbo measured as fast as Flash (≈250 ms to first sound, warm) and sounds more natural.
pub const MODELS: [TtsModel; 3] = [
    TtsModel { id: "eleven_v4_turbo", name: "v4 Turbo", detail: "Most natural. Fast." },
    TtsModel { id: "eleven_flash_v2", name: "Flash v2", detail: "English only. Fast." },
    TtsModel { id: "eleven_flash_v2_5", name: "Flash v2.5", detail: "32 languages. Fast." },
];

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TtsVoice {
    pub id: String,
    pub name: String,
    /// e.g. "Female".
    pub detail: String,
}

/// The team's voices (paid plan, so any voice works). More can be added by ID in Settings → Voice.
pub fn built_in_voices() -> Vec<TtsVoice> {
    [
        ("yj30vwTGJxSHezdAGsv9", "Jessa", "Female"),
        ("WtA85syCrJwasGeHGH2p", "Ember", "Female"),
        ("tQ4MEZFJOzsahSEEZtHK", "Ivana", "Female"),
        ("cjVigY5qzO86Huf0OWal", "Eric", "Male"),
        ("bIHbv24MWmeRgasZH58o", "Will", "Male"),
    ]
    .into_iter()
    .map(|(id, name, detail)| TtsVoice { id: id.into(), name: name.into(), detail: detail.into() })
    .collect()
}

/// Start/end time (s) of one character of the spoken text, from the start of its utterance.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct CharTiming {
    pub ch: char,
    pub start: f64,
    pub end: f64,
}

/// A piece of synthesized speech: mono 16-bit PCM plus the timings of the characters it covers.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct TtsChunk {
    pub pcm: Vec<i16>,
    pub rate: u32,
    pub timings: Vec<CharTiming>,
}

/// Speed as sent: clamped to [`SPEED_RANGE`], rounded to 2 decimals, 1 if not a number.
pub fn clamp_speed(speed: f64) -> f64 {
    let s = if speed.is_finite() { speed } else { 1.0 };
    (s.clamp(SPEED_RANGE.0, SPEED_RANGE.1) * 100.0).round() / 100.0
}

pub fn stream_url(voice_id: &str) -> String {
    let voice: String = voice_id
        .bytes()
        .map(|b| if b.is_ascii_alphanumeric() || b"-._~".contains(&b) { (b as char).to_string() } else { format!("%{b:02X}") })
        .collect();
    format!("{ORIGIN}/v1/text-to-speech/{voice}/stream/with-timestamps?output_format=pcm_{SAMPLE_RATE}")
}

pub fn request_body(text: &str, model_id: &str, speed: f64) -> Value {
    json!({
        "text": text,
        "model_id": model_id,
        "voice_settings": { "stability": 0.5, "similarity_boost": 0.75, "speed": clamp_speed(speed) },
    })
}

/// Synthesizes one sentence, calling `emit` with each decoded chunk. Retries once (400 ms later) if the
/// service was busy or the connection dropped before any audio. Returns `Cancelled` once `cancel` is
/// raised.
pub fn synthesize(
    text: &str,
    voice_id: &str,
    model_id: &str,
    speed: f64,
    key: &str,
    cancel: &AtomicBool,
    mut emit: impl FnMut(TtsChunk),
) -> Result<(), ProviderError> {
    let url = stream_url(voice_id);
    let body = request_body(text, model_id, speed).to_string();
    let mut yielded = false;
    for attempt in 0..2 {
        let result = run_once(&url, &body, key, cancel, &mut |c| {
            yielded = true;
            emit(c);
        });
        match result {
            Err(e) if attempt == 0 && !yielded && e.is_retryable() && !cancel.load(Ordering::SeqCst) => {
                std::thread::sleep(Duration::from_millis(400));
                if cancel.load(Ordering::SeqCst) {
                    return Err(ProviderError::Cancelled);
                }
            }
            other => return if cancel.load(Ordering::SeqCst) { Err(ProviderError::Cancelled) } else { other },
        }
    }
    Err(ProviderError::Network("no response".into()))
}

fn run_once(url: &str, body: &str, key: &str, cancel: &AtomicBool, emit: &mut dyn FnMut(TtsChunk)) -> Result<(), ProviderError> {
    let request = http()
        .post(url)
        .config()
        .timeout_global(None)
        .timeout_recv_response(Some(Duration::from_secs(30)))
        .timeout_recv_body(Some(Duration::from_secs(180)))
        .build()
        .header("xi-api-key", key)
        .header("content-type", "application/json")
        .header("accept", "application/json");
    let mut response = request.send(body).map_err(|e| super::net_error(&e))?;
    let status = response.status().as_u16();
    if status != 200 {
        let body = response.body_mut().with_config().limit(64 * 1024).read_to_vec().unwrap_or_default();
        return Err(api_error(status, &body));
    }
    let mut reader = response.body_mut().as_reader();
    let mut splitter = JsonSplitter::default();
    let mut decoder = ChunkDecoder::new(SAMPLE_RATE);
    let mut buf = [0u8; 8192];
    loop {
        if cancel.load(Ordering::SeqCst) {
            return Err(ProviderError::Cancelled);
        }
        let n = reader.read(&mut buf).map_err(|e| ProviderError::Network(e.to_string()))?;
        if n == 0 {
            break;
        }
        for &byte in &buf[..n] {
            let Some(object) = splitter.push(byte) else { continue };
            let Ok(json) = serde_json::from_slice::<Value>(&object) else { continue };
            if json.get("detail").is_some() {
                return Err(api_error(500, &object));
            }
            if let Some(chunk) = decoder.decode(&json) {
                emit(chunk);
            }
        }
    }
    if splitter.has_partial_object() {
        return Err(ProviderError::Network("The audio stream was cut off.".into()));
    }
    Ok(())
}

/// Splits a byte stream of JSON objects into one buffer per top-level object, whether they're
/// newline-delimited, back to back, separated by blank keep-alive lines or wrapped in an array.
/// Braces inside strings are ignored.
#[derive(Default)]
pub struct JsonSplitter {
    buffer: Vec<u8>,
    depth: usize,
    in_string: bool,
    escaped: bool,
}

impl JsonSplitter {
    pub fn push(&mut self, byte: u8) -> Option<Vec<u8>> {
        if self.depth == 0 {
            if byte != b'{' {
                return None; // between objects: whitespace, commas, brackets
            }
            self.depth = 1;
            self.buffer.clear();
            self.buffer.push(byte);
            return None;
        }
        self.buffer.push(byte);
        if self.in_string {
            if self.escaped {
                self.escaped = false;
            } else if byte == b'\\' {
                self.escaped = true;
            } else if byte == b'"' {
                self.in_string = false;
            }
            return None;
        }
        match byte {
            b'"' => self.in_string = true,
            b'{' | b'[' => self.depth += 1,
            b'}' | b']' => {
                self.depth -= 1;
                if self.depth == 0 {
                    return Some(std::mem::take(&mut self.buffer));
                }
            }
            _ => {}
        }
        None
    }

    /// The stream ended in the middle of an object.
    pub fn has_partial_object(&self) -> bool {
        self.depth > 0
    }
}

/// Turns the API's JSON chunks into PCM + utterance-relative timings.
/// - Audio: base64 → s16le mono; a trailing odd byte is carried into the next chunk.
/// - Timings: normally measured from the start of the utterance; if a chunk's times restart near zero
///   instead, they're taken as relative to that chunk and offset by the audio already received.
///   Output timings are always monotonic.
pub struct ChunkDecoder {
    rate: u32,
    leftover: Option<u8>,
    samples_so_far: usize,
    last_start: f64,
    last_end: f64,
    saw_alignment: bool,
    /// None until the second aligned chunk tells which way the API counts.
    relative: Option<bool>,
}

impl ChunkDecoder {
    pub fn new(rate: u32) -> Self {
        Self { rate, leftover: None, samples_so_far: 0, last_start: 0.0, last_end: 0.0, saw_alignment: false, relative: None }
    }

    pub fn decode(&mut self, json: &Value) -> Option<TtsChunk> {
        let mut bytes: Vec<u8> = self.leftover.take().into_iter().collect();
        if let Some(b64) = json.get("audio_base64").and_then(Value::as_str) {
            let clean: String = b64.chars().filter(|c| !c.is_whitespace()).collect();
            if let Ok(audio) = base64::engine::general_purpose::STANDARD.decode(clean) {
                bytes.extend(audio);
            }
        }
        if bytes.len() % 2 == 1 {
            self.leftover = bytes.pop();
        }
        #[allow(clippy::cast_precision_loss)]
        let chunk_start = self.samples_so_far as f64 / f64::from(self.rate);
        let pcm: Vec<i16> = bytes.chunks_exact(2).map(|p| i16::from_le_bytes([p[0], p[1]])).collect();
        self.samples_so_far += pcm.len();

        let mut timings = Vec::new();
        let alignment = json
            .get("alignment")
            .filter(|a| a.is_object())
            .or_else(|| json.get("normalized_alignment").filter(|a| a.is_object()));
        if let Some(a) = alignment {
            let chars: Vec<&str> = list(a, "characters").iter().filter_map(Value::as_str).collect();
            let starts: Vec<f64> = list(a, "character_start_times_seconds").iter().filter_map(Value::as_f64).collect();
            let ends: Vec<f64> = list(a, "character_end_times_seconds").iter().filter_map(Value::as_f64).collect();
            let n = chars.len().min(starts.len()).min(ends.len());
            if n > 0 {
                if self.saw_alignment && self.relative.is_none() {
                    self.relative = Some(starts[0] + 0.05 < self.last_end);
                }
                let offset = if self.relative == Some(true) { chunk_start } else { 0.0 };
                for i in 0..n {
                    let start = (starts[i] + offset).max(self.last_start);
                    let end = (ends[i] + offset).max(start);
                    self.last_start = start;
                    self.last_end = self.last_end.max(end);
                    timings.push(CharTiming { ch: chars[i].chars().next().unwrap_or(' '), start, end });
                }
                self.saw_alignment = true;
            }
        }
        if pcm.is_empty() && timings.is_empty() {
            return None;
        }
        Some(TtsChunk { pcm, rate: self.rate, timings })
    }
}

fn list<'a>(v: &'a Value, key: &str) -> &'a [Value] {
    v.get(key).and_then(Value::as_array).map_or(&[], Vec::as_slice)
}

// ---- errors ----

#[derive(Debug, PartialEq, Eq)]
pub struct Detail {
    pub code: String,
    pub kind: String,
    pub message: String,
}

/// ElevenLabs errors look like `{"detail":{"status":…,"code":…,"type":…,"message":…}}`,
/// `{"detail":"…"}` or (422) `{"detail":[{"loc":…,"msg":…}]}`.
pub fn detail(body: &[u8]) -> Detail {
    let raw = serde_json::from_slice::<Value>(body).ok().and_then(|v| v.get("detail").cloned());
    let s = |v: &Value, k: &str| v.get(k).and_then(Value::as_str).unwrap_or_default().to_string();
    match raw {
        Some(d @ Value::Object(_)) => {
            // `status` is the specific reason (e.g. missing_permissions); `code` is sometimes broader.
            let status = s(&d, "status");
            Detail {
                code: if status.is_empty() { s(&d, "code") } else { status },
                kind: s(&d, "type"),
                message: d.get("message").and_then(Value::as_str).unwrap_or("ElevenLabs error").into(),
            }
        }
        Some(Value::String(m)) => Detail { code: String::new(), kind: String::new(), message: m },
        Some(Value::Array(list)) if !list.is_empty() => Detail {
            code: "validation_error".into(),
            kind: String::new(),
            message: list[0].get("msg").and_then(Value::as_str).unwrap_or("Invalid request").into(),
        },
        _ => Detail {
            code: String::new(),
            kind: String::new(),
            message: String::from_utf8_lossy(&body[..body.len().min(300)]).into_owned(),
        },
    }
}

/// Badly formed or unknown keys come back as 400 `authentication_error` / `invalid_api_key`, not 401.
pub fn api_error(status: u16, body: &[u8]) -> ProviderError {
    let d = detail(body);
    if d.code.contains("invalid_api_key") || (d.kind == "authentication_error" && d.code != "missing_permissions") {
        return ProviderError::Unauthorized;
    }
    match d.code.as_str() {
        "missing_permissions" => ProviderError::Forbidden,
        "quota_exceeded" => ProviderError::Unavailable(
            "you're out of ElevenLabs credits for now. top up, or switch to the built-in voice in Settings".into(),
        ),
        "detected_unusual_activity" => ProviderError::Unavailable(
            "ElevenLabs turned off free-tier speech for this account. upgrade it, or switch to the built-in voice in Settings".into(),
        ),
        "voice_not_found" => ProviderError::BadRequest("that ElevenLabs voice isn't available. pick another in Settings".into()),
        "too_many_concurrent_requests" | "rate_limit_exceeded" => ProviderError::RateLimited,
        "system_busy" => ProviderError::Overloaded,
        _ => ProviderError::from_status(status, &d.message),
    }
}

// ---- key check, voice lookup, preconnect ----

/// Checks a key with `GET /v1/user`. A key scoped to text to speech can't read it but can still speak.
pub fn validate(key: &str) -> KeyCheck {
    let sent = http()
        .get(format!("{ORIGIN}/v1/user"))
        .config()
        .timeout_global(Some(Duration::from_secs(15)))
        .build()
        .header("xi-api-key", key)
        .call();
    let Ok(mut response) = sent else {
        return KeyCheck::Unreachable("Couldn't reach ElevenLabs. Check your internet connection.".into());
    };
    let status = response.status().as_u16();
    if status == 200 {
        return KeyCheck::Valid;
    }
    let body = response.body_mut().read_to_vec().unwrap_or_default();
    match api_error(status, &body) {
        ProviderError::Unauthorized => KeyCheck::Invalid("ElevenLabs rejected that key.".into()),
        ProviderError::Forbidden => KeyCheck::ValidRestricted("Text to speech only".into()),
        ProviderError::RateLimited | ProviderError::Overloaded | ProviderError::Server(..) => {
            KeyCheck::Unreachable("ElevenLabs is busy right now. Try again in a moment.".into())
        }
        ProviderError::Unavailable(m) => KeyCheck::Invalid(m),
        _ => KeyCheck::Invalid(detail(&body).message),
    }
}

/// Looks up a voice by ID (name and a short description), or None if the key can't see it.
pub fn lookup_voice(id: &str, key: &str) -> Option<TtsVoice> {
    let id = id.trim();
    if id.is_empty() || !id.chars().all(|c| c.is_ascii_alphanumeric()) {
        return None;
    }
    let mut response = http()
        .get(format!("{ORIGIN}/v1/voices/{id}"))
        .config()
        .timeout_global(Some(Duration::from_secs(10)))
        .build()
        .header("xi-api-key", key)
        .call()
        .ok()?;
    if response.status().as_u16() != 200 {
        return None;
    }
    let json: Value = serde_json::from_slice(&response.body_mut().read_to_vec().ok()?).ok()?;
    let raw = json.get("name")?.as_str()?;
    let name = raw.split(" - ").next().unwrap_or(raw).trim();
    let labels = json.get("labels");
    let detail = ["gender", "accent", "descriptive"]
        .iter()
        .filter_map(|k| labels?.get(k)?.as_str())
        .map(|s| capitalized(&s.replace('_', " ")))
        .collect::<Vec<_>>()
        .join(", ");
    Some(TtsVoice {
        id: id.into(),
        name: if name.is_empty() { raw.into() } else { name.into() },
        detail: if detail.is_empty() { "Custom".into() } else { detail },
    })
}

/// Swift's `.capitalized`: every word's first letter upper, the rest lower.
fn capitalized(s: &str) -> String {
    s.split(' ')
        .map(|w| {
            let mut c = w.chars();
            c.next().map(|f| f.to_uppercase().chain(c.flat_map(char::to_lowercase)).collect()).unwrap_or_default()
        })
        .collect::<Vec<String>>()
        .join(" ")
}

/// Opens the TLS connection ahead of the first sentence (call as the talk keys go down).
pub fn preconnect() {
    super::warm(ORIGIN);
}

// ---- voices that failed for an account reason ----
//
// Remembered by a fingerprint of the key (never the key itself) in %APPDATA%\HeyDecent\voice.broken
// (the Mac's `voice.broken` default), so the app stops asking until the key changes.

static BROKEN: Mutex<Option<HashMap<String, String>>> = Mutex::new(None);

fn with_broken<R>(f: impl FnOnce(&mut HashMap<String, String>) -> R) -> R {
    let mut guard = BROKEN.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
    let map = guard.get_or_insert_with(|| {
        super::app_file("voice.broken")
            .and_then(|p| std::fs::read(p).ok())
            .and_then(|b| serde_json::from_slice(&b).ok())
            .unwrap_or_default()
    });
    f(map)
}

fn save_broken(map: &HashMap<String, String>) {
    if let Some(path) = super::app_file("voice.broken") {
        if let Some(dir) = path.parent() {
            std::fs::create_dir_all(dir).ok();
        }
        std::fs::write(path, serde_json::to_vec(map).unwrap_or_default()).ok();
    }
}

/// First 8 bytes of SHA-256("provider:key"), hex (the Mac's fingerprint).
#[allow(unsafe_code)]
pub fn fingerprint(provider: &str, key: &str) -> String {
    use windows_sys::Win32::Security::Cryptography::{BCRYPT_SHA256_ALG_HANDLE, BCryptHash};
    let input = format!("{provider}:{key}");
    let mut digest = [0u8; 32];
    // SAFETY: one-shot hash over valid buffers with their exact lengths.
    unsafe {
        BCryptHash(BCRYPT_SHA256_ALG_HANDLE, std::ptr::null(), 0, input.as_ptr(), u32::try_from(input.len()).unwrap_or(0), digest.as_mut_ptr(), 32);
    }
    digest[..8].iter().map(|b| format!("{b:02x}")).collect()
}

/// Why this provider's voice is off for `key`, if it is (show it in Settings at launch).
pub fn broken_message(provider: &str, key: &str) -> Option<String> {
    let fp = fingerprint(provider, key);
    with_broken(|m| m.get(&fp).cloned())
}

/// Remembers an account failure (bad key, no permission, no credits); other errors are passing.
/// Returns the message to show when it was remembered.
pub fn mark_broken(provider: &str, key: &str, error: &ProviderError) -> Option<String> {
    if !matches!(error, ProviderError::Unauthorized | ProviderError::Forbidden | ProviderError::Unavailable(_)) {
        return None;
    }
    let message = error.user_message();
    let fp = fingerprint(provider, key);
    with_broken(|m| {
        m.insert(fp, message.clone());
        save_broken(m);
    });
    eprintln!("voice: {provider} disabled for this key: {message}");
    Some(message)
}

/// Forgets a remembered failure so the next sentence tries the cloud voice again.
pub fn retry_voice(provider: &str, key: &str) {
    let fp = fingerprint(provider, key);
    with_broken(|m| {
        if m.remove(&fp).is_some() {
            save_broken(m);
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn speed_is_clamped_and_rounded() {
        assert_eq!(clamp_speed(1.5), 1.2);
        assert_eq!(clamp_speed(0.5), 0.7);
        assert_eq!(clamp_speed(1.0), 1.0);
        assert_eq!(clamp_speed(1.123), 1.12);
        assert_eq!(clamp_speed(f64::NAN), 1.0);
        let body = request_body("Hi.", DEFAULT_MODEL, 1.5);
        assert_eq!(body["voice_settings"]["speed"], 1.2);
        assert_eq!(body["voice_settings"]["stability"], 0.5);
        assert_eq!(body["voice_settings"]["similarity_boost"], 0.75);
        assert_eq!(body["model_id"], "eleven_v4_turbo");
    }

    #[test]
    fn url_and_catalog() {
        assert_eq!(
            stream_url("yj30vwTGJxSHezdAGsv9"),
            "https://api.elevenlabs.io/v1/text-to-speech/yj30vwTGJxSHezdAGsv9/stream/with-timestamps?output_format=pcm_24000"
        );
        assert!(stream_url("a b/c").contains("/a%20b%2Fc/"));
        assert_eq!(built_in_voices().len(), 5);
        assert_eq!(built_in_voices()[0].id, DEFAULT_VOICE);
        assert_eq!(MODELS[0].id, DEFAULT_MODEL);
    }

    #[test]
    fn splits_json_objects_any_way_they_come() {
        let mut s = JsonSplitter::default();
        let stream = b"[{\"a\":\"}{\\\"\"},\n\n{\"b\":[1,{\"c\":2}]}\n{\"d\":1}{\"e\":";
        let out: Vec<Vec<u8>> = stream.iter().filter_map(|&b| s.push(b)).collect();
        assert_eq!(out.len(), 3);
        assert_eq!(out[0], b"{\"a\":\"}{\\\"\"}");
        assert_eq!(out[1], b"{\"b\":[1,{\"c\":2}]}");
        assert!(s.has_partial_object());
    }

    fn chunk(samples: &[i16], extra_byte: bool, chars: &str, starts: &[f64], ends: &[f64]) -> Value {
        let mut bytes: Vec<u8> = samples.iter().flat_map(|s| s.to_le_bytes()).collect();
        if extra_byte {
            bytes.push(0x12);
        }
        let alignment = if chars.is_empty() {
            Value::Null
        } else {
            json!({ "characters": chars.chars().map(String::from).collect::<Vec<_>>(),
                    "character_start_times_seconds": starts, "character_end_times_seconds": ends })
        };
        json!({ "audio_base64": base64::engine::general_purpose::STANDARD.encode(bytes), "alignment": alignment })
    }

    #[test]
    fn decodes_audio_carrying_odd_bytes() {
        let mut d = ChunkDecoder::new(SAMPLE_RATE);
        let a = d.decode(&chunk(&[1, 2], true, "", &[], &[])).unwrap();
        assert_eq!(a.pcm, vec![1, 2]);
        // the carried 0x12 joins the next chunk's first byte
        let b = d.decode(&json!({ "audio_base64": base64::engine::general_purpose::STANDARD.encode([0x34u8, 5, 0]) })).unwrap();
        assert_eq!(b.pcm, vec![i16::from_le_bytes([0x12, 0x34]), 5]);
        assert!(d.decode(&json!({ "alignment": null })).is_none());
    }

    #[test]
    fn absolute_timings_pass_through_monotonic() {
        let mut d = ChunkDecoder::new(10); // 10 Hz: 10 samples = 1 s
        let a = d.decode(&chunk(&[0; 10], false, "Hi", &[0.1, 0.4], &[0.4, 0.8])).unwrap();
        let b = d.decode(&chunk(&[0; 10], false, " yo", &[0.9, 1.0, 0.95], &[1.0, 1.2, 1.4])).unwrap();
        assert_eq!(a.timings.iter().map(|t| t.ch).collect::<String>(), "Hi");
        assert_eq!(b.timings[0].start, 0.9); // cumulative: not offset
        assert_eq!(b.timings[2].start, 1.0); // never goes backwards
        assert!(b.timings.iter().all(|t| t.end >= t.start));
    }

    #[test]
    fn relative_timings_are_offset_by_audio_so_far() {
        let mut d = ChunkDecoder::new(10);
        d.decode(&chunk(&[0; 10], false, "ab", &[0.0, 0.5], &[0.5, 1.0])).unwrap();
        let b = d.decode(&chunk(&[0; 10], false, "cd", &[0.0, 0.5], &[0.5, 1.0])).unwrap();
        assert_eq!(b.timings[0].start, 1.0);
        assert_eq!(b.timings[1].start, 1.5);
        // the normalized alignment is used when the plain one is missing
        let mut d = ChunkDecoder::new(10);
        let c = d
            .decode(&json!({ "alignment": null, "normalized_alignment": {
                "characters": ["x"], "character_start_times_seconds": [0.2], "character_end_times_seconds": [0.3] } }))
            .unwrap();
        assert_eq!(c.timings.len(), 1);
    }

    #[test]
    fn errors_map_like_the_mac() {
        let e = |status, body: &str| api_error(status, body.as_bytes());
        assert_eq!(e(400, r#"{"detail":{"type":"authentication_error","status":"invalid_api_key","message":"API key is invalid."}}"#), ProviderError::Unauthorized);
        assert_eq!(e(401, r#"{"detail":{"type":"authentication_error","status":"needs_authorization"}}"#), ProviderError::Unauthorized);
        assert_eq!(e(401, r#"{"detail":{"type":"authentication_error","status":"missing_permissions"}}"#), ProviderError::Forbidden);
        assert!(matches!(e(401, r#"{"detail":{"status":"quota_exceeded"}}"#), ProviderError::Unavailable(m) if m.contains("credits")));
        assert!(matches!(e(404, r#"{"detail":{"status":"voice_not_found"}}"#), ProviderError::BadRequest(m) if m.contains("voice")));
        assert_eq!(e(429, r#"{"detail":{"status":"too_many_concurrent_requests"}}"#), ProviderError::RateLimited);
        assert_eq!(e(503, r#"{"detail":{"status":"system_busy"}}"#), ProviderError::Overloaded);
        assert_eq!(e(422, r#"{"detail":[{"loc":["body","text"],"msg":"Field required"}]}"#), ProviderError::BadRequest("Field required".into()));
        assert_eq!(e(500, r#"{"detail":"boom"}"#), ProviderError::Server(500, "boom".into()));
        assert_eq!(e(502, "<html>"), ProviderError::Server(502, "<html>".into()));
        assert_eq!(capitalized("american male"), "American Male");
    }

    #[test]
    fn fingerprints_are_short_stable_and_keyless() {
        let a = fingerprint(PROVIDER_ID, "sk_secret");
        assert_eq!(a.len(), 16);
        assert_eq!(a, fingerprint(PROVIDER_ID, "sk_secret"));
        assert_ne!(a, fingerprint(PROVIDER_ID, "sk_other"));
        assert!(!a.contains("secret"));
        assert_ne!(a, "0000000000000000"); // the hash actually ran
        assert!(mark_broken("test-provider", "k", &ProviderError::RateLimited).is_none());
    }
}
