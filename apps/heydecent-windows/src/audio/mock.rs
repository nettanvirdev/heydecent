//! The voice without an ElevenLabs key ("Demo responses" on): real speech from Windows' own en-US
//! voice with per-character timings from its word boundaries, streamed in 0.25 s chunks like the
//! real API (port of `MockElevenLabs` + `MockSpeechRenderer`). If Windows can't speak (no voice), a
//! quiet synthetic babble with the same timing shape stands in, so the mock never fails.

use super::elevenlabs::{self, CharTiming, TtsChunk};
use super::{ProviderError, capture::to_i16, winspeech};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

const RATE: u32 = elevenlabs::SAMPLE_RATE;
/// Seconds of audio per streamed chunk.
const CHUNK_SECONDS: f64 = 0.25;

pub struct Rendered {
    pub samples: Vec<i16>,
    pub rate: u32,
    pub timings: Vec<CharTiming>,
    pub used_system_voice: bool,
}

/// Streams `text` as ElevenLabs would: chunks of audio with the timings of the characters that start
/// in them, 20 ms apart. Speed is clamped to the API's range first, as the real request is.
pub fn synthesize(text: &str, speed: f64, cancel: &AtomicBool, mut emit: impl FnMut(TtsChunk)) -> Result<(), ProviderError> {
    let rendered = render(text, elevenlabs::clamp_speed(speed));
    let per = (CHUNK_SECONDS * f64::from(RATE)) as usize;
    let mut timing = 0;
    for (n, piece) in rendered.samples.chunks(per.max(1)).enumerate() {
        if n > 0 {
            std::thread::sleep(Duration::from_millis(20));
        }
        if cancel.load(Ordering::SeqCst) {
            return Err(ProviderError::Cancelled);
        }
        #[allow(clippy::cast_precision_loss)]
        let end_time = ((n * per + piece.len()) as f64) / f64::from(RATE);
        let last = (n + 1) * per >= rendered.samples.len();
        let mut timings = Vec::new();
        while timing < rendered.timings.len() && (last || rendered.timings[timing].start < end_time) {
            timings.push(rendered.timings[timing]);
            timing += 1;
        }
        emit(TtsChunk { pcm: piece.to_vec(), rate: RATE, timings });
    }
    Ok(())
}

/// Blocks (never call on the UI thread) until rendering finishes.
pub fn render(text: &str, speed: f64) -> Rendered {
    winspeech::synthesize(text, speed)
        .and_then(|(floats, rate, words)| {
            let trimmed = trim_trailing_silence(&floats);
            if trimmed.len() < (f64::from(rate) * 0.05) as usize {
                return None;
            }
            let samples = resample(trimmed, rate, RATE);
            #[allow(clippy::cast_precision_loss)]
            let duration = samples.len() as f64 / f64::from(RATE);
            let timings = char_timings(text, &words, duration);
            Some(Rendered { samples, rate: RATE, timings, used_system_voice: true })
        })
        .unwrap_or_else(|| render_synthetic(text, speed))
}

fn trim_trailing_silence(x: &[f32]) -> &[f32] {
    let mut end = x.len();
    while end > 0 && x[end - 1].abs() < 0.0005 {
        end -= 1;
    }
    &x[..x.len().min(end + 2_000)]
}

/// Linear-interpolation resampler to s16.
fn resample(x: &[f32], from: u32, to: u32) -> Vec<i16> {
    if x.is_empty() {
        return Vec::new();
    }
    let ratio = f64::from(from) / f64::from(to);
    #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss, clippy::cast_precision_loss)]
    let count = (x.len() as f64 / ratio) as usize;
    (0..count)
        .map(|i| {
            #[allow(clippy::cast_precision_loss)]
            let pos = i as f64 * ratio;
            #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
            let j = pos as usize;
            #[allow(clippy::cast_possible_truncation)]
            let frac = (pos - j as f64) as f32;
            let (a, b) = (x[j.min(x.len() - 1)], x[(j + 1).min(x.len() - 1)]);
            to_i16(a + (b - a) * frac)
        })
        .collect()
}

