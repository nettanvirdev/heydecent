//! The real assistant behind the UI: the host side of macOS Brain.swift plus AppState's voice flows. Talk
//! keys → microphone and ears → the brain → speech with the bubble in sync → marks drawn as their sentence
//! plays. Everything here runs on the UI thread; the brain and audio post their events back to it.

use super::{App, after, with};
use crate::audio::capture::{Capture, SYSTEM_DEFAULT};
use crate::audio::player::{self, Player, VoiceSettings};
use crate::audio::stt::{self, Listening};
use crate::audio::{self, AudioEvent, elevenlabs};
use crate::brain::prompt::TurnMode;
use crate::brain::{self, Brain, BrainEvent, Bubble, PointTag, Shape, Shot, Skill, ToolDef, ToolResult, TurnHost, TurnTools, keystore, settings};
use crate::control::{Control, Cue, Hooks, capture};
use crate::cursor::Mode;
use crate::marks::{Mark, Rect};
use crate::tools::{AgentTool, ToolRegistry};
use crate::ui::{self, Phase, Voice};
use serde_json::Value;
use std::collections::{HashMap, HashSet};
use std::sync::{Arc, Mutex};

/// Runs `f` on the app, on the UI thread (from any thread).
pub(super) fn post(f: impl FnOnce(&mut App) + Send + 'static) {
    slint::invoke_from_event_loop(move || {
        with(f);
    })
    .ok();
}

/// The brain's view of the app: the screen, the PC and the user's tools and skills.
pub struct Host {
    tools: ToolRegistry,
    pub control: Arc<Control>,
    /// The screen grabbed as the talk keys went down (finished when the turn needs it).
    raw: Mutex<Option<std::thread::JoinHandle<Option<capture::Raw>>>>,
    /// The loop the user drew while talking (overlay points), drawn into the shot.
    drawn: Mutex<Vec<(f64, f64)>>,
}

impl Host {
    /// Talk keys down: grab the screen now, so the answer doesn't wait for it.
    fn grab_early(&self, scale: f64) {
        *lock(&self.raw) = Some(std::thread::spawn(move || capture::grab(scale)));
    }
}

fn lock<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(std::sync::PoisonError::into_inner)
}

fn def(t: AgentTool) -> ToolDef {
    ToolDef {
        server_id: t.server_id,
        server_name: t.server_name,
        name: t.name,
        qualified_name: t.qualified_name,
        description: t.description,
        input_schema: t.input_schema,
        read_only: t.read_only,
    }
}

impl TurnHost for Host {
    fn screenshot(&self) -> Option<Shot> {
        let drawn = std::mem::take(&mut *lock(&self.drawn));
        let early = lock(&self.raw).take().and_then(|h| h.join().ok().flatten());
        match early {
            Some(raw) => capture::finalize(raw, &drawn),
            None => self.control.screenshot(&drawn),
        }
    }

    fn begin_turn(&self, text: &str, shot: Option<&Shot>) -> TurnTools {
        let (pc, control) = self.control.begin_turn(text, shot);
        let mut tools: Vec<ToolDef> = self.tools.ready_tools().into_iter().map(def).collect();
        tools.extend(pc);
        TurnTools { tools, summary: self.tools.summary(), control }
    }

    fn actions(&self) -> Vec<String> {
        self.control.actions()
    }

    fn latest_shot(&self) -> Option<Shot> {
        self.control.latest_shot()
    }

    fn agent_tools(&self) -> Vec<ToolDef> {
        self.tools.agent_tools().into_iter().map(def).collect()
    }

    fn skills(&self) -> Vec<Skill> {
        self.tools.skills().enabled_skills().into_iter().map(|s| Skill { name: s.name, description: s.description }).collect()
    }

    fn call_tool(&self, name: &str, input: &Value) -> ToolResult {
        if name.starts_with(crate::tools::BUILTIN_PREFIX) {
            // its own key presses mustn't look like the talk keys
            crate::platform::IGNORE_INJECTED.store(true, std::sync::atomic::Ordering::SeqCst);
            let result = self.control.call(name, input);
            crate::platform::IGNORE_INJECTED.store(false, std::sync::atomic::Ordering::SeqCst);
            return result;
        }
        let tool = self.tools.ready_tools().into_iter().find(|t| t.qualified_name == name).or_else(|| self.tools.agent_tools().into_iter().find(|t| t.qualified_name == name));
        let Some(tool) = tool else { return ToolResult::error(format!("There's no tool named {name}.")) };
        let r = self.tools.call(&tool, input);
        ToolResult { text: r.text, is_error: r.is_error, image: r.image }
    }
}

