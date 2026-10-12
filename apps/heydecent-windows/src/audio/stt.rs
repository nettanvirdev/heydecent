//! Speech to text (port of the ears providers): Windows' own dictation recognizer by default (live
//! partials), Whisper on Groq with a key (the clip is uploaded at key release), and Groq's mock for
//! "Demo responses" (Windows' recognizer behind Groq's behaviour: no partials, same filters).

use super::capture::{self, Capture};
use super::{AudioEvent, KeyCheck, ProviderError, Sink, http, winspeech};
use std::fmt::Write as _;
use std::sync::{Arc, Mutex};
use std::thread::JoinHandle;
use std::time::Duration;

pub const GROQ_ID: &str = "groq";
pub const GROQ_MODEL: &str = "whisper-large-v3-turbo";
const GROQ_ORIGIN: &str = "https://api.groq.com";
const GROQ_ENDPOINT: &str = "https://api.groq.com/openai/v1/audio/transcriptions";
/// Under this much audio there's nothing to send (a tap, not a question): 0.3 s.
const SHORTEST_CLIP: usize = capture::STT_RATE as usize * 3 / 10;

/// Which ears listen, resolved from the settings and keys (see [`choose_ears`]).
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Ears {
    /// Windows.Media.SpeechRecognition dictation (the default).
    Windows,
    Groq { key: String },
    /// Groq picked with mocks forced.
    MockGroq,
}

/// `ProviderSettings.ears`: Groq without a key falls back to Windows' recognizer (unless mocks are
/// forced, then Groq's mock answers).
pub fn choose_ears(groq_picked: bool, groq_key: Option<&str>, force_mock: bool) -> Ears {
    match groq_key.map(str::trim).filter(|k| !k.is_empty()) {
        _ if !groq_picked => Ears::Windows,
        _ if force_mock => Ears::MockGroq,
        Some(key) => Ears::Groq { key: key.to_owned() },
        None => Ears::Windows,
    }
}

/// Warms the recognizer in the background (call at launch; the first run compiles the grammar).
pub fn prepare(ears: &Ears) {
    if !matches!(ears, Ears::Groq { .. }) {
        std::thread::spawn(|| {
            if let Err(e) = winspeech::prepare() {
                eprintln!("ears: {}", e.user_message());
            }
        });
    }
}

/// A listening session, from the talk keys going down to coming up.
pub struct Listening {
    ears: Ears,
    /// The clip so far, for Groq (None once finished).
    clip: Arc<Mutex<Option<Vec<i16>>>>,
    prompt: Option<String>,
    windows: Option<JoinHandle<Option<winspeech::Session>>>,
    sink: Sink,
}

/// Starts listening. `capture` should already be started (or start right after); for Groq its audio
/// is collected from now on. Returns at once: Windows' recognizer starts on a thread of its own.
/// `vocabulary` biases spelling (names, jargon) where the provider supports it (Groq).
pub fn listen(ears: &Ears, vocabulary: &[String], capture: &Capture, sink: Sink) -> Listening {
    let clip = Arc::new(Mutex::new(Some(Vec::with_capacity(capture::STT_RATE as usize * 10))));
    if matches!(ears, Ears::Windows) {
        capture.set_consumer(None);
    } else {
        let into = Arc::clone(&clip);
        capture.set_consumer(Some(Box::new(move |pcm: &[i16]| {
            if let Some(clip) = lock(&into).as_mut() {
                clip.extend_from_slice(pcm);
            }
        })));
    }
    let windows = (!matches!(ears, Ears::Groq { .. })).then(|| {
        let partials = matches!(ears, Ears::Windows);
        let sink = Arc::clone(&sink);
        std::thread::spawn(move || {
            let on_update = {
                let sink = Arc::clone(&sink);
                move |text: String| {
                    if partials {
                        sink(AudioEvent::Partial(text));
                    }
                }
            };
            match winspeech::start(on_update) {
                Ok(s) => Some(s),
                Err(e) => {
                    sink(AudioEvent::Error(e.user_message()));
                    None
                }
            }
        })
    });
    Listening { ears: ears.clone(), clip, prompt: whisper_prompt(vocabulary), windows, sink }
}

