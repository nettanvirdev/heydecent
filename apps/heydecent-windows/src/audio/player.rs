//! Plays synthesized speech in order and reports how much of each utterance has been heard, so the
//! bubble can reveal its text in sync (port of `SpeechPlayer` plus the speaking half of `Brain`).
//!
//! One cpal output stream pulls from a queue of utterances. Each utterance keeps its audio at the
//! provider's rate (resampled to the device in the callback) and a list of segments mapping the
//! device's timeline back to positions inside it, so "what is being heard now" stays right even when
//! synthesis falls behind playback. A thread of its own owns the stream and ticks every 33 ms: it emits
//! progress, start, finish and level events, and closes the device a couple of seconds after the queue
//! empties. Without a device (none, or it failed) a clock stands in, so text still reveals at the pace
//! it would have been spoken.

use super::elevenlabs::{self, TtsChunk};
use super::{AudioEvent, ProviderError, Sink, mock};
use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use cpal::{FromSample, SampleFormat, SizedSample};
use std::collections::VecDeque;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex, MutexGuard};
use std::time::{Duration, Instant};

/// Sentences synthesized at once (the Mac's `AsyncGate(limit: 2)`): the next one is fetched while one
/// plays, without flooding the service.
const SYNTH_LIMIT: usize = 2;
const TICK: Duration = Duration::from_millis(33);
/// Rate of the stand-in clock when there's no device.
const VIRTUAL_RATE: u32 = 48_000;
/// Silent clips are made at this rate.
const SILENCE_RATE: u32 = 24_000;

/// Which voice speaks, resolved from the settings and keys (see [`choose_voice`]).
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Voice {
    /// The real API with the user's key.
    ElevenLabs { key: String },
    /// "Demo responses" / mocks forced: the system voice stands in for ElevenLabs.
    Mock,
    /// No voice (no key): replies reveal at reading pace, silently.
    Off,
}

/// `ProviderSettings.voiceAvailable` + `key(for:)`: the real voice with a key, the mock when forced,
/// otherwise none.
pub fn choose_voice(key: Option<&str>, force_mock: bool) -> Voice {
    match key.map(str::trim).filter(|k| !k.is_empty()) {
        _ if force_mock => Voice::Mock,
        Some(key) => Voice::ElevenLabs { key: key.to_owned() },
        None => Voice::Off,
    }
}

#[derive(Clone, Debug)]
pub struct VoiceSettings {
    pub voice: Voice,
    pub voice_id: String,
    pub model_id: String,
    /// 0.5…1.5 (1 = normal).
    pub speed: f64,
}

impl Default for VoiceSettings {
    fn default() -> Self {
        Self { voice: Voice::Off, voice_id: elevenlabs::DEFAULT_VOICE.into(), model_id: elevenlabs::DEFAULT_MODEL.into(), speed: 1.0 }
    }
}

impl VoiceSettings {
    /// The voice can speak right now (has a key and isn't known to be failing for it).
    pub fn can_speak(&self) -> bool {
        match &self.voice {
            Voice::ElevenLabs { key } => elevenlabs::broken_message(elevenlabs::PROVIDER_ID, key).is_none(),
            Voice::Mock => true,
            Voice::Off => false,
        }
    }
}

/// How long a piece of text takes to read, for revealing it without a voice.
pub fn reading_time(text: &str) -> f64 {
    #[allow(clippy::cast_precision_loss)]
    let words = text.split(' ').filter(|w| !w.is_empty()).count() as f64;
    (0.18 + words * 0.07).min(4.0)
}

/// The words of `display` to show once `chars` of `spoken_len` spoken characters have been heard
/// (whole words, in proportion, as the Mac bubble does).
pub fn revealed(display: &str, chars: usize, spoken_len: usize) -> String {
    #[allow(clippy::cast_precision_loss)]
    let fraction = (chars as f64 / spoken_len.max(1) as f64).min(1.0);
    let words: Vec<&str> = display.split(' ').filter(|w| !w.is_empty()).collect();
    #[allow(clippy::cast_precision_loss, clippy::cast_possible_truncation, clippy::cast_sign_loss)]
    let count = (words.len() as f64 * fraction).ceil() as usize;
    words[..count.min(words.len())].join(" ")
}

fn silence(seconds: f64) -> TtsChunk {
    #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
    let n = (f64::from(SILENCE_RATE) * seconds) as usize;
    TtsChunk { pcm: vec![0; n], rate: SILENCE_RATE, timings: Vec::new() }
}

// ---- state ----

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Output {
    Stopped,
    Starting,
    Running,
    Failed,
}