pub struct Live {
    pub brain: Arc<Brain>,
    /// What agents started from the UI work with.
    pub host: Arc<dyn TurnHost>,
    pub pc: Arc<Host>,
    pub tools: ToolRegistry,
    pub player: Player,
    pub capture: Capture,
    listening: Option<Listening>,
    /// The talk keys came up; the transcript is on its way.
    awaiting_final: bool,
    /// Why the ears failed this time, said instead of "didn't catch that".
    ears_error: Option<String>,
    /// The loop drawn while talking (screen DIPs).
    drawn: Vec<(f64, f64)>,
    bubble: Bubble,
    /// Sentences queued for speech and not finished.
    playing: HashSet<u64>,
    /// Marks waiting for their sentence to start playing.
    marks: HashMap<u64, Vec<(PointTag, Arc<Shot>)>>,
    /// The brain is done (ok, pointed): end the reply once speech is.
    ended: Option<(bool, bool)>,
    error: Option<String>,
    speak_aloud: bool,
    /// The tour step the turn belongs to, for its observer.
    turn_step: Option<i32>,
    /// After a fixed line has been said.
    then: Option<Box<dyn FnOnce(&mut App)>>,
    /// Probing the microphone from the setup card: a failure opens Windows' privacy page.
    pub mic_probe: bool,
    /// Dictating (hold Ctrl + Win, or hands-free).
    pub dictating: bool,
}

impl Live {
    pub fn new() -> Self {
        let sink = audio::sink(|e| post(move |a| a.audio_event(e)));
        let tools = ToolRegistry::app();
        tools.connect_idle();
        // the companion flies to where it acts and pulses where it clicks
        let cue = Arc::new(|cue: Cue| post(move |a| a.control_cue(cue)));
        let control = Arc::new(Control::new(1.0, Hooks { approve: None, cue: Some(cue) }));
        let pc = Arc::new(Host { tools: tools.clone(), control: control.clone(), raw: Mutex::new(None), drawn: Mutex::new(Vec::new()) });
        let host: Arc<dyn TurnHost> = pc.clone();
        // marks land on the real words and buttons: snapped here, on the brain's thread, before the UI draws them
        let brain = Brain::new(
            host.clone(),
            Box::new(move |e| {
                let e = match e {
                    BrainEvent::Mark { utterance, tag, shot } => BrainEvent::Mark { utterance, tag: control.snap(&tag, &shot), shot },
                    e => e,
                };
                post(move |a| a.brain_event(e));
            }),
        );
        stt::prepare(&ears());
        Self {
            brain,
            host,
            pc,
            tools,
            player: Player::new(sink.clone()),
            capture: Capture::new(sink),
            listening: None,
            awaiting_final: false,
            ears_error: None,
            drawn: Vec::new(),
            bubble: Bubble::default(),
            playing: HashSet::new(),
            marks: HashMap::new(),
            ended: None,
            error: None,
            speak_aloud: true,
            turn_step: None,
            then: None,
            mic_probe: false,
            dictating: false,
        }
    }
}

pub(super) fn ears() -> stt::Ears {
    let s = settings::get();
    stt::choose_ears(s.ears == "groq", keystore::key("groq").as_deref(), s.force_mock())
}

/// `ProviderSettings.voice` + `voiceChoice` + `voiceModel` + `speechSpeed`.
pub(super) fn voice_settings() -> VoiceSettings {
    let s = settings::get();
    VoiceSettings {
        voice: player::choose_voice(keystore::key(elevenlabs::PROVIDER_ID).as_deref(), s.force_mock()),
        voice_id: s.voice_choices.get(elevenlabs::PROVIDER_ID).cloned().unwrap_or_else(|| elevenlabs::DEFAULT_VOICE.into()),
        model_id: s.voice_models.get(elevenlabs::PROVIDER_ID).cloned().unwrap_or_else(|| elevenlabs::DEFAULT_MODEL.into()),
        speed: s.speech_speed,
    }
}