impl Listening {
    /// Stops listening and returns the final transcript ("" if nothing was caught). Blocks for the
    /// recognizer to finalize or the upload to come back: call off the UI thread.
    pub fn finish(mut self) -> String {
        let clip = lock(&self.clip).take().unwrap_or_default();
        let session = self.windows.take().and_then(|h| h.join().ok().flatten());
        match &self.ears {
            Ears::Windows => session.map(winspeech::Session::finish).unwrap_or_default().trim().to_owned(),
            Ears::MockGroq if clip.len() <= SHORTEST_CLIP => {
                if let Some(s) = session {
                    s.cancel();
                }
                String::new()
            }
            Ears::MockGroq => drop_hallucination(session.map(winspeech::Session::finish).unwrap_or_default().trim()),
            Ears::Groq { .. } if clip.len() <= SHORTEST_CLIP => String::new(),
            Ears::Groq { key } => match transcribe(&capture::wav(&clip, capture::STT_RATE), key, GROQ_MODEL, self.prompt.as_deref()) {
                Ok(text) => drop_hallucination(&text),
                Err(e) => {
                    eprintln!("ears: groq failed: {e:?}");
                    String::new()
                }
            },
        }
    }

    /// Like [`Listening::finish`] on a thread of its own; the transcript arrives as [`AudioEvent::Final`].
    pub fn finish_in_background(self) {
        std::thread::spawn(move || {
            let sink = Arc::clone(&self.sink);
            let text = self.finish();
            sink(AudioEvent::Final(text));
        });
    }

    /// Stops at once, dropping what was heard.
    pub fn cancel(mut self) {
        lock(&self.clip).take();
        if let Some(h) = self.windows.take() {
            std::thread::spawn(move || {
                if let Some(s) = h.join().ok().flatten() {
                    s.cancel();
                }
            });
        }
    }
}

fn lock<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(std::sync::PoisonError::into_inner)
}

/// Whisper's prompt biases spelling of names and jargon.
fn whisper_prompt(vocabulary: &[String]) -> Option<String> {
    let words: Vec<&str> = vocabulary.iter().map(|w| w.trim()).filter(|w| !w.is_empty()).collect();
    (!words.is_empty()).then(|| words.join(", ") + ".")
}

/// Whisper sometimes "hears" stock phrases in silence.
pub fn drop_hallucination(text: &str) -> String {
    let t = text.trim_matches(|c: char| !c.is_alphanumeric()).to_lowercase();
    const STOCK: [&str; 6] =
        ["thank you", "thanks for watching", "thank you for watching", "you", "bye", "subtitles by the amara.org community"];
    if STOCK.contains(&t.as_str()) { String::new() } else { text.to_owned() }
}

/// A multipart/form-data body: the text fields, then `wav` as the file.
fn multipart(boundary: &str, fields: &[(&str, &str)], wav: &[u8]) -> Vec<u8> {
    let mut head = String::new();
    for (name, value) in fields {
        let _ = write!(head, "--{boundary}\r\nContent-Disposition: form-data; name=\"{name}\"\r\n\r\n{value}\r\n");
    }
    let _ = write!(
        head,
        "--{boundary}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"\r\nContent-Type: audio/wav\r\n\r\n"
    );
    let mut body = head.into_bytes();
    body.extend_from_slice(wav);
    body.extend_from_slice(format!("\r\n--{boundary}--\r\n").as_bytes());
    body
}

fn groq_error_message(body: &[u8]) -> Option<String> {
    let v: serde_json::Value = serde_json::from_slice(body).ok()?;
    v.get("error")?.get("message")?.as_str().map(str::to_owned)
}

/// Uploads a 16 kHz mono WAV and returns the text. One retry if busy or the connection dropped.
pub fn transcribe(wav: &[u8], key: &str, model: &str, prompt: Option<&str>) -> Result<String, ProviderError> {
    let nanos = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap_or_default().as_nanos();
    let boundary = format!("hd-{nanos:x}");
    let mut fields = vec![("model", model), ("language", "en"), ("response_format", "json"), ("temperature", "0")];
    if let Some(p) = prompt.filter(|p| !p.is_empty()) {
        fields.push(("prompt", p));
    }
    let body = multipart(&boundary, &fields, wav);
    for attempt in 0..2 {
        let sent = http()
            .post(GROQ_ENDPOINT)
            .config()
            .timeout_global(Some(Duration::from_secs(20)))
            .build()
            .header("authorization", &format!("Bearer {key}"))
            .header("content-type", &format!("multipart/form-data; boundary={boundary}"))
            .send(&body[..]);
        let mut response = match sent {
            Ok(r) => r,
            Err(e) => {
                let e = super::net_error(&e);
                if attempt == 0 {
                    continue;
                }
                return Err(e);
            }
        };
        let status = response.status().as_u16();
        let data = response.body_mut().read_to_vec().unwrap_or_default();
        if status != 200 {
            let e = ProviderError::from_status(status, &groq_error_message(&data).unwrap_or_else(|| format!("HTTP {status}")));
            if attempt == 0 && e.is_retryable() {
                std::thread::sleep(Duration::from_millis(300));
                continue;
            }
            return Err(e);
        }
        let json: serde_json::Value = serde_json::from_slice(&data).unwrap_or_default();
        return Ok(json.get("text").and_then(serde_json::Value::as_str).unwrap_or_default().trim().to_owned());
    }
    Err(ProviderError::Network("no response".into()))
}