/// A run of an utterance rendered back to back: device timeline start, utterance offset, length.
#[derive(Clone, Copy, Debug, PartialEq)]
struct Segment {
    global: u64,
    offset: f64,
    frames: u64,
    /// Utterance frames per device frame.
    step: f64,
}

struct Utterance {
    id: u64,
    char_count: usize,
    /// Rate of `samples` (from the first chunk; 0 until then).
    rate: u32,
    samples: Vec<f32>,
    /// Start time (s) of each character, when the provider gives timings.
    char_starts: Vec<f64>,
    stream_done: bool,
    cancel: Arc<AtomicBool>,
    /// Utterance frames handed to the device so far.
    pos: f64,
    segments: Vec<Segment>,
    reported: usize,
    started: bool,
}

impl Utterance {
    fn fully_rendered(&self) -> bool {
        #[allow(clippy::cast_precision_loss)]
        let len = self.samples.len() as f64;
        self.stream_done && self.pos >= len
    }

    fn end(&self) -> Option<u64> {
        self.segments.last().map(|s| s.global + s.frames)
    }

    /// Utterance frames being heard at device frame `heard`.
    fn position(&self, heard: u64) -> f64 {
        match self.segments.iter().rev().find(|s| s.global <= heard) {
            #[allow(clippy::cast_precision_loss)]
            Some(s) => s.offset + (heard - s.global).min(s.frames) as f64 * s.step,
            None => 0.0,
        }
    }

    /// Characters spoken by `position`; ~14 per second until the real length is known when there are
    /// no timings.
    fn chars_at(&self, position: f64) -> usize {
        let chars = if self.char_starts.is_empty() {
            let rate = f64::from(self.rate.max(1));
            #[allow(clippy::cast_precision_loss)]
            let (len, count) = (self.samples.len() as f64, self.char_count as f64);
            let estimate = count / 14.0 * rate;
            let total = if self.stream_done { len } else { len.max(estimate) };
            #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
            let chars = if total > 0.0 { (count * position / total) as usize } else { 0 };
            chars
        } else {
            let seconds = position / f64::from(self.rate.max(1));
            self.char_starts.partition_point(|&s| s <= seconds)
        };
        chars.min(self.char_count)
    }
}

struct State {
    queue: VecDeque<Utterance>,
    output: Output,
    thread_alive: bool,
    reopen: bool,
    device_rate: u32,
    /// Device frames rendered so far (the timeline segments point into).
    rendered: u64,
    /// `rendered` when the last callback ran, and when.
    callback_frames: u64,
    callback_at: Instant,
    latency_frames: u64,
    volume: f32,
    smoothed: f32,
    level: f32,
    playing: bool,
    idle_deadline: Option<Instant>,
}

impl State {
    fn new() -> Self {
        Self {
            queue: VecDeque::new(),
            output: Output::Stopped,
            thread_alive: false,
            reopen: false,
            device_rate: VIRTUAL_RATE,
            rendered: 0,
            callback_frames: 0,
            callback_at: Instant::now(),
            latency_frames: 0,
            volume: 1.0,
            smoothed: 0.0,
            level: 0.0,
            playing: false,
            idle_deadline: None,
        }
    }
}

struct Inner {
    sink: Sink,
    state: Mutex<State>,
    /// Held while events are emitted, so nothing fires after `stop` returns.
    emitting: Mutex<()>,
    idle: Condvar,
    gate: Gate,
    virtual_only: bool,
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(std::sync::PoisonError::into_inner)
}

// ---- the player ----

/// Cheap to clone; all clones are the same player. Don't call it from inside the event sink
/// (post to your own thread first): events are emitted under a lock `stop` takes.
#[derive(Clone)]
pub struct Player {
    inner: Arc<Inner>,
}

/// Feeds one queued utterance. Dropping it ends the utterance's audio.
pub struct Feed {
    inner: Arc<Inner>,
    id: u64,
    cancel: Arc<AtomicBool>,
}

impl Player {
    pub fn new(sink: Sink) -> Self {
        Self::build(sink, false)
    }

    /// A player that never opens a device (tests, or a machine with no speakers).
    pub fn without_device(sink: Sink) -> Self {
        Self::build(sink, true)
    }

    fn build(sink: Sink, virtual_only: bool) -> Self {
        Self {
            inner: Arc::new(Inner {
                sink,
                state: Mutex::new(State::new()),
                emitting: Mutex::new(()),
                idle: Condvar::new(),
                gate: Gate::default(),
                virtual_only,
            }),
        }
    }

