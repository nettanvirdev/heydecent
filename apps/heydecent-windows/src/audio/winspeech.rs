//! Windows' own speech (WinRT `Windows.Media`): the continuous dictation recognizer that's the default
//! ears, and the system voice the mock speaks with. Everything here blocks; call it off the UI thread.

use super::ProviderError;
use super::mock::WordMark;
use std::sync::{Arc, Mutex};
use windows::Foundation::{TimeSpan, TypedEventHandler};
use windows::Globalization::Language;
use windows::Media::Core::SpeechCue;
use windows::Media::SpeechRecognition::{
    ISpeechRecognitionConstraint, SpeechContinuousRecognitionResultGeneratedEventArgs, SpeechContinuousRecognitionSession,
    SpeechRecognitionHypothesisGeneratedEventArgs, SpeechRecognitionResultStatus, SpeechRecognitionScenario,
    SpeechRecognitionTopicConstraint, SpeechRecognizer,
};
use windows::Media::SpeechSynthesis::SpeechSynthesizer;
use windows::Storage::Streams::DataReader;
use windows::core::{HSTRING, Interface, Ref};

/// "The speech privacy policy was not accepted": Settings → Privacy & security → Speech is off.
const SPEECH_PRIVACY_OFF: i32 = 0x8004_5509_u32 as i32;

fn unavailable(e: &windows::core::Error) -> ProviderError {
    if e.code().0 == SPEECH_PRIVACY_OFF {
        ProviderError::Unavailable(
            "turn on Online speech recognition in Settings → Privacy & security → Speech, or add a Groq key for speech to text".into(),
        )
    } else {
        ProviderError::Unavailable(format!("speech recognition isn't available right now ({})", e.message()))
    }
}

// ---- recognition ----

/// A compiled recognizer kept warm for the next session (compiling the dictation grammar takes a few
/// hundred ms; starting a warm one is much quicker).
static SPARE: Mutex<Option<SpeechRecognizer>> = Mutex::new(None);

fn spare() -> std::sync::MutexGuard<'static, Option<SpeechRecognizer>> {
    SPARE.lock().unwrap_or_else(std::sync::PoisonError::into_inner)
}

fn make_recognizer() -> windows::core::Result<SpeechRecognizer> {
    // en-US like the Mac; the system language if that one isn't installed
    let recognizer = Language::CreateLanguage(&HSTRING::from("en-US"))
        .and_then(|l| SpeechRecognizer::Create(&l))
        .or_else(|_| SpeechRecognizer::new())?;
    let dictation = SpeechRecognitionTopicConstraint::Create(SpeechRecognitionScenario::Dictation, &HSTRING::from("dictation"))?;
    recognizer.Constraints()?.Append(&dictation.cast::<ISpeechRecognitionConstraint>()?)?;
    let compiled = recognizer.CompileConstraintsAsync()?.join()?;
    if compiled.Status()? != SpeechRecognitionResultStatus::Success {
        return Err(windows::core::Error::new(windows::core::HRESULT(SPEECH_PRIVACY_OFF), "dictation unavailable"));
    }
    // hands-free dictation can run long: don't stop on a pause
    recognizer.ContinuousRecognitionSession()?.SetAutoStopSilenceTimeout(TimeSpan { Duration: 3_600 * 10_000_000 })?;
    Ok(recognizer)
}

/// Warms the recognizer (call at launch, like the Mac's `prepareEars`). Cheap after the first call.
pub fn prepare() -> Result<(), ProviderError> {
    if spare().is_some() {
        return Ok(());
    }
    let recognizer = make_recognizer().map_err(|e| unavailable(&e))?;
    spare().get_or_insert(recognizer);
    Ok(())
}

#[derive(Default)]
struct Transcript {
    finals: Vec<String>,
    hypothesis: String,
}

impl Transcript {
    fn text(&self) -> String {
        let mut parts: Vec<&str> = self.finals.iter().map(String::as_str).collect();
        if !self.hypothesis.is_empty() {
            parts.push(&self.hypothesis);
        }
        parts.join(" ")
    }
}