/// The loop the user drew, without the mouse travel before or after it (AppState.extractLoop): the
/// largest stretch of the path that comes back to where it started, else the whole path when it circles
/// around without quite closing. None for plain sweeps of the mouse.
pub fn extract_loop(path: &[(f64, f64)]) -> Option<Vec<(f64, f64)>> {
    if path.len() <= 8 {
        return None;
    }
    let d = |a: (f64, f64), b: (f64, f64)| (a.0 - b.0).hypot(a.1 - b.1);
    let mut cumulative = vec![0.0];
    for i in 1..path.len() {
        cumulative.push(cumulative[i - 1] + d(path[i], path[i - 1]));
    }
    let mut best: Option<(usize, usize, f64)> = None;
    for end in (8..path.len()).rev() {
        // the earliest point the path comes back to gives the biggest loop ending here
        if let Some(start) = (0..end - 8).find(|&s| d(path[end], path[s]) < 24.0) {
            let length = cumulative[end] - cumulative[start];
            if length > 120.0 && length > best.map_or(0.0, |b| b.2) {
                best = Some((start, end, length));
            }
        }
    }
    if let Some((start, end, _)) = best {
        let lp = &path[start..=end];
        let (w, h) = extent(lp);
        if w.min(h) > 18.0 {
            return Some(lp.to_vec());
        }
    }
    is_loop(path).then(|| path.to_vec())
}

fn extent(path: &[(f64, f64)]) -> (f64, f64) {
    let (mut x0, mut x1, mut y0, mut y1) = (f64::MAX, f64::MIN, f64::MAX, f64::MIN);
    for &(x, y) in path {
        (x0, x1, y0, y1) = (x0.min(x), x1.max(x), y0.min(y), y1.max(y));
    }
    (x1 - x0, y1 - y0)
}

/// A drawn path that roughly closes on itself, not just a sweep of the mouse (AppState.isLoop).
pub fn is_loop(path: &[(f64, f64)]) -> bool {
    let (Some(&first), Some(&last)) = (path.first(), path.last()) else { return false };
    if path.len() <= 8 {
        return false;
    }
    let (w, h) = extent(path);
    if w.min(h) <= 24.0 {
        return false; // a line, not a loop
    }
    // ends near where it started, relative to its size…
    if (last.0 - first.0).hypot(last.1 - first.1) < 0.45 * w.max(h) {
        return true;
    }
    // …or turns most of the way around its center
    let xs = path.iter().map(|p| p.0);
    let ys = path.iter().map(|p| p.1);
    let cx = (xs.clone().fold(f64::MIN, f64::max) + xs.fold(f64::MAX, f64::min)) / 2.0;
    let cy = (ys.clone().fold(f64::MIN, f64::max) + ys.fold(f64::MAX, f64::min)) / 2.0;
    let mut total = 0.0;
    for p in path.windows(2) {
        let mut d = (p[1].1 - cy).atan2(p[1].0 - cx) - (p[0].1 - cy).atan2(p[0].0 - cx);
        if d > std::f64::consts::PI {
            d -= std::f64::consts::TAU;
        } else if d < -std::f64::consts::PI {
            d += std::f64::consts::TAU;
        }
        total += d;
    }
    total.abs() > 1.5 * std::f64::consts::PI
}

/// Extra instructions for the brain during the hands-on tour.
fn tour_hint(step: Option<i32>) -> Option<String> {
    Some(
        match step? {
            1 => "Onboarding tour: they were asked to say hi or tell you their name. Greet them back warmly in one short sentence, using their name if they said it.",
            3 => "Onboarding tour: they asked you to find and draw something interesting on their screen. Pick one genuinely interesting or useful thing you can see, point at it with a tag, and say one short sentence about it.",
            4 => "Onboarding tour: they're trying circle-to-ask. Answer about what's inside the blue loop in one or two short sentences.",
            _ => "Onboarding tour in progress. Keep it to one short sentence.",
        }
        .into(),
    )
}

impl App {
    pub(super) fn tour_step_now(&self) -> Option<i32> {
        (self.phase == Phase::Tour).then_some(self.tour_step)
    }

    pub(super) fn input_name(&self) -> Option<String> {
        (self.input_device != SYSTEM_DEFAULT && self.input_device != "System default").then(|| self.input_device.clone())
    }

    // ── dictation (hold Ctrl + Win, or tap it twice for hands-free) ──────────