    /// Queues an utterance and returns its feed. Utterances play strictly in the order queued; a feed
    /// may still be filling while earlier ones play. `text` is what's spoken (progress counts its
    /// characters). Ids must be unique among queued utterances.
    pub fn play(&self, id: u64, text: &str) -> Feed {
        let cancel = Arc::new(AtomicBool::new(false));
        {
            let mut st = lock(&self.inner.state);
            st.idle_deadline = None;
            st.playing = true;
            st.queue.push_back(Utterance {
                id,
                char_count: text.chars().count(),
                rate: 0,
                samples: Vec::new(),
                char_starts: Vec::new(),
                stream_done: false,
                cancel: Arc::clone(&cancel),
                pos: 0.0,
                segments: Vec::new(),
                reported: 0,
                started: false,
            });
        }
        // open the output now so the first chunk plays the moment it arrives
        ensure_running(&self.inner);
        Feed { inner: Arc::clone(&self.inner), id, cancel }
    }

    /// Speaks one reply segment (port of `Brain.enqueue`): synthesized with `voice` when `speak_aloud`
    /// and the voice can speak, otherwise silent and revealed at reading pace. `spoken` may be empty
    /// (nothing to say for this piece of `display`).
    pub fn say(&self, id: u64, spoken: &str, display: &str, speak_aloud: bool, voice: &VoiceSettings) {
        let can_speak = voice.can_speak();
        let feed = self.play(id, if spoken.is_empty() { display } else { spoken });
        if speak_aloud && !spoken.is_empty() && can_speak {
            self.synthesize(feed, spoken.to_owned(), voice.clone());
        } else {
            feed.push(silence(if speak_aloud && can_speak { 0.15 } else { reading_time(display) }));
        }
    }

    /// Voice audio for one segment, at most [`SYNTH_LIMIT`] at a time. If the voice fails before any
    /// sound, an account failure is remembered (and reported) and the text reads at its own pace.
    fn synthesize(&self, feed: Feed, text: String, voice: VoiceSettings) {
        let inner = Arc::clone(&self.inner);
        std::thread::spawn(move || {
            let Some(_permit) = inner.gate.acquire(&feed.cancel) else { return };
            let mut got = false;
            let result = match &voice.voice {
                Voice::ElevenLabs { key } => elevenlabs::synthesize(&text, &voice.voice_id, &voice.model_id, voice.speed, key, &feed.cancel, |c| {
                    got = true;
                    feed.push(c);
                }),
                Voice::Mock => mock::synthesize(&text, voice.speed, &feed.cancel, |c| {
                    got = true;
                    feed.push(c);
                }),
                Voice::Off => Err(ProviderError::MissingKey),
            };
            let Err(error) = result else { return };
            if got || feed.cancel.load(Ordering::SeqCst) {
                return; // play what came
            }
            if let Voice::ElevenLabs { key } = &voice.voice
                && let Some(message) = elevenlabs::mark_broken(elevenlabs::PROVIDER_ID, key, &error)
            {
                (inner.sink)(AudioEvent::VoiceBroken { provider: elevenlabs::PROVIDER_ID.into(), message });
            }
            eprintln!("voice: failed ({error:?}); showing text only");
            feed.push(silence(reading_time(&text)));
        });
    }

    /// Opens the output ahead of time (Bluetooth can take a few hundred ms). Call when a reply is on
    /// its way, e.g. as the talk keys go down. Released again if nothing plays within 6 s.
    pub fn warm_up(&self) {
        {
            let mut st = lock(&self.inner.state);
            if !st.queue.is_empty() {
                return;
            }
            st.idle_deadline = Some(Instant::now() + Duration::from_secs(6));
        }
        ensure_running(&self.inner);
    }

    /// True once the output device is open and audio would play immediately.
    pub fn is_output_ready(&self) -> bool {
        lock(&self.inner.state).output == Output::Running
    }

    pub fn is_playing(&self) -> bool {
        lock(&self.inner.state).playing
    }

    /// Output level 0…1 of what's playing.
    pub fn output_level(&self) -> f32 {
        lock(&self.inner.state).level
    }

    /// 0…1.
    pub fn set_volume(&self, volume: f32) {
        lock(&self.inner.state).volume = volume.clamp(0.0, 1.0);
    }

    /// Blocks until everything queued so far has played (or `stop` was called). False on timeout.
    pub fn wait_idle(&self, timeout: Duration) -> bool {
        let st = lock(&self.inner.state);
        let (_st, result) = self
            .inner
            .idle
            .wait_timeout_while(st, timeout, |st| st.playing)
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        !result.timed_out()
    }

    /// Stops at once and drops the queue. No further events fire for dropped utterances.
    pub fn stop(&self) {
        let _emitting = lock(&self.inner.emitting);
        let had_level = {
            let mut st = lock(&self.inner.state);
            for u in &st.queue {
                u.cancel.store(true, Ordering::SeqCst);
            }
            st.queue.clear();
            st.playing = false;
            st.smoothed = 0.0;
            let had = st.level != 0.0;
            st.level = 0.0;
            st.idle_deadline = Some(Instant::now() + Duration::from_secs(2));
            had
        };
        self.inner.idle.notify_all();
        if had_level {
            (self.inner.sink)(AudioEvent::OutputLevel(0.0));
        }
    }
}