/// One continuous dictation session (it listens through Windows' default microphone itself).
pub struct Session {
    recognizer: SpeechRecognizer,
    session: SpeechContinuousRecognitionSession,
    transcript: Arc<Mutex<Transcript>>,
    tokens: (i64, i64),
}

/// Starts listening; `on_update` gets the live transcript (finals + current guess) as it changes.
pub fn start(on_update: impl Fn(String) + Send + Sync + 'static) -> Result<Session, ProviderError> {
    let recognizer = match spare().take() {
        Some(r) => r,
        None => make_recognizer().map_err(|e| unavailable(&e))?,
    };
    let session = recognizer.ContinuousRecognitionSession().map_err(|e| unavailable(&e))?;
    let transcript = Arc::new(Mutex::new(Transcript::default()));
    let on_update = Arc::new(on_update);

    let (t, update) = (Arc::clone(&transcript), Arc::clone(&on_update));
    let hypotheses = TypedEventHandler::<SpeechRecognizer, SpeechRecognitionHypothesisGeneratedEventArgs>::new(
        move |_, args: Ref<SpeechRecognitionHypothesisGeneratedEventArgs>| {
            let text = args.ok()?.Hypothesis()?.Text()?.to_string();
            let now = {
                let mut t = t.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
                t.hypothesis = text;
                t.text()
            };
            update(now);
            Ok(())
        },
    );
    let (t, update) = (Arc::clone(&transcript), on_update);
    let results = TypedEventHandler::<SpeechContinuousRecognitionSession, SpeechContinuousRecognitionResultGeneratedEventArgs>::new(
        move |_, args: Ref<SpeechContinuousRecognitionResultGeneratedEventArgs>| {
            let result = args.ok()?.Result()?;
            let text = result.Text()?.to_string();
            let now = {
                let mut t = t.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
                t.hypothesis.clear();
                if result.Status()? == SpeechRecognitionResultStatus::Success && !text.trim().is_empty() {
                    t.finals.push(text.trim().to_owned());
                }
                t.text()
            };
            update(now);
            Ok(())
        },
    );
    let tokens = (
        session.ResultGenerated(&results).map_err(|e| unavailable(&e))?,
        recognizer.HypothesisGenerated(&hypotheses).map_err(|e| unavailable(&e))?,
    );
    let started = session.StartAsync().and_then(|op| op.join());
    let s = Session { recognizer, session, transcript, tokens };
    match started {
        Ok(()) => Ok(s),
        Err(e) => {
            s.release();
            Err(unavailable(&e))
        }
    }
}

impl Session {
    /// Stops listening (the last phrase is finalized first) and returns the transcript.
    pub fn finish(self) -> String {
        self.session.StopAsync().and_then(|op| op.join()).ok();
        let text = self.transcript.lock().unwrap_or_else(std::sync::PoisonError::into_inner).text();
        self.release();
        text
    }

    /// Stops at once, dropping whatever was heard.
    pub fn cancel(self) {
        self.session.CancelAsync().and_then(|op| op.join()).ok();
        self.release();
    }

    fn release(self) {
        self.session.RemoveResultGenerated(self.tokens.0).ok();
        self.recognizer.RemoveHypothesisGenerated(self.tokens.1).ok();
        // keep it warm for next time
        spare().get_or_insert(self.recognizer);
    }
}

// ---- synthesis (the mock voice) ----