/// Checks a key with a free call (`GET /openai/v1/models`).
pub fn groq_validate(key: &str) -> KeyCheck {
    let sent = http()
        .get(format!("{GROQ_ORIGIN}/openai/v1/models"))
        .config()
        .timeout_global(Some(Duration::from_secs(15)))
        .build()
        .header("authorization", &format!("Bearer {key}"))
        .call();
    let Ok(mut response) = sent else {
        return KeyCheck::Unreachable("Couldn't reach Groq. Check your internet connection.".into());
    };
    let data = response.body_mut().read_to_vec().unwrap_or_default();
    match response.status().as_u16() {
        200 => KeyCheck::Valid,
        401 => KeyCheck::Invalid("Groq rejected that key.".into()),
        403 => KeyCheck::ValidRestricted("Limited key".into()),
        429 | 500..=599 => KeyCheck::Unreachable("Groq is busy right now. Try again in a moment.".into()),
        _ => KeyCheck::Invalid(groq_error_message(&data).unwrap_or_else(|| "Groq didn't accept that key.".into())),
    }
}

/// Opens the TLS connection ahead of the upload (call as the talk keys go down).
pub fn groq_preconnect() {
    super::warm(GROQ_ORIGIN);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hallucinations_are_dropped() {
        for stock in ["Thank you.", " you", "Bye!", "Thanks for watching!", "Subtitles by the Amara.org community", "thank you for watching"] {
            assert_eq!(drop_hallucination(stock), "", "{stock}");
        }
        for real in ["Thank you for the files.", "you there?", "What's on my screen?"] {
            assert_eq!(drop_hallucination(real), real);
        }
    }

    #[test]
    fn vocabulary_becomes_a_prompt() {
        assert_eq!(whisper_prompt(&["HeyDecent".into(), "  ".into(), " Tanvir ".into()]), Some("HeyDecent, Tanvir.".into()));
        assert_eq!(whisper_prompt(&[]), None);
    }

    #[test]
    fn multipart_shape() {
        let body = String::from_utf8(multipart("b", &[("model", GROQ_MODEL), ("language", "en")], b"RIFF")).unwrap();
        assert!(body.starts_with("--b\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\nwhisper-large-v3-turbo\r\n"));
        assert!(body.contains("name=\"language\"\r\n\r\nen\r\n"));
        assert!(body.ends_with("filename=\"speech.wav\"\r\nContent-Type: audio/wav\r\n\r\nRIFF\r\n--b--\r\n"));
    }

    #[test]
    fn ears_fall_back_like_the_mac() {
        assert_eq!(choose_ears(false, Some("gsk"), false), Ears::Windows);
        assert_eq!(choose_ears(true, Some("gsk"), false), Ears::Groq { key: "gsk".into() });
        assert_eq!(choose_ears(true, None, false), Ears::Windows);
        assert_eq!(choose_ears(true, None, true), Ears::MockGroq);
        assert_eq!(choose_ears(true, Some("gsk"), true), Ears::MockGroq);
    }

    #[test]
    fn a_tap_sends_nothing() {
        let sink = super::super::sink(|_| {});
        let capture = Capture::new(Arc::clone(&sink));
        let l = listen(&Ears::Groq { key: "gsk_never_sent".into() }, &[], &capture, sink);
        lock(&l.clip).as_mut().unwrap().extend([0i16; 1_000]);
        let t = std::time::Instant::now();
        assert_eq!(l.finish(), "");
        assert!(t.elapsed() < Duration::from_millis(50));
    }
}
