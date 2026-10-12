//! The microphone (port of `MicMonitor` + `PCMConverter`): cpal input on a thread of its own, a live
//! level for the meters, and 16 kHz mono i16 for speech to text.
//!
//! `start` returns at once; opening the device (tens of ms, longer on Bluetooth) happens on the capture
//! thread, and audio flows to the consumer as soon as it arrives. Call it as the talk keys go down and
//! keep it running while listening.

use super::{AudioEvent, Sink};
use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use cpal::{FromSample, SampleFormat, SizedSample};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, mpsc};
use std::time::Instant;

/// What speech to text gets.
pub const STT_RATE: u32 = 16_000;
/// The device-picker entry that follows Windows' default input.
pub const SYSTEM_DEFAULT: &str = "System default";

/// Receives 16 kHz mono samples on the capture thread.
pub type Consumer = Box<dyn FnMut(&[i16]) + Send>;

struct Shared {
    sink: Sink,
    consumer: Mutex<Option<Consumer>>,
    /// Bumped on every start/stop so a late callback from an old stream is ignored.
    generation: AtomicU64,
    meter: Mutex<Meter>,
}

#[derive(Default)]
struct Meter {
    last: Option<Instant>,
    level: f32,
}

pub struct Capture {
    shared: Arc<Shared>,
    stop: Option<mpsc::Sender<()>>,
}

impl Capture {
    pub fn new(sink: Sink) -> Self {
        Self {
            shared: Arc::new(Shared {
                sink,
                consumer: Mutex::new(None),
                generation: AtomicU64::new(0),
                meter: Mutex::new(Meter::default()),
            }),
            stop: None,
        }
    }

    pub fn running(&self) -> bool {
        self.stop.is_some()
    }

    /// Starts capturing from `device` (a name from [`devices`]; `None` or [`SYSTEM_DEFAULT`]: Windows'
    /// default, also used when the named one is gone). Returns at once. Errors arrive as
    /// [`AudioEvent::Error`].
    pub fn start(&mut self, device: Option<&str>) {
        if self.running() {
            return;
        }
        let generation = self.shared.generation.fetch_add(1, Ordering::SeqCst) + 1;
        let (stop_tx, stop_rx) = mpsc::channel::<()>();
        self.stop = Some(stop_tx);
        let shared = Arc::clone(&self.shared);
        let wanted = device.filter(|d| *d != SYSTEM_DEFAULT).map(str::to_owned);
        // audio streams stay on the thread that made them
        std::thread::Builder::new()
            .name("heydecent-mic".into())
            .spawn(move || match open(&shared, wanted.as_deref(), generation) {
                Ok(stream) => {
                    stop_rx.recv().ok(); // until stopped (or the Capture is dropped)
                    drop(stream);
                }
                Err(why) => {
                    eprintln!("heydecent: microphone: {why}");
                    (shared.sink)(AudioEvent::Error(why));
                }
            })
            .ok();
    }

    /// Stops capturing; the level drops to 0.
    pub fn stop(&mut self) {
        if let Some(stop) = self.stop.take() {
            stop.send(()).ok();
            self.shared.generation.fetch_add(1, Ordering::SeqCst);
            *lock(&self.shared.meter) = Meter::default();
            (self.shared.sink)(AudioEvent::MicLevel(0.0));
        }
    }

    /// Switches devices live (stop + start).
    pub fn restart(&mut self, device: Option<&str>) {
        if self.running() {
            self.stop();
            self.start(device);
        }
    }

    /// Hands every captured 16 kHz buffer to `consumer` (speech to text hooks in here); `None` detaches.
    pub fn set_consumer(&self, consumer: Option<Consumer>) {
        *lock(&self.shared.consumer) = consumer;
    }
}

impl Drop for Capture {
    fn drop(&mut self) {
        self.stop();
    }
}

fn lock<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(std::sync::PoisonError::into_inner)
}

/// The microphones Windows knows, [`SYSTEM_DEFAULT`] first.
pub fn devices() -> Vec<String> {
    let mut out = vec![SYSTEM_DEFAULT.to_string()];
    if let Ok(all) = cpal::default_host().input_devices() {
        out.extend(all.filter_map(|d| d.description().ok().map(|n| n.name().to_string())));
    }
    out.dedup();
    out
}