    pub(super) fn dictation_began(&mut self, hands_free: bool) {
        if self.phase != Phase::Main || self.live.dictating || !matches!(self.voice, Voice::Idle | Voice::Speaking) {
            return;
        }
        self.live.dictating = true;
        if hands_free {
            self.keyboard.hands_free = true;
        }
        self.cancel_turn();
        self.clear_annotation();
        self.set_cursor_mode(Mode::Listening);
        self.set_voice(Voice::Listening);
        if let Some(old) = self.live.listening.take() {
            old.cancel();
        }
        let s = settings::get();
        let sink = audio::sink(|e| post(move |a| a.audio_event(e)));
        self.live.listening = Some(stt::listen(&ears(), &s.vocabulary, &self.live.capture, sink));
        self.update_mic();
    }

    /// `insert` false throws the dictation away (a quick tap, not a hold).
    pub(super) fn dictation_ended(&mut self, insert: bool) {
        if !std::mem::take(&mut self.live.dictating) {
            return;
        }
        self.keyboard.hands_free = false;
        let listening = self.live.listening.take();
        if !insert {
            if let Some(l) = listening {
                l.cancel();
            }
            self.set_voice(Voice::Idle);
            self.set_cursor_mode(Mode::Pointer);
            self.update_mic();
            return;
        }
        self.set_voice(Voice::Thinking);
        self.update_mic();
        std::thread::spawn(move || {
            let text = listening.map(Listening::finish).unwrap_or_default();
            let text = text.trim();
            // its own key presses mustn't look like the shortcuts
            crate::platform::IGNORE_INJECTED.store(true, std::sync::atomic::Ordering::SeqCst);
            let typed = !text.is_empty() && crate::audio::insert::insert(text);
            crate::platform::IGNORE_INJECTED.store(false, std::sync::atomic::Ordering::SeqCst);
            let empty = text.is_empty();
            post(move |a| {
                if a.voice == Voice::Thinking {
                    a.set_voice(Voice::Idle);
                }
                a.set_cursor_mode(Mode::Pointer);
                if empty {
                    let line = a.live.ears_error.take().unwrap_or_else(|| "hmm, i didn't catch that. hold the keys and try again".into());
                    a.say(&line, 4.0);
                } else if !typed {
                    a.say("i couldn't type there. click into a text box first (not a password field)", 4.0);
                }
            });
        });
    }

    /// Where the companion goes while Decent acts on the PC.
    fn control_cue(&mut self, cue: Cue) {
        let now = self.now();
        match cue {
            Cue::Act { x, y } => self.cursor.act((x, y)),
            Cue::Pulse { x, y } => self.cursor.click_pulse((x, y), now),
            Cue::End => self.cursor.end_acting(now),
        }
    }

    /// Stops whatever is being said or thought (Brain.cancelTurn).
    pub(super) fn cancel_turn(&mut self) {
        self.live.pc.control.stop();
        self.live.brain.cancel();
        self.live.player.stop();
        let l = &mut self.live;
        l.playing.clear();
        l.marks.clear();
        l.ended = None;
        l.error = None;
        l.then = None;
        if matches!(self.voice, Voice::Thinking | Voice::Speaking) {
            self.set_voice(Voice::Idle);
        }
    }

    /// The talk keys went down: listen, open the connections the answer will use.
    pub(super) fn begin_listening(&mut self) {
        self.cancel_turn();
        self.live.pc.grab_early(self.scale);
        self.live.brain.preconnect();
        let s = settings::get();
        let voice_key = (!s.uses_mock(elevenlabs::PROVIDER_ID)).then(|| keystore::key(elevenlabs::PROVIDER_ID)).flatten();
        let groq_key = (s.ears == "groq" && !s.uses_mock("groq")).then(|| keystore::key("groq")).flatten();
        audio::preconnect(&self.live.player, voice_key.as_deref(), groq_key.as_deref());
        // the user's tool servers too, so they're ready when the question arrives
        let tools = self.live.tools.clone();
        std::thread::spawn(move || drop(tools.agent_tools()));
        self.live.ears_error = None;
        self.live.awaiting_final = false;
        if let Some(old) = self.live.listening.take() {
            old.cancel();
        }
        let sink = audio::sink(|e| post(move |a| a.audio_event(e)));
        self.live.listening = Some(stt::listen(&ears(), &s.vocabulary, &self.live.capture, sink));
        self.update_mic();
    }

    /// The talk keys came up without a question to answer.
    pub(super) fn cancel_listening(&mut self) {
        if let Some(l) = self.live.listening.take() {
            l.cancel();
        }
        self.live.awaiting_final = false;
    }