impl Feed {
    /// Adds audio (and timings) to the utterance. Ignored after `stop`.
    pub fn push(&self, chunk: TtsChunk) {
        if self.cancel.load(Ordering::SeqCst) {
            return;
        }
        let mut st = lock(&self.inner.state);
        let Some(u) = st.queue.iter_mut().find(|u| u.id == self.id) else { return };
        if u.stream_done {
            return;
        }
        u.char_starts.extend(chunk.timings.iter().map(|t| t.start));
        if chunk.pcm.is_empty() || chunk.rate == 0 {
            return;
        }
        if u.rate == 0 {
            u.rate = chunk.rate;
        }
        let floats = chunk.pcm.iter().map(|&s| f32::from(s) / 32768.0);
        if chunk.rate == u.rate {
            u.samples.extend(floats);
        } else {
            // ponytail: a mid-utterance rate change (no provider does this) is resampled per chunk, linearly
            let floats: Vec<f32> = floats.collect();
            u.samples.extend(resample(&floats, chunk.rate, u.rate));
        }
    }

    /// No more audio is coming for this utterance.
    pub fn end(&self) {
        let mut st = lock(&self.inner.state);
        if let Some(u) = st.queue.iter_mut().find(|u| u.id == self.id) {
            u.stream_done = true;
        }
    }

    /// Raised once the player stopped (synthesis should give up).
    pub fn cancelled(&self) -> bool {
        self.cancel.load(Ordering::SeqCst)
    }
}

impl Drop for Feed {
    fn drop(&mut self) {
        self.end();
    }
}

fn resample(x: &[f32], from: u32, to: u32) -> Vec<f32> {
    if x.is_empty() || from == to {
        return x.to_vec();
    }
    let step = f64::from(from) / f64::from(to);
    #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss, clippy::cast_precision_loss)]
    let n = (x.len() as f64 / step) as usize;
    (0..n)
        .map(|i| {
            #[allow(clippy::cast_precision_loss)]
            let p = i as f64 * step;
            #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
            let j = (p as usize).min(x.len() - 1);
            #[allow(clippy::cast_possible_truncation)]
            let t = (p - p.floor()) as f32;
            x[j] + (x[(j + 1).min(x.len() - 1)] - x[j]) * t
        })
        .collect()
}

// ---- rendering (audio thread, or the stand-in clock) ----

/// Fills `out` (mono, device rate) from the queue in order and records where each utterance went on
/// the device timeline. Later utterances wait until the one before has all its audio.
fn render(st: &mut State, out: &mut [f32]) {
    let base = st.rendered;
    let device_rate = f64::from(st.device_rate);
    let volume = st.volume;
    let mut i = 0;
    for u in &mut st.queue {
        if i == out.len() {
            break;
        }
        if u.rate == 0 {
            if u.stream_done {
                continue; // nothing to play (failed or empty stream)
            }
            break; // waiting for its first audio
        }
        let step = f64::from(u.rate) / device_rate;
        let (start_i, start_pos) = (i, u.pos);
        let len = u.samples.len();
        while i < out.len() {
            #[allow(clippy::cast_precision_loss)]
            let flen = len as f64;
            // interpolation needs the next sample, unless no more are coming
            if u.pos >= flen || (!u.stream_done && u.pos + 1.0 >= flen) {
                break;
            }
            #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
            let j = u.pos as usize;
            #[allow(clippy::cast_possible_truncation)]
            let t = (u.pos - u.pos.floor()) as f32;
            let (a, b) = (u.samples[j], u.samples[(j + 1).min(len - 1)]);
            out[i] = (a + (b - a) * t) * volume;
            i += 1;
            u.pos += step;
        }
        if i > start_i {
            let global = base + (start_i as u64);
            let frames = (i - start_i) as u64;
            match u.segments.last_mut() {
                Some(last) if last.global + last.frames == global => last.frames += frames,
                _ => u.segments.push(Segment { global, offset: start_pos, frames, step }),
            }
        }
        if !u.fully_rendered() {
            break;
        }
    }
    out[i..].fill(0.0);
    st.rendered += out.len() as u64;
}

/// The device frame being heard now (accounts for the output's latency).
fn heard(st: &State) -> u64 {
    if st.output != Output::Running {
        return st.rendered;
    }
    #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
    let since = (st.callback_at.elapsed().as_secs_f64() * f64::from(st.device_rate)) as u64;
    (st.callback_frames + since).min(st.rendered).saturating_sub(st.latency_frames)
}