/// Speaks `text` with Windows' en-US voice into memory: mono samples, their rate, and word marks.
/// None if Windows can't (no voice installed).
pub fn synthesize(text: &str, speed: f64) -> Option<(Vec<f32>, u32, Vec<WordMark>)> {
    let synth = SpeechSynthesizer::new().ok()?;
    if let Ok(voices) = SpeechSynthesizer::AllVoices()
        && let Some(v) = voices.into_iter().find(|v| v.Language().is_ok_and(|l| l == "en-US"))
    {
        synth.SetVoice(&v).ok();
    }
    let options = synth.Options().ok()?;
    options.SetSpeakingRate(speed.clamp(0.5, 1.5)).ok();
    options.SetIncludeWordBoundaryMetadata(true).ok();
    let stream = synth.SynthesizeTextToStreamAsync(&HSTRING::from(text)).ok()?.join().ok()?;
    let size = u32::try_from(stream.Size().ok()?).ok()?;
    let reader = DataReader::CreateDataReader(&stream.GetInputStreamAt(0).ok()?).ok()?;
    reader.LoadAsync(size).ok()?.join().ok()?;
    let mut bytes = vec![0u8; size as usize];
    reader.ReadBytes(&mut bytes).ok()?;
    let (samples, rate) = parse_wav(&bytes)?;

    let mut words = Vec::new();
    for track in stream.TimedMetadataTracks().ok()? {
        for cue in track.Cues().ok()? {
            let Ok(cue) = cue.cast::<SpeechCue>() else { continue };
            let (Ok(start), Ok(from), Ok(to)) = (cue.StartTime(), cue.StartPositionInInput(), cue.EndPositionInInput()) else {
                continue;
            };
            let (Ok(from), Ok(to)) = (from.Value(), to.Value()) else { continue };
            #[allow(clippy::cast_precision_loss)]
            let start = start.Duration as f64 / 10_000_000.0;
            // positions are UTF-16 indexes, the end inclusive
            words.push(WordMark { location: from.max(0) as usize, length: (to - from + 1).max(0) as usize, start });
        }
    }
    words.sort_by(|a, b| a.start.total_cmp(&b.start));
    words.dedup_by(|a, b| a.location == b.location);
    Some((samples, rate, words))
}

/// The first channel of a PCM WAV as floats, and its rate.
fn parse_wav(b: &[u8]) -> Option<(Vec<f32>, u32)> {
    if b.len() < 12 || &b[0..4] != b"RIFF" || &b[8..12] != b"WAVE" {
        return None;
    }
    let (mut at, mut fmt) = (12, None);
    while at + 8 <= b.len() {
        let id = &b[at..at + 4];
        let len = u32::from_le_bytes(b[at + 4..at + 8].try_into().ok()?) as usize;
        let body = &b[at + 8..(at + 8 + len).min(b.len())];
        if id == b"fmt " && body.len() >= 16 {
            let channels = usize::from(u16::from_le_bytes([body[2], body[3]])).max(1);
            let rate = u32::from_le_bytes(body[4..8].try_into().ok()?);
            let bits = u16::from_le_bytes([body[14], body[15]]);
            fmt = Some((channels, rate, bits));
        } else if id == b"data" {
            let (channels, rate, bits) = fmt?;
            let samples = match bits {
                16 => body.chunks_exact(2 * channels).map(|f| f32::from(i16::from_le_bytes([f[0], f[1]])) / 32768.0).collect(),
                8 => body.chunks_exact(channels).map(|f| (f32::from(f[0]) - 128.0) / 128.0).collect(),
                _ => return None,
            };
            return Some((samples, rate));
        }
        at += 8 + len + (len & 1);
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_pcm_wav() {
        let wav = super::super::capture::wav(&[0, 16_384, -16_384], 22_050);
        let (samples, rate) = parse_wav(&wav).unwrap();
        assert_eq!(rate, 22_050);
        assert_eq!(samples, vec![0.0, 0.5, -0.5]);
        assert!(parse_wav(b"nope").is_none());
    }

    /// The real recognizer: `cargo test -- --ignored`. Needs Online speech recognition on.
    #[test]
    #[ignore = "opens the microphone through Windows speech recognition"]
    fn recognizer_starts_and_stops_quickly() {
        let t = std::time::Instant::now();
        prepare().unwrap();
        println!("prepare {} ms", t.elapsed().as_millis());
        let t = std::time::Instant::now();
        let s = match start(|text| println!("partial: {text}")) {
            Ok(s) => s,
            Err(e) => return println!("unavailable here: {}", e.user_message()),
        };
        println!("start {} ms", t.elapsed().as_millis());
        std::thread::sleep(std::time::Duration::from_secs(2));
        let t = std::time::Instant::now();
        let text = s.finish();
        println!("finish {} ms → {text:?}", t.elapsed().as_millis());
    }
}