/// A spoken word: UTF-16 offset and length in the text, and when it starts (s).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct WordMark {
    pub location: usize,
    pub length: usize,
    pub start: f64,
}

/// Per-character timings: each word's characters share the span from its mark to ~85% of the way to
/// the next word; spaces and punctuation fill the gaps. Monotonic by construction. Without marks the
/// characters are spread evenly over the audio.
pub fn char_timings(text: &str, words: &[WordMark], duration: f64) -> Vec<CharTiming> {
    let chars: Vec<char> = text.chars().collect();
    if chars.is_empty() {
        return Vec::new();
    }
    let mut offsets = Vec::with_capacity(chars.len());
    let mut o = 0;
    for ch in &chars {
        offsets.push(o);
        o += ch.len_utf16();
    }
    let mut word_of: Vec<Option<usize>> = vec![None; chars.len()];
    for (w, word) in words.iter().enumerate() {
        for (i, &off) in offsets.iter().enumerate() {
            if off >= word.location && off < word.location + word.length {
                word_of[i] = Some(w);
            }
        }
    }
    #[allow(clippy::cast_precision_loss)]
    let n = chars.len() as f64;
    if words.is_empty() || word_of.iter().all(Option::is_none) {
        let lead = 0.05_f64.min(duration * 0.1);
        let step = (duration - 2.0 * lead).max(0.01) / n;
        #[allow(clippy::cast_precision_loss)]
        return chars
            .iter()
            .enumerate()
            .map(|(i, &ch)| CharTiming { ch, start: lead + i as f64 * step, end: lead + (i + 1) as f64 * step })
            .collect();
    }
    let span = |w: usize| {
        let start = words[w].start.min(duration);
        let next = words.get(w + 1).map_or(duration, |n| n.start);
        (start, start + (next - start).max(0.02) * 0.85)
    };
    let mut out: Vec<CharTiming> = Vec::with_capacity(chars.len());
    let mut i = 0;
    let mut last_end = 0.0_f64;
    while i < chars.len() {
        let mut j = i;
        while j < chars.len() && word_of[j] == word_of[i] {
            j += 1;
        }
        let (start, step) = if let Some(w) = word_of[i] {
            let (s, e) = span(w);
            let start = s.max(last_end);
            #[allow(clippy::cast_precision_loss)]
            (start, (e - start).max(0.001) / (j - i) as f64)
        } else {
            let next = if j < chars.len() { span(word_of[j].unwrap_or(0)).0.max(last_end) } else { duration.max(last_end) };
            #[allow(clippy::cast_precision_loss)]
            (last_end, (next - last_end).max(0.0) / (j - i) as f64)
        };
        for k in i..j {
            #[allow(clippy::cast_precision_loss)]
            let d = (k - i) as f64;
            out.push(CharTiming { ch: chars[k], start: start + d * step, end: start + (d + 1.0) * step });
        }
        last_end = out.last().map_or(last_end, |t| t.end);
        i = j;
    }
    out
}