/// Progress, start, finish and level, from what's being heard.
fn tick(inner: &Inner) {
    let _emitting = lock(&inner.emitting);
    let mut events = Vec::new();
    let became_idle;
    {
        let mut st = lock(&inner.state);
        let heard = heard(&st);
        while let Some(head) = st.queue.front_mut() {
            let position = head.position(heard);
            if !head.started && head.segments.first().is_some_and(|s| heard >= s.global) {
                head.started = true;
                events.push(AudioEvent::SpeechStarted(head.id));
            }
            let chars = head.chars_at(position);
            if chars > head.reported {
                head.reported = chars;
                events.push(AudioEvent::SpeechProgress { id: head.id, chars });
            }
            if !(head.fully_rendered() && head.end().is_none_or(|end| heard >= end)) {
                break;
            }
            let u = st.queue.pop_front().expect("head");
            if u.reported < u.char_count {
                events.push(AudioEvent::SpeechProgress { id: u.id, chars: u.char_count });
            }
            events.push(AudioEvent::SpeechDone(u.id));
        }
        if let Some(level) = update_level(&mut st, heard) {
            events.push(AudioEvent::OutputLevel(level));
        }
        became_idle = st.queue.is_empty() && st.playing;
        if became_idle {
            st.playing = false;
            st.idle_deadline = Some(Instant::now() + Duration::from_secs(2));
        }
    }
    if became_idle {
        inner.idle.notify_all();
    }
    for e in events {
        (inner.sink)(e);
    }
}

/// RMS around what's heard, mapped like the mic meter, smoothed; Some when the UI should update.
fn update_level(st: &mut State, heard: u64) -> Option<f32> {
    let mut rms = 0.0_f32;
    if let Some(head) = st.queue.front().filter(|h| !h.samples.is_empty()) {
        // ±512 frames at 48 kHz, in the utterance's own rate
        let half = (head.rate as usize * 512 / 48_000).max(1);
        #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
        let center = head.position(heard) as usize;
        let (lo, hi) = (center.saturating_sub(half), (center + half).min(head.samples.len()));
        if hi > lo {
            #[allow(clippy::cast_precision_loss)]
            let mean = head.samples[lo..hi].iter().map(|s| s * s).sum::<f32>() / (hi - lo) as f32;
            rms = mean.sqrt();
        }
    }
    let target = if rms > 0.0 { super::level(rms) } else { 0.0 };
    st.smoothed = st.smoothed * 0.5 + target * 0.5;
    if st.smoothed < 0.01 {
        st.smoothed = 0.0;
    }
    if (st.smoothed - st.level).abs() > 0.01 || (st.smoothed == 0.0 && st.level != 0.0) {
        st.level = st.smoothed;
        return Some(st.level);
    }
    None
}

// ---- the output thread ----

fn ensure_running(inner: &Arc<Inner>) {
    {
        let mut st = lock(&inner.state);
        if st.thread_alive {
            return;
        }
        st.thread_alive = true;
        st.output = Output::Starting;
    }
    let inner = Arc::clone(inner);
    let spawned = std::thread::Builder::new().name("heydecent-speech".into()).spawn(move || run_output(&inner));
    if spawned.is_err() {
        // no thread: nothing will ever drain the queue, so don't pretend
        eprintln!("heydecent: speech output thread didn't start");
    }
}

fn run_output(inner: &Arc<Inner>) {
    let mut stream = open_or_fail(inner);
    let mut last = Instant::now();
    let mut scratch: Vec<f32> = Vec::new();
    loop {
        std::thread::sleep(TICK);
        {
            let mut st = lock(&inner.state);
            if st.reopen {
                st.reopen = false;
                drop(st);
                drop(stream.take());
                stream = open_or_fail(inner);
                st = lock(&inner.state);
            }
            // no device: a clock plays the queue silently
            if st.output == Output::Failed {
                #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
                let frames = (last.elapsed().as_secs_f64() * f64::from(st.device_rate)) as usize;
                scratch.resize(frames, 0.0);
                render(&mut st, &mut scratch);
            }
            last = Instant::now();
        }
        tick(inner);
        let mut st = lock(&inner.state);
        if st.queue.is_empty() && st.idle_deadline.is_some_and(|d| Instant::now() >= d) {
            st.output = Output::Stopped;
            st.thread_alive = false;
            st.idle_deadline = None;
            st.smoothed = 0.0;
            st.level = 0.0;
            break;
        }
    }
    drop(stream);
}

