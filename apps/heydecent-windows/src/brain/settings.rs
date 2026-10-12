//! Which provider, model and voice the user picked, and the memory/agents/control settings, persisted in
//! `%APPDATA%\HeyDecent\settings.json` under the Mac app's UserDefaults keys (ProviderSettings,
//! Compactor, AgentRunner, ControlSettings). Secrets never live here; see `keystore`.

use super::{LlmModel, anthropic, keystore};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use std::collections::BTreeMap;
use std::sync::Mutex;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ControlMode {
    /// Only shows and tells.
    Off,
    /// Asks before it acts.
    Ask,
    /// Asks only for risky steps.
    #[default]
    Auto,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct CustomVoice {
    pub id: String,
    pub name: String,
    #[serde(default = "custom")]
    pub detail: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Settings {
    #[serde(rename = "providers.brain", default = "anthropic_id")]
    pub brain: String,
    /// Model per brain provider.
    #[serde(rename = "providers.brainModels", default)]
    pub brain_models: BTreeMap<String, String>,
    #[serde(rename = "providers.voice", default = "elevenlabs")]
    pub voice: String,
    /// Voice per voice provider.
    #[serde(rename = "providers.voiceChoices", default)]
    pub voice_choices: BTreeMap<String, String>,
    /// Speech model per voice provider.
    #[serde(rename = "providers.voiceModels", default)]
    pub voice_models: BTreeMap<String, String>,
    /// Voices the user added by id, per voice provider.
    #[serde(rename = "providers.customVoices", default)]
    pub custom_voices: BTreeMap<String, Vec<CustomVoice>>,
    #[serde(rename = "providers.speed", default = "one")]
    pub speech_speed: f64,
    #[serde(rename = "providers.ears", default = "windows_speech")]
    pub ears: String,
    /// Words to spell right (names, jargon); biases speech recognition and the brain.
    #[serde(rename = "providers.vocabulary", default)]
    pub vocabulary: Vec<String>,
    /// "Demo responses": the in-process mock APIs even when keys exist. See `force_mock()`.
    #[serde(rename = "providers.forceMock", default)]
    pub force_mock: bool,
    /// Compact when the prompt passes this share of the model's context window (2…80).
    #[serde(rename = "memory.compactPercent", default = "ten")]
    pub compact_percent: f64,
    /// The model agents run on.
    #[serde(rename = "agents.model", default = "agents_model")]
    pub agents_model: String,
    #[serde(rename = "control.mode", default)]
    pub control_mode: ControlMode,
    /// The user's own rules for using their PC, added to the built-in ones.
    #[serde(rename = "control.instructions", default)]
    pub control_instructions: String,
    /// Most actions in one answer (3…25).
    #[serde(rename = "control.maxSteps", default = "twelve")]
    pub control_max_steps: u32,
    /// Allowed to move the real pointer for a click it can't do otherwise.
    #[serde(rename = "control.moveMouse", default = "yes")]
    pub control_move_mouse: bool,
    /// Keys other parts of the app keep here, preserved as they are.
    #[serde(flatten)]
    pub other: Map<String, Value>,
}

fn custom() -> String {
    "Custom".into()
}
fn anthropic_id() -> String {
    "anthropic".into()
}
fn elevenlabs() -> String {
    "elevenlabs".into()
}
fn windows_speech() -> String {
    "windows-speech".into()
}
fn agents_model() -> String {
    "claude-sonnet-5-5".into()
}
fn one() -> f64 {
    1.0
}
fn ten() -> f64 {
    10.0
}
fn twelve() -> u32 {
    12
}
fn yes() -> bool {
    true
}

impl Default for Settings {
    fn default() -> Self {
        serde_json::from_str("{}").expect("every field has a default")
    }
}

/// Providers that take an API key (the rest run on device).
pub const KEYED: [&str; 3] = ["anthropic", "elevenlabs", "groq"];

impl Settings {
    /// Mocks forced by the setting or the `-mockAPI` launch argument (which isn't saved).
    pub fn force_mock(&self) -> bool {
        self.force_mock || std::env::args().any(|a| a == "-mockAPI")
    }

    /// The brain model the user picked, or the default if the pick is gone.
    pub fn brain_model(&self) -> &'static LlmModel {
        let id = self.brain_models.get("anthropic").map_or(anthropic::DEFAULT_MODEL, String::as_str);
        anthropic::config(id).or_else(|| anthropic::config(anthropic::DEFAULT_MODEL)).map(|c| &c.model).expect("default model")
    }

    /// True when calls to this provider go to the in-process mock instead of the real API.
    pub fn uses_mock(&self, provider: &str) -> bool {
        KEYED.contains(&provider) && (self.force_mock() || !keystore::has_key(provider))
    }

    /// The key to send, or None when the provider is mocked.
    pub fn key(&self, provider: &str) -> Option<String> {
        if self.uses_mock(provider) { None } else { keystore::key(provider) }
    }

    /// The voice can be used: it has a key (or needs none), or mocks are forced. Without one, replies
    /// show as text in the bubble instead of being spoken.
    pub fn voice_available(&self) -> bool {
        !KEYED.contains(&self.voice.as_str()) || self.force_mock() || keystore::has_key(&self.voice)
    }
}

static SETTINGS: Mutex<Option<Settings>> = Mutex::new(None);

fn path() -> std::path::PathBuf {
    super::data_dir().join("settings.json")
}

/// The current settings (read from disk on first use).
pub fn get() -> Settings {
    let mut s = SETTINGS.lock().unwrap();
    s.get_or_insert_with(|| std::fs::read(path()).ok().and_then(|d| serde_json::from_slice(&d).ok()).unwrap_or_default()).clone()
}

/// Changes the settings and saves them.
pub fn update(change: impl FnOnce(&mut Settings)) {
    let mut current = get();
    change(&mut current);
    if let Ok(json) = serde_json::to_vec_pretty(&current) {
        super::write_atomic(&path(), &json).ok();
    }
    *SETTINGS.lock().unwrap() = Some(current);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn defaults_and_unknown_keys() {
        let s: Settings = serde_json::from_str(r#"{"providers.vocabulary":["Tanvir"],"voice.broken":{"x":"y"},"memory.compactPercent":25}"#).unwrap();
        assert!(s.brain == "anthropic" && s.speech_speed == 1.0 && s.compact_percent == 25.0 && s.control_mode == ControlMode::Auto);
        assert!(s.agents_model == "claude-sonnet-5-5" && s.control_max_steps == 12 && s.vocabulary == ["Tanvir"]);
        assert_eq!(s.brain_model().id, "claude-haiku-5-5");
        let back = serde_json::to_value(&s).unwrap();
        assert!(back["voice.broken"]["x"] == "y" && back["control.mode"] == "auto", "{back}");
    }
}