/// A soft, voice-like hum (one blip per letter) with matching timings.
pub fn render_synthetic(text: &str, speed: f64) -> Rendered {
    let per_char = 0.065 / speed.clamp(0.5, 1.5);
    let chars: Vec<char> = text.chars().collect();
    #[allow(clippy::cast_precision_loss)]
    let duration = (chars.len() as f64 * per_char + 0.2).max(0.3);
    let rate = f64::from(RATE);
    #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
    let count = (duration * rate) as usize;
    let mut samples = vec![0i16; count];
    #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss, clippy::cast_precision_loss)]
    for (i, ch) in chars.iter().enumerate() {
        if !ch.is_alphanumeric() {
            continue;
        }
        let start = ((0.1 + i as f64 * per_char) * rate) as usize;
        let len = (per_char * rate) as usize;
        let freq = 180.0 + (i % 7) as f64 * 12.0;
        for n in 0..len {
            let Some(slot) = samples.get_mut(start + n) else { break };
            let env = (std::f64::consts::PI * n as f64 / len as f64).sin();
            *slot = ((std::f64::consts::TAU * freq * (start + n) as f64 / rate).sin() * env * 5_000.0) as i16;
        }
    }
    #[allow(clippy::cast_precision_loss)]
    let timings = chars
        .iter()
        .enumerate()
        .map(|(i, &ch)| CharTiming { ch, start: 0.1 + i as f64 * per_char, end: 0.1 + (i + 1) as f64 * per_char })
        .collect();
    Rendered { samples, rate: RATE, timings, used_system_voice: false }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn monotonic(t: &[CharTiming]) -> bool {
        t.windows(2).all(|w| w[0].start <= w[1].start) && t.iter().all(|c| c.end >= c.start)
    }

    #[test]
    fn timings_follow_word_marks() {
        let text = "Hi there, you.";
        let words = [
            WordMark { location: 0, length: 2, start: 0.1 },
            WordMark { location: 3, length: 5, start: 0.4 },
            WordMark { location: 10, length: 3, start: 0.9 },
        ];
        let t = char_timings(text, &words, 1.3);
        assert_eq!(t.iter().map(|c| c.ch).collect::<String>(), text);
        assert!(monotonic(&t));
        assert_eq!(t[0].start, 0.1); // "H"
        assert!((t[3].start - 0.4).abs() < 1e-9); // "t" of "there"
        assert!((t[10].start - 0.9).abs() < 1e-9); // "y" of "you"
        assert!(t.last().unwrap().end <= 1.3 + 1e-9);
    }

    #[test]
    fn timings_spread_evenly_without_marks() {
        let t = char_timings("abcd", &[], 1.0);
        assert!(monotonic(&t));
        assert!((t[0].start - 0.05).abs() < 1e-9);
        assert!((t[3].end - 0.95).abs() < 1e-9);
        assert!(char_timings("", &[], 1.0).is_empty());
    }

    #[test]
    fn synthetic_babble_and_chunking() {
        let text = "Quick test, one two.";
        let r = render_synthetic(text, 1.0);
        assert_eq!(r.timings.len(), text.chars().count());
        assert!(monotonic(&r.timings));
        assert!(r.samples.iter().any(|&s| s != 0));
        #[allow(clippy::cast_precision_loss)]
        let duration = r.samples.len() as f64 / f64::from(RATE);
        assert!(r.timings.last().unwrap().end <= duration);
        assert!(render_synthetic(text, 1.5).samples.len() < r.samples.len());
        let rs = resample(&[0.5; 22_050], 22_050, 24_000);
        assert!((rs.len() as i64 - 24_000).abs() <= 1);
        assert_eq!(trim_trailing_silence(&[0.5; 10]).len(), 10);
        assert_eq!(trim_trailing_silence(&vec![0.0; 5_000]).len(), 2_000);
    }

    /// Windows' own voice, through the mock stream: `cargo test -- --ignored`.
    #[test]
    #[ignore = "uses the system speech synthesizer"]
    fn system_voice_streams_like_the_api() {
        let text = "Sure thing, here's the quick answer.";
        let start = std::time::Instant::now();
        let mut first = None;
        let mut chunks = Vec::new();
        synthesize(text, 1.0, &AtomicBool::new(false), |c| {
            first.get_or_insert(start.elapsed());
            chunks.push(c);
        })
        .unwrap();
        let timings: Vec<CharTiming> = chunks.iter().flat_map(|c| c.timings.clone()).collect();
        println!("first chunk {:?}, {} chunks, {} timings", first.unwrap(), chunks.len(), timings.len());
        assert!(chunks.len() > 1);
        assert_eq!(timings.iter().map(|t| t.ch).collect::<String>(), text);
        assert!(monotonic(&timings));
        assert!(render(text, 1.0).used_system_voice);
    }
}