fn open_or_fail(inner: &Arc<Inner>) -> Option<cpal::Stream> {
    let opened = if inner.virtual_only { Err(String::new()) } else { open(inner) };
    let mut st = lock(&inner.state);
    match opened {
        Ok((stream, rate)) => {
            st.output = Output::Running;
            st.device_rate = rate;
            st.callback_frames = st.rendered;
            st.callback_at = Instant::now();
            Some(stream)
        }
        Err(why) => {
            if !why.is_empty() {
                eprintln!("heydecent: speakers: {why}");
            }
            st.output = Output::Failed;
            st.device_rate = VIRTUAL_RATE;
            st.latency_frames = 0;
            None
        }
    }
}

fn open(inner: &Arc<Inner>) -> Result<(cpal::Stream, u32), String> {
    let device = cpal::default_host().default_output_device().ok_or("no speakers or headphones are connected")?;
    let config = device.default_output_config().map_err(|e| e.to_string())?;
    let rate = config.sample_rate();
    lock(&inner.state).device_rate = rate;
    let stream = match config.sample_format() {
        SampleFormat::F32 => output::<f32>(&device, &config, inner),
        SampleFormat::I16 => output::<i16>(&device, &config, inner),
        SampleFormat::I32 => output::<i32>(&device, &config, inner),
        SampleFormat::U16 => output::<u16>(&device, &config, inner),
        other => return Err(format!("unknown sample format {other}")),
    }
    .map_err(|e| e.to_string())?;
    stream.play().map_err(|e| e.to_string())?;
    Ok((stream, rate))
}

fn output<T>(device: &cpal::Device, config: &cpal::SupportedStreamConfig, inner: &Arc<Inner>) -> Result<cpal::Stream, cpal::Error>
where
    T: SizedSample + FromSample<f32>,
{
    let channels = usize::from(config.channels()).max(1);
    let rate = f64::from(config.sample_rate());
    let data_inner = Arc::clone(inner);
    let error_inner = Arc::clone(inner);
    let mut mono: Vec<f32> = Vec::new();
    device.build_output_stream::<T, _, _>(
        config.config(),
        move |data: &mut [T], info: &cpal::OutputCallbackInfo| {
            let frames = data.len() / channels;
            mono.resize(frames, 0.0);
            {
                let mut st = lock(&data_inner.state);
                let ts = info.timestamp();
                #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
                let latency = (ts.playback.duration_since(ts.callback).as_secs_f64() * rate) as u64;
                st.latency_frames = latency;
                st.callback_frames = st.rendered;
                st.callback_at = Instant::now();
                render(&mut st, &mut mono);
            }
            for (frame, &s) in data.chunks_mut(channels).zip(&mono) {
                frame.fill(T::from_sample(s));
            }
        },
        move |e: cpal::Error| {
            // the default device is followed by cpal itself; anything else: open the output again
            if e.kind() != cpal::ErrorKind::DeviceChanged {
                eprintln!("heydecent: speakers: {e}");
                lock(&error_inner.state).reopen = true;
            }
        },
        None,
    )
}

// ---- at most two syntheses at a time, first come first served ----

#[derive(Default)]
struct Gate {
    state: Mutex<GateState>,
    changed: Condvar,
}

#[derive(Default)]
struct GateState {
    in_use: usize,
    next: u64,
    waiting: VecDeque<u64>,
}

struct Permit<'a>(&'a Gate);

impl Gate {
    /// Waits for a slot in arrival order; None if `cancel` is raised first.
    fn acquire(&self, cancel: &AtomicBool) -> Option<Permit<'_>> {
        let mut st = lock(&self.state);
        let ticket = st.next;
        st.next += 1;
        st.waiting.push_back(ticket);
        loop {
            if cancel.load(Ordering::SeqCst) {
                st.waiting.retain(|&t| t != ticket);
                self.changed.notify_all();
                return None;
            }
            if st.in_use < SYNTH_LIMIT && st.waiting.front() == Some(&ticket) {
                st.waiting.pop_front();
                st.in_use += 1;
                self.changed.notify_all();
                return Some(Permit(self));
            }
            st = self.changed.wait_timeout(st, Duration::from_millis(50)).unwrap_or_else(std::sync::PoisonError::into_inner).0;
        }
    }
}