fn open(shared: &Arc<Shared>, wanted: Option<&str>, generation: u64) -> Result<cpal::Stream, String> {
    let host = cpal::default_host();
    let device = wanted
        .and_then(|name| {
            host.input_devices()
                .ok()?
                .find(|d| d.description().is_ok_and(|n| n.name() == name))
        })
        .or_else(|| host.default_input_device())
        .ok_or("i can't find a microphone. plug one in and try again")?;
    let config = device
        .default_input_config()
        .map_err(|e| format!("the microphone couldn't be opened: {e}"))?;
    let stream = match config.sample_format() {
        SampleFormat::F32 => listen::<f32>(&device, &config, shared, generation),
        SampleFormat::I16 => listen::<i16>(&device, &config, shared, generation),
        SampleFormat::I32 => listen::<i32>(&device, &config, shared, generation),
        SampleFormat::U16 => listen::<u16>(&device, &config, shared, generation),
        other => return Err(format!("this microphone uses a format i don't know ({other})")),
    }
    .map_err(|e| format!("the microphone couldn't be opened: {e}"))?;
    stream
        .play()
        .map_err(|_| "i can't hear you yet. allow microphone access for desktop apps in Settings → Privacy & security → Microphone".to_string())?;
    Ok(stream)
}

fn listen<T>(
    device: &cpal::Device,
    config: &cpal::SupportedStreamConfig,
    shared: &Arc<Shared>,
    generation: u64,
) -> Result<cpal::Stream, cpal::Error>
where
    T: SizedSample,
    f32: FromSample<T>,
{
    let channels = usize::from(config.channels()).max(1);
    let mut resampler = Resampler::new(config.sample_rate(), STT_RATE);
    let mut mono: Vec<f32> = Vec::new();
    let mut out: Vec<i16> = Vec::new();
    let shared = Arc::clone(shared);
    device.build_input_stream::<T, _, _>(
        config.config(),
        move |data: &[T], _: &_| {
            if shared.generation.load(Ordering::Relaxed) != generation {
                return;
            }
            #[allow(clippy::cast_precision_loss)] // a channel count
            let scale = 1.0 / channels as f32;
            mono.clear();
            mono.extend(
                data.chunks(channels)
                    .map(|frame| frame.iter().map(|&s| f32::from_sample_(s)).sum::<f32>() * scale),
            );
            if let Some(consumer) = lock(&shared.consumer).as_mut() {
                out.clear();
                resampler.push(&mono, &mut out);
                if !out.is_empty() {
                    consumer(&out);
                }
            }
            meter(&shared, &mono);
        },
        |e| eprintln!("heydecent: microphone: {e}"),
        None,
    )
}

/// Level for the meters, ~30 times a second, smoothed like the Mac (`level·0.6 + new·0.4`).
fn meter(shared: &Shared, mono: &[f32]) {
    if mono.is_empty() {
        return;
    }
    let mut m = lock(&shared.meter);
    let now = Instant::now();
    if m.last.is_some_and(|t| now.duration_since(t).as_secs_f32() < 0.033) {
        return;
    }
    m.last = Some(now);
    #[allow(clippy::cast_precision_loss)] // a buffer's frame count
    let rms = (mono.iter().map(|s| s * s).sum::<f32>() / mono.len() as f32).sqrt();
    let next = m.level * 0.6 + super::level(rms) * 0.4;
    if (next - m.level).abs() > 0.01 {
        m.level = next;
        drop(m);
        (shared.sink)(AudioEvent::MicLevel(next));
    }
}

/// Streaming linear-interpolation resampler to i16: keeps its phase and last sample between buffers,
/// so there are no clicks at buffer edges and the output length tracks the input exactly.
pub struct Resampler {
    step: f64,
    /// Position of the next output sample, in input samples, relative to the current buffer
    /// (−1 = the last sample of the previous buffer).
    pos: f64,
    prev: f32,
}

impl Resampler {
    pub fn new(from: u32, to: u32) -> Self {
        Self { step: f64::from(from.max(1)) / f64::from(to.max(1)), pos: 0.0, prev: 0.0 }
    }

