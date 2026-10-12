//! Voice and ears: microphone capture, speech to text, ElevenLabs speech, playback in sync with the
//! bubble, and typing dictated text. A port of the Mac app's `Audio/` and voice/ears providers.
//! No Slint here: everything reports through an [`AudioEvent`] sink the UI wraps in
//! `slint::invoke_from_event_loop`. See README.md in this folder.
#![allow(dead_code)] // the app wires this in separately

pub mod capture;
pub mod elevenlabs;
pub mod insert;
pub mod mock;
pub mod player;
pub mod stt;
mod winspeech;

use std::sync::{Arc, OnceLock};
use std::time::Duration;

/// Everything the audio side tells the UI. Delivered on audio/worker threads, in order per source.
#[derive(Clone, Debug, PartialEq)]
pub enum AudioEvent {
    /// Microphone level 0…1 (smoothed), ~30 times a second while capturing.
    MicLevel(f32),
    /// Speech output level 0…1 (smoothed), for the notch "Speaking" bars.
    OutputLevel(f32),
    /// Live transcript so far (finals + current guess), while listening.
    Partial(String),
    /// The finished transcript (from [`stt::Listening::finish_in_background`]).
    Final(String),
    /// An utterance's first audio is being heard.
    SpeechStarted(u64),
    /// Characters of an utterance's text spoken so far (only ever grows).
    SpeechProgress { id: u64, chars: usize },
    /// An utterance finished playing (or was skipped after a failure).
    SpeechDone(u64),
    /// The voice was turned off for this key (bad key, no credits…): show it in Settings.
    VoiceBroken { provider: String, message: String },
    /// Something the user should read (already in words).
    Error(String),
}

/// Where events go. Called from audio and worker threads; keep it cheap (post to the UI thread).
pub type Sink = Arc<dyn Fn(AudioEvent) + Send + Sync>;

/// Wraps a closure as a [`Sink`].
pub fn sink(f: impl Fn(AudioEvent) + Send + Sync + 'static) -> Sink {
    Arc::new(f)
}

/// Port of `ProviderError`; `user_message` is what the bubble says.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ProviderError {
    MissingKey,
    Unauthorized,
    Forbidden,
    RateLimited,
    Overloaded,
    BadRequest(String),
    Server(u16, String),
    Network(String),
    Unavailable(String),
    Cancelled,
}

impl ProviderError {
    pub fn user_message(&self) -> String {
        match self {
            Self::MissingKey => "i need an API key for that. add one in Settings → Models & Keys".into(),
            Self::Unauthorized => "that API key didn't work. check it in Settings → Models & Keys".into(),
            Self::Forbidden => "that API key isn't allowed to do this. check its permissions".into(),
            Self::RateLimited => "slow down a sec, i'm being rate limited. try again in a moment".into(),
            Self::Overloaded => "the model is busy right now. try again in a moment".into(),
            Self::BadRequest(m) => format!("the request didn't go through: {m}"),
            Self::Server(code, _) => format!("the service hiccuped ({code}). try again"),
            Self::Network(_) => "i can't reach the internet right now".into(),
            Self::Unavailable(m) => m.clone(),
            Self::Cancelled => String::new(),
        }
    }

    /// Generic status → error mapping shared by the providers (they special-case on top of this).
    pub fn from_status(status: u16, message: &str) -> Self {
        match status {
            400 | 404 | 413 | 422 => Self::BadRequest(message.into()),
            401 => Self::Unauthorized,
            403 => Self::Forbidden,
            429 => Self::RateLimited,
            503 | 529 => Self::Overloaded,
            _ => Self::Server(status, message.into()),
        }
    }

    /// Worth one quick retry (busy server or a dropped connection).
    pub fn is_retryable(&self) -> bool {
        matches!(self, Self::Overloaded | Self::Network(_))
    }
}

/// Result of checking an API key.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum KeyCheck {
    Valid,
    /// Works but restricted (e.g. text to speech only). Still usable.
    ValidRestricted(String),
    Invalid(String),
    Unreachable(String),
}

impl KeyCheck {
    pub fn is_usable(&self) -> bool {
        matches!(self, Self::Valid | Self::ValidRestricted(_))
    }
}

/// Meter level for an RMS: clamp((20·log10(rms) + 50) / 40, 0, 1), as the Mac app and `mic.rs`.
pub fn level(rms: f32) -> f32 {
    ((20.0 * rms.max(0.000_01).log10() + 50.0) / 40.0).clamp(0.0, 1.0)
}

/// The one HTTP agent every provider request goes through, so a connection opened by
/// [`preconnect`] is reused by the request that follows (keep-alive pool).
pub(crate) fn http() -> ureq::Agent {
    static AGENT: OnceLock<ureq::Agent> = OnceLock::new();
    AGENT
        .get_or_init(|| {
            ureq::Agent::config_builder()
                .timeout_connect(Some(Duration::from_secs(10)))
                .timeout_global(Some(Duration::from_secs(30)))
                .max_idle_age(Duration::from_secs(90))
                .http_status_as_error(false) // the body of a refusal says why
                .user_agent("HeyDecent/1.0 (Windows)")
                .build()
                .into()
        })
        .clone()
}

/// Maps a transport error to a [`ProviderError`].
pub(crate) fn net_error(e: &ureq::Error) -> ProviderError {
    ProviderError::Network(e.to_string())
}

/// Opens a pooled connection to `origin` without caring about the answer (fire and forget).
pub(crate) fn warm(origin: &'static str) {
    std::thread::spawn(move || {
        if let Ok(mut r) = http().head(origin).call() {
            r.body_mut().read_to_vec().ok(); // to the end, so the connection goes back to the pool
        }
    });
}

/// Called as the talk keys go down: opens the speakers and the TLS connections the turn will use,
/// so the reply's first audio doesn't wait for a device or a handshake. Mocked providers: nothing.
pub fn preconnect(player: &player::Player, voice_key: Option<&str>, groq_key: Option<&str>) {
    player.warm_up();
    if voice_key.is_some() {
        elevenlabs::preconnect();
    }
    if groq_key.is_some() {
        stt::groq_preconnect();
    }
}

/// `%APPDATA%\HeyDecent\<name>`.
pub(crate) fn app_file(name: &str) -> Option<std::path::PathBuf> {
    std::env::var_os("APPDATA").map(|d| std::path::Path::new(&d).join("HeyDecent").join(name))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn level_mapping() {
        assert_eq!(level(0.0), 0.0);
        assert!((level(0.1) - 0.75).abs() < 1e-6); // -20 dB
        assert_eq!(level(1.0), 1.0);
    }

    #[test]
    fn status_mapping() {
        assert_eq!(ProviderError::from_status(401, ""), ProviderError::Unauthorized);
        assert_eq!(ProviderError::from_status(529, ""), ProviderError::Overloaded);
        assert_eq!(ProviderError::from_status(422, "x"), ProviderError::BadRequest("x".into()));
        assert_eq!(ProviderError::from_status(500, "x"), ProviderError::Server(500, "x".into()));
        assert!(ProviderError::Network(String::new()).is_retryable());
        assert!(!ProviderError::Unauthorized.is_retryable());
    }
}