    /// The talk keys came up: finish the transcript; `Final` answers it.
    pub(super) fn end_listening(&mut self, drawn: Vec<(f64, f64)>) {
        *lock(&self.live.pc.drawn) = drawn.clone();
        self.live.drawn = drawn;
        self.live.turn_step = self.tour_step_now();
        self.live.speak_aloud = true;
        if let Some(l) = self.live.listening.take() {
            self.live.awaiting_final = true;
            l.finish_in_background();
        } else {
            self.heard(String::new());
        }
    }

    fn heard(&mut self, text: String) {
        let drew = self.live.drawn.len() > 3;
        let said = if text.trim().is_empty() && drew { "what's this?".to_string() } else { text.trim().to_string() };
        if said.is_empty() {
            let line = self.live.ears_error.take().unwrap_or_else(|| "hmm, i didn't catch that. hold the keys and try again".into());
            self.turn_finished(false, false);
            self.show_error(&line);
            return;
        }
        eprintln!("turn: heard \"{said}\"");
        let hint = tour_hint(self.live.turn_step);
        self.live.brain.ask(said, TurnMode::Voice, drew, hint);
    }

    /// QA (`-ask`): a typed question, as if from the text box.
    pub fn ask_typed(&mut self, text: &str) {
        self.ask(text.into());
    }

    /// A typed question from the text box.
    pub(super) fn ask(&mut self, text: String) {
        self.cancel_turn();
        // a typed question looks at the screen as it is now, not one grabbed for an earlier voice turn
        lock(&self.live.pc.raw).take();
        self.set_voice(Voice::Thinking);
        self.set_cursor_mode(Mode::Thinking);
        self.hide_reply();
        self.live.turn_step = self.tour_step_now();
        self.live.speak_aloud = self.s().get_voice_replies();
        let hint = tour_hint(self.live.turn_step);
        self.live.brain.ask(text, TurnMode::Text, false, hint);
    }

    /// Says a fixed line out loud with the current voice, synced to the bubble; `then` once it's said.
    pub fn speak(&mut self, text: &str, then: Option<Box<dyn FnOnce(&mut App)>>) {
        self.cancel_turn();
        self.set_cursor_mode(Mode::Pointer);
        self.live.turn_step = None;
        self.live.speak_aloud = true;
        self.live.then = then;
        self.live.brain.say(text);
    }

    fn begin_reply(&mut self) {
        self.live.bubble = Bubble::default();
        self.set_voice(Voice::Speaking);
        self.set_cursor_mode(Mode::Pointer);
    }

    fn end_reply(&mut self) {
        let (ok, pointed) = self.live.ended.take().unwrap_or((true, false));
        if matches!(self.voice, Voice::Speaking | Voice::Thinking) {
            self.set_voice(Voice::Idle);
        }
        self.set_cursor_mode(Mode::Pointer);
        self.hide_reply_after(3.5);
        let now = self.now();
        self.cursor.release(1.5, now);
        if let Some(then) = self.live.then.take() {
            then(self);
        }
        self.turn_finished(ok, pointed);
        self.push_recent();
    }

    fn show_error(&mut self, message: &str) {
        self.set_voice(Voice::Idle);
        self.set_cursor_mode(Mode::Pointer);
        self.say(message, 5.0);
    }

    /// The tour's reaction to a turn (AppState.turnObserver.onFinished).
    fn turn_finished(&mut self, ok: bool, pointed: bool) {
        let Some(step) = self.live.turn_step.take() else { return };
        if self.phase != Phase::Tour || self.tour_step != step {
            return;
        }
        let status = match step {
            1 | 4 => {
                if ok {
                    self.tour_done[step as usize] = true;
                }
                if ok { "nice! hit continue" } else { "waiting for you..." }
            }
            3 if pointed => "nice! hit continue",
            3 if ok => "ask me to draw something on your screen",
            _ => "waiting for you...",
        };
        self.set_status(status);
        self.push_tour();
    }

    /// The reply so far in the bubble (CursorModel.showReply).
    fn show_reply(&mut self, text: &str) {
        self.cursor.say_generation += 1;
        let s = self.s();
        s.set_bubble(text.into());
        s.set_bubble_visible(true);
    }

    pub(super) fn hide_reply(&mut self) {
        self.cursor.say_generation += 1;
        self.s().set_bubble_visible(false);
    }