    pub fn push(&mut self, input: &[f32], out: &mut Vec<i16>) {
        if input.is_empty() {
            return;
        }
        #[allow(clippy::cast_precision_loss)]
        let len = input.len() as f64;
        while self.pos < len - 1.0 {
            #[allow(clippy::cast_possible_truncation)]
            let i = self.pos.floor() as isize;
            let a = if i < 0 { self.prev } else { input[i.unsigned_abs()] };
            let b = input[(i + 1).unsigned_abs()];
            #[allow(clippy::cast_possible_truncation)]
            let t = (self.pos - self.pos.floor()) as f32;
            out.push(to_i16(a + (b - a) * t));
            self.pos += self.step;
        }
        self.pos -= len;
        self.prev = input[input.len() - 1];
    }
}

/// −1…1 → i16, clamped.
pub fn to_i16(v: f32) -> i16 {
    #[allow(clippy::cast_possible_truncation)]
    let s = (v.clamp(-1.0, 1.0) * 32767.0) as i16;
    s
}

/// 16-bit PCM mono WAV container (port of `GroqWhisperProvider.wav`).
pub fn wav(pcm: &[i16], rate: u32) -> Vec<u8> {
    let bytes = u32::try_from(pcm.len() * 2).unwrap_or(u32::MAX - 36);
    let mut d = Vec::with_capacity(44 + pcm.len() * 2);
    d.extend_from_slice(b"RIFF");
    d.extend_from_slice(&(36 + bytes).to_le_bytes());
    d.extend_from_slice(b"WAVEfmt ");
    d.extend_from_slice(&16u32.to_le_bytes());
    d.extend_from_slice(&1u16.to_le_bytes()); // PCM
    d.extend_from_slice(&1u16.to_le_bytes()); // mono
    d.extend_from_slice(&rate.to_le_bytes());
    d.extend_from_slice(&(rate * 2).to_le_bytes());
    d.extend_from_slice(&2u16.to_le_bytes());
    d.extend_from_slice(&16u16.to_le_bytes());
    d.extend_from_slice(b"data");
    d.extend_from_slice(&bytes.to_le_bytes());
    for s in pcm {
        d.extend_from_slice(&s.to_le_bytes());
    }
    d
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resamples_48k_to_16k_in_pieces_like_one_go() {
        let input: Vec<f32> = (0..48_000).map(|i| ((i as f32) * 0.001).sin() * 0.5).collect();
        let mut whole = Vec::new();
        Resampler::new(48_000, STT_RATE).push(&input, &mut whole);
        let mut pieces = Vec::new();
        let mut r = Resampler::new(48_000, STT_RATE);
        for chunk in input.chunks(441) {
            r.push(chunk, &mut pieces);
        }
        assert!((whole.len() as i64 - 16_000).abs() <= 1, "{}", whole.len());
        assert_eq!(whole.len(), pieces.len());
        assert!(whole.iter().zip(&pieces).all(|(a, b)| (a - b).abs() <= 1)); // no seams
    }

    #[test]
    fn resamples_odd_rates_and_keeps_dc() {
        let mut out = Vec::new();
        let mut r = Resampler::new(44_100, STT_RATE);
        for _ in 0..10 {
            r.push(&[0.25; 4_410], &mut out);
        }
        assert!((out.len() as i64 - 16_000).abs() <= 1, "{}", out.len());
        assert!(out.iter().all(|&s| s == to_i16(0.25)));
        let mut up = Vec::new();
        Resampler::new(8_000, STT_RATE).push(&[0.0; 800], &mut up);
        assert!((up.len() as i64 - 1_600).abs() <= 2);
    }

    #[test]
    fn wav_header() {
        let w = wav(&[0, i16::MAX, -1], 16_000);
        assert_eq!(w.len(), 44 + 6);
        assert_eq!(&w[0..4], b"RIFF");
        assert_eq!(u32::from_le_bytes(w[4..8].try_into().unwrap()), 36 + 6);
        assert_eq!(&w[8..16], b"WAVEfmt ");
        assert_eq!(u32::from_le_bytes(w[24..28].try_into().unwrap()), 16_000);
        assert_eq!(u32::from_le_bytes(w[28..32].try_into().unwrap()), 32_000);
        assert_eq!(&w[36..40], b"data");
        assert_eq!(u32::from_le_bytes(w[40..44].try_into().unwrap()), 6);
        assert_eq!(&w[46..48], &i16::MAX.to_le_bytes());
        assert_eq!(to_i16(2.0), i16::MAX);
        assert_eq!(to_i16(-2.0), -i16::MAX);
    }
}