impl Drop for Permit<'_> {
    fn drop(&mut self) {
        lock(&self.0.state).in_use -= 1;
        self.0.changed.notify_all();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use elevenlabs::CharTiming;

    fn recorder() -> (Sink, Arc<Mutex<Vec<AudioEvent>>>) {
        let events = Arc::new(Mutex::new(Vec::new()));
        let e = Arc::clone(&events);
        (super::super::sink(move |ev| lock(&e).push(ev)), events)
    }

    fn utterance(rate: u32, samples: usize, chars: usize) -> Utterance {
        Utterance {
            id: 1,
            char_count: chars,
            rate,
            samples: vec![0.0; samples],
            char_starts: Vec::new(),
            stream_done: false,
            cancel: Arc::default(),
            pos: 0.0,
            segments: Vec::new(),
            reported: 0,
            started: false,
        }
    }

    #[test]
    fn reading_pace_and_reveal() {
        assert!((reading_time("one two three") - 0.39).abs() < 1e-9);
        assert_eq!(reading_time(&"word ".repeat(200)), 4.0);
        assert_eq!(revealed("Sure, here it is.", 0, 10), "");
        assert_eq!(revealed("Sure, here it is.", 3, 10), "Sure, here"); // 4 words × 0.3, rounded up
        assert_eq!(revealed("Sure, here it is.", 99, 10), "Sure, here it is.");
    }

    #[test]
    fn progress_follows_timings_or_estimates() {
        let mut u = utterance(24_000, 24_000, 5);
        u.char_starts = vec![0.0, 0.1, 0.2, 0.5, 0.9];
        assert_eq!(u.chars_at(0.0), 1);
        assert_eq!(u.chars_at(0.25 * 24_000.0), 3);
        assert_eq!(u.chars_at(24_000.0), 5);
        // no timings: ~14 chars/s until the length is known, then proportional to the real length
        let mut v = utterance(24_000, 12_000, 28); // 0.5 s so far; estimate says 2 s
        assert_eq!(v.chars_at(12_000.0), 7);
        v.stream_done = true;
        assert_eq!(v.chars_at(12_000.0), 28);
        assert_eq!(v.chars_at(6_000.0), 14);
    }

    #[test]
    fn rendering_maps_the_device_timeline_back() {
        let mut st = State::new();
        let mut a = utterance(24_000, 240, 1);
        a.stream_done = true;
        let mut b = utterance(24_000, 100, 1);
        b.id = 2;
        st.queue.push_back(a);
        st.queue.push_back(b);
        let mut out = vec![0.0; 600];
        render(&mut st, &mut out);
        // a: 240 samples at half the device rate → 480 frames; then b's 100 (not done: holds its last one)
        assert!(st.queue[0].fully_rendered());
        assert_eq!(st.queue[0].segments, vec![Segment { global: 0, offset: 0.0, frames: 480, step: 0.5 }]);
        assert_eq!(st.queue[0].end(), Some(480));
        assert_eq!(st.queue[1].segments[0].global, 480);
        assert_eq!(st.queue[1].position(500), 10.0);
        assert_eq!(st.queue[0].position(100), 50.0);
        render(&mut st, &mut out); // b carries on seamlessly, then runs dry
        assert_eq!(st.queue[1].segments.len(), 1);
        let before = st.queue[1].pos;
        st.queue[1].samples.extend([0.0; 50]);
        render(&mut st, &mut out); // after the gap: a new segment
        assert_eq!(st.queue[1].segments.len(), 2);
        assert_eq!(st.queue[1].segments[1].global, 1200);
        assert_eq!(st.queue[1].segments[1].offset, before);
    }

    #[test]
    fn plays_in_order_with_progress_and_stops_clean() {
        let (sink, events) = recorder();
        let player = Player::without_device(sink);
        let text1 = "First one.";
        let feed1 = player.play(1, text1);
        let feed2 = player.play(2, "Then two.");
        let feed3 = player.play(3, "Failed.");
        // 2 arrives first and in pieces; 1 has timings; 3 never gets audio
        feed2.push(silence(0.1));
        feed2.push(silence(0.1));
        drop(feed2);
        let timings: Vec<CharTiming> =
            text1.chars().enumerate().map(|(i, ch)| CharTiming { ch, start: i as f64 * 0.02, end: (i + 1) as f64 * 0.02 }).collect();
        feed1.push(TtsChunk { pcm: vec![1000; 24_000 / 4], rate: 24_000, timings });
        drop(feed1);
        drop(feed3);
        assert!(player.is_playing());
        assert!(player.wait_idle(Duration::from_secs(5)));
        let ev = lock(&events).clone();
        let done: Vec<u64> = ev.iter().filter_map(|e| if let AudioEvent::SpeechDone(id) = e { Some(*id) } else { None }).collect();
        assert_eq!(done, vec![1, 2, 3]);
        let last_progress = |id| ev.iter().rev().find_map(|e| match e { AudioEvent::SpeechProgress { id: i, chars } if *i == id => Some(*chars), _ => None });
        assert_eq!(last_progress(1), Some(text1.chars().count()));
        assert_eq!(last_progress(2), Some(9));
        assert_eq!(last_progress(3), Some(7));
        assert!(ev.contains(&AudioEvent::SpeechStarted(1)));
        assert!(ev.iter().any(|e| matches!(e, AudioEvent::OutputLevel(l) if *l > 0.05)));
        // progress for 1 only grows and some of it came before the end
        let p1: Vec<usize> = ev.iter().filter_map(|e| match e { AudioEvent::SpeechProgress { id: 1, chars } => Some(*chars), _ => None }).collect();
        assert!(p1.windows(2).all(|w| w[0] < w[1]) && p1.len() > 2, "{p1:?}");

        // stop mid-utterance: fast, and nothing about it fires afterwards
        lock(&events).clear();
        let feed = player.play(4, "This one is long enough to still be talking.");
        feed.push(silence(2.0));
        std::thread::sleep(Duration::from_millis(150));
        let at = Instant::now();
        player.stop();
        assert!(at.elapsed() < Duration::from_millis(20));
        let n = lock(&events).len();
        feed.push(silence(1.0));
        drop(feed);
        std::thread::sleep(Duration::from_millis(200));
        assert_eq!(lock(&events).len(), n);
        assert!(!player.is_playing());
        assert!(!lock(&events).iter().any(|e| matches!(e, AudioEvent::SpeechDone(4))));
    }

    #[test]
    fn silent_voice_reveals_at_reading_pace() {
        let (sink, events) = recorder();
        let player = Player::without_device(sink);
        let started = Instant::now();
        player.say(7, "", "two words", true, &VoiceSettings::default());
        assert!(player.wait_idle(Duration::from_secs(3)));
        let took = started.elapsed().as_secs_f64();
        assert!(took >= reading_time("two words") - 0.01 && took < 1.0, "{took}");
        assert!(lock(&events).contains(&AudioEvent::SpeechProgress { id: 7, chars: 9 }));
    }

    #[test]
    fn gate_lets_two_through_in_order() {
        let gate = Arc::new(Gate::default());
        let never = AtomicBool::new(false);
        let a = gate.acquire(&never).unwrap();
        let _b = gate.acquire(&never).unwrap();
        let order = Arc::new(Mutex::new(Vec::new()));
        let mut handles = Vec::new();
        for i in 0..3 {
            let (gate, order) = (Arc::clone(&gate), Arc::clone(&order));
            handles.push(std::thread::spawn(move || {
                let never = AtomicBool::new(false);
                let _p = gate.acquire(&never).unwrap();
                lock(&order).push(i);
                std::thread::sleep(Duration::from_millis(20));
            }));
            std::thread::sleep(Duration::from_millis(30)); // queue them in order
        }
        assert!(lock(&order).is_empty());
        drop(a);
        for h in handles {
            h.join().unwrap();
        }
        assert_eq!(*lock(&order), vec![0, 1, 2]);
        let cancelled = AtomicBool::new(true);
        let _c = gate.acquire(&never).unwrap();
        assert!(gate.acquire(&cancelled).is_none());
    }

    #[test]
    fn voice_choice() {
        assert_eq!(choose_voice(Some("sk_1"), false), Voice::ElevenLabs { key: "sk_1".into() });
        assert_eq!(choose_voice(Some("sk_1"), true), Voice::Mock);
        assert_eq!(choose_voice(Some("  "), false), Voice::Off);
        assert_eq!(choose_voice(None, false), Voice::Off);
        assert!(!VoiceSettings::default().can_speak());
    }

    /// The real speakers, quietly: `cargo test -- --ignored`.
    #[test]
    #[ignore = "opens the speakers"]
    fn speakers_start_fast_when_warm() {
        let (sink, events) = recorder();
        let player = Player::new(sink);
        player.set_volume(0.1);
        let warm = Instant::now();
        player.warm_up();
        while !player.is_output_ready() && warm.elapsed() < Duration::from_secs(3) {
            std::thread::sleep(Duration::from_millis(2));
        }
        println!("output open after {} ms", warm.elapsed().as_millis());
        std::thread::sleep(Duration::from_millis(300)); // steady state: the device is already playing silence
        let feed = player.play(1, "tone");
        let start = Instant::now();
        let tone: Vec<i16> = (0..12_000).map(|i| ((i as f64 * 440.0 * std::f64::consts::TAU / 24_000.0).sin() * 6000.0) as i16).collect();
        feed.push(TtsChunk { pcm: tone, rate: 24_000, timings: Vec::new() });
        drop(feed);
        while !lock(&events).contains(&AudioEvent::SpeechStarted(1)) && start.elapsed() < Duration::from_secs(2) {
            std::thread::sleep(Duration::from_millis(1));
        }
        println!("first chunk → heard (incl. device latency, 33 ms tick) in {} ms", start.elapsed().as_millis());
        assert!(player.wait_idle(Duration::from_secs(5)));
    }
}