    fn hide_reply_after(&mut self, seconds: f64) {
        let generation = self.cursor.say_generation;
        after(seconds, move |a| {
            if a.cursor.say_generation == generation {
                a.s().set_bubble_visible(false);
            }
        });
    }

    /// Recent questions for the hover panel.
    pub(super) fn push_recent(&self) {
        let recent: Vec<ui::Recent> = brain::sessions::store()
            .recent_turns(20)
            .into_iter()
            .map(|t| ui::Recent { question: t.question.into(), answer: t.answer.into(), when: brain::agents::ago(t.date).into() })
            .collect();
        self.s().set_recent(super::model(recent));
    }

    fn brain_event(&mut self, event: BrainEvent) {
        match event {
            BrainEvent::Thinking => {
                if self.voice != Voice::Listening {
                    self.set_voice(Voice::Thinking);
                }
                self.set_cursor_mode(Mode::Thinking);
                if self.phase == Phase::Tour && self.tour_step != 2 {
                    self.set_status("thinking...");
                }
            }
            BrainEvent::ReplyStarted => self.begin_reply(),
            BrainEvent::Segment { id, segment } => {
                self.live.bubble.queued(id, &segment);
                self.live.playing.insert(id);
                let voice = voice_settings();
                self.live.player.say(id, &segment.spoken, &segment.display, self.live.speak_aloud, &voice);
            }
            BrainEvent::Mark { utterance, tag, shot } => {
                if self.live.turn_step == Some(3) && self.phase == Phase::Tour {
                    self.tour_done[3] = true;
                    self.push_tour();
                }
                match utterance.filter(|id| self.live.playing.contains(id)) {
                    Some(id) => self.live.marks.entry(id).or_default().push((tag, shot)),
                    None => self.point(&tag, &shot),
                }
            }
            BrainEvent::ToolsRunning(_) => {
                if self.voice != Voice::Speaking {
                    self.set_voice(Voice::Thinking);
                }
            }
            BrainEvent::Remembered { .. } => {}
            BrainEvent::Error(message) => {
                if self.live.playing.is_empty() {
                    self.show_error(&message);
                } else {
                    self.live.error = Some(message);
                }
            }
            BrainEvent::Done { ok, pointed } => {
                self.live.ended = Some((ok, pointed));
                if self.live.playing.is_empty() {
                    if ok || self.voice != Voice::Idle {
                        self.end_reply();
                    } else {
                        self.turn_finished(false, pointed);
                    }
                }
            }
            BrainEvent::AgentFinished { line, .. } => self.say_when_idle(line),
        }
    }

    /// An agent's news, once nothing else is being said.
    fn say_when_idle(&mut self, line: String) {
        if self.voice == Voice::Idle && self.live.playing.is_empty() {
            self.say(&line, 5.0);
        } else {
            after(2.0, move |a| a.say_when_idle(line));
        }
    }

    fn audio_event(&mut self, event: AudioEvent) {
        match event {
            AudioEvent::MicLevel(level) => self.mic_level = level,
            AudioEvent::OutputLevel(_) | AudioEvent::Partial(_) | AudioEvent::SpeechStarted(_) => {}
            AudioEvent::Final(text) => {
                if std::mem::take(&mut self.live.awaiting_final) {
                    self.heard(text);
                }
            }
            AudioEvent::SpeechProgress { id, chars } => {
                self.draw_marks_for(id);
                if let Some(text) = self.live.bubble.progress(id, chars) {
                    self.show_reply(&text);
                }
            }
            AudioEvent::SpeechDone(id) => {
                self.draw_marks_for(id);
                if let Some(text) = self.live.bubble.finished(id) {
                    self.show_reply(&text);
                }
                if self.live.playing.remove(&id) && self.live.playing.is_empty() {
                    if let Some(message) = self.live.error.take() {
                        self.live.ended = None;
                        self.show_error(&message);
                        self.turn_finished(false, false);
                    } else if self.live.ended.is_some() {
                        self.end_reply();
                    }
                }
            }
            AudioEvent::VoiceBroken { message, .. } => eprintln!("voice: {message}"),
            AudioEvent::Error(message) => {
                if std::mem::take(&mut self.live.mic_probe) {
                    crate::platform::open("ms-settings:privacy-microphone");
                } else if self.voice == Voice::Listening || self.live.awaiting_final || self.live.dictating {
                    self.live.ears_error = Some(message);
                } else {
                    eprintln!("audio: {message}");
                }
            }
        }
    }

    fn draw_marks_for(&mut self, id: u64) {
        for (tag, shot) in self.live.marks.remove(&id).unwrap_or_default() {
            self.point(&tag, &shot);
        }
    }

    /// Draws one of the brain's marks (Brain.point), from screenshot pixels to the overlay.
    fn point(&mut self, tag: &PointTag, shot: &Shot) {
        // ponytail: no MarkSnapper yet (src/control brings it); marks land where the brain put them
        let (bx, by, bw, bh) = shot.bounds;
        let scale = bw / f64::from(shot.pixel_width.max(1));
        let sy = bh / f64::from(shot.pixel_height.max(1));
        let at = |x: f64, y: f64| (bx + x * scale, by + y * sy);
        let len = |l: f64| l * scale;
        let (a, b) = (at(tag.x, tag.y), at(tag.x2, tag.y2));
        let rect = Rect::new(a.0, a.1, (b.0 - a.0).max(0.0), (b.1 - a.1).max(0.0));
        let r = len(tag.radius).clamp(10.0, 220.0);
        let mark = match tag.shape {
            Shape::Circle if tag.x2 > 0.0 && tag.y2 > 0.0 => {
                // fitted around a word or button: the smallest oval that holds its box with a little air (the
                // loop is drawn 8 pt outside its radius)
                let half = (len(tag.x2), tag.y2 * sy);
                let outer_y = half.1 + 9.0;
                let outer_x = half.0 / (1.0 - (half.1 / outer_y).powi(2)).sqrt() + 5.0;
                Mark::Circle { c: a, r: ((outer_x - 8.0).max(6.0), (outer_y - 8.0).max(4.0)) }
            }
            Shape::Circle => Mark::Circle { c: a, r: (r * 1.15, r * 0.85) },
            // too small for a box: circle it instead
            Shape::Box | Shape::Highlight | Shape::Spotlight if rect.w <= 12.0 || rect.h <= 8.0 => Mark::Circle { c: rect.mid(), r: (26.0, 20.0) },
            Shape::Box => Mark::Box(rect),
            Shape::Highlight => Mark::Highlight(rect),
            Shape::Spotlight => Mark::Spotlight(rect),
            Shape::Underline => {
                // along the bottom of the text (y2; the same as y in the older baseline form)
                let y = a.1.max(b.1) + 3.0;
                Mark::Underline((a.0, y), (b.0.max(a.0 + 20.0), y))
            }
            Shape::Arrow => Mark::Arrow(a, b),
            Shape::Cross => Mark::Cross(a, (r * 1.6).clamp(18.0, 120.0)),
            Shape::Check => Mark::Check(a, (r * 1.4).clamp(18.0, 80.0)),
            Shape::Tap => Mark::Tap(a),
            Shape::Note => Mark::Note(a),
            Shape::Path => {
                let points: Vec<(f64, f64)> = tag.points.chunks_exact(2).map(|p| at(p[0], p[1])).collect();
                if points.len() < 2 {
                    return;
                }
                Mark::Path(points)
            }
        };
        let label = if tag.label.is_empty() && tag.shape == Shape::Circle { "here" } else { tag.label.as_str() };
        let now = self.now();
        self.cursor.draw(mark, label, brain::turn::mark_color(tag), true, now);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn circle(n: usize, r: f64, turns: f64) -> Vec<(f64, f64)> {
        (0..n).map(|i| {
            let a = turns * std::f64::consts::TAU * i as f64 / n as f64;
            (200.0 + r * a.cos(), 200.0 + r * a.sin())
        }).collect()
    }

    #[test]
    fn loops_and_sweeps() {
        assert!(is_loop(&circle(40, 60.0, 1.0)));
        let line: Vec<(f64, f64)> = (0..40).map(|i| (i as f64 * 10.0, 5.0)).collect();
        assert!(!is_loop(&line));
        assert!(extract_loop(&line).is_none());
        // travel in, a loop, travel out: just the loop
        let mut path: Vec<(f64, f64)> = (0..10).map(|i| (i as f64 * 20.0 - 200.0, 200.0)).collect();
        path.extend(circle(40, 60.0, 1.0));
        path.push((260.0, 200.0));
        path.extend((0..10).map(|i| (600.0 + i as f64 * 20.0, 600.0)));
        let lp = extract_loop(&path).expect("a loop");
        assert!(lp.len() >= 38 && lp.len() < path.len(), "{}", lp.len());
    }
}
