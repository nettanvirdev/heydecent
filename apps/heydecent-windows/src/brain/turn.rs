//! A conversation turn end to end (Brain.swift): screenshot → Claude (streamed) → sentences to show and
//! speak as soon as each one completes, marks to draw when their sentence plays, tool calls run between
//! rounds, the exchange saved to the main session. Runs on a worker thread; the outside world is reached
//! only through `TurnHost` and the `BrainEvent` sink. Speaking, the bubble and drawing are the host's.

use super::agents::AgentRunner;
use super::memory::MemoryFile;
use super::prompt::{self, TurnMode};
use super::reply_parser::{ReplyEvent, ReplyParser, Shape, strip_action_notes};
use super::sessions::{ChatEntry, Role, store};
use super::{
    LlmEvent, LlmMessage, LlmPart, LlmRequest, LlmRole, PointTag, ProviderError, ReplySegment, SKILLS_SERVER_ID, Shot, Skill, ToolDef,
    ToolResult, anthropic, compactor, settings,
};
use base64::Engine as _;
use regex_lite::Regex;
use serde_json::{Value, json};
use std::collections::{HashMap, HashSet};
use std::ops::Range;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, LazyLock, Mutex};
use std::time::{Duration, Instant};

/// What the brain needs from the app. Called on the turn's worker thread (tools also on their own threads).
pub trait TurnHost: Send + Sync {
    /// The screen for this turn (the loop drawn in and the close-up attached when the user circled), or None.
    fn screenshot(&self) -> Option<Shot>;
    /// Called once per turn after the screenshot: resets the PC tools' per-turn state and says what this
    /// turn gets.
    fn begin_turn(&self, text: &str, shot: Option<&Shot>) -> TurnTools;
    /// Every tool agents may use (connect the user's tool servers first, like ToolRegistry.agentTools).
    fn agent_tools(&self) -> Vec<ToolDef>;
    /// The user's enabled skills.
    fn skills(&self) -> Vec<Skill>;
    /// Runs one tool by qualified name: the user's, `skill__read` or a `win__` PC tool. Blocking.
    fn call_tool(&self, name: &str, input: &Value) -> ToolResult;
    /// What the PC tools did this turn, one line per action (saved with the answer).
    fn actions(&self) -> Vec<String> {
        Vec::new()
    }
    /// The screen after the last PC action (marks drawn after one use it).
    fn latest_shot(&self) -> Option<Shot> {
        None
    }
}

/// The tools for one turn.
#[derive(Clone, Debug, Default)]
pub struct TurnTools {
    /// The user's ready tools (and `skill__read`), the basic `win__` tools unless Control is off, and the
    /// PC control tools when `control` is set.
    pub tools: Vec<ToolDef>,
    /// The registry's one-line summary: "Agents can use: Brave Search (search), …." or empty.
    pub summary: String,
    /// Set when the PC tools are attached this turn (Control on, allowed, and the screen can be drawn on):
    /// extra context lines for the brain (pending approvals, open music apps…), may be empty.
    pub control: Option<String>,
}

#[derive(Clone, Debug)]
pub enum BrainEvent {
    /// A turn started: show thinking, hide the bubble.
    Thinking,
    /// The first sentence is on its way: show speaking.
    ReplyStarted,
    /// A sentence to show (`display`) and speak (`spoken`), in order. Ids grow across turns.
    Segment { id: u64, segment: ReplySegment },
    /// Draw `tag` (in `shot`'s pixels) when sentence `utterance` starts playing, or now if it already has
    /// (or there's none).
    Mark { utterance: Option<u64>, tag: PointTag, shot: Arc<Shot> },
    /// Tools are running between rounds (show thinking if nothing has been said yet).
    ToolsRunning(Vec<String>),
    /// A note was added to a memory file.
    Remembered { file: String, note: String },
    /// The turn failed: show this in the bubble (after any speech already queued).
    Error(String),
    /// The turn is over (the host waits for speech to finish, then ends the reply).
    Done { ok: bool, pointed: bool },
    /// An agent run finished or failed: `line` is the hint to say or show once nothing else is going on.
    AgentFinished { session: String, title: String, ok: bool, line: String },
}

pub type Sink = Arc<dyn Fn(BrainEvent) + Send + Sync>;

/// At most this many marks per answer.
pub const MAX_MARKS: usize = 6;
/// Tool rounds allowed in one spoken answer.
pub const MAX_TOOL_ROUNDS: u32 = 3;
/// Tools that act instantly; words that only announce them are dropped (the result says it).
const INSTANT: [&str; 8] = ["win__media", "win__powershell", "win__flow", "win__info", "win__apps", "win__files", "win__convert", "skill__read"];

/// More of the user's tools than this and the extra ones load on demand (tool search).
pub fn defer_above() -> usize {
    // QA: HD_DEFER_ABOVE=0 tries tool search with a small tool set.
    std::env::var("HD_DEFER_ABOVE").ok().and_then(|v| v.parse().ok()).unwrap_or(20)
}

pub struct Brain {
    host: Arc<dyn TurnHost>,
    sink: Sink,
    pub agents: Arc<AgentRunner>,
    /// The current turn's generation and cancel flag; events from older turns are dropped.
    current: Mutex<(u64, Arc<AtomicBool>)>,
    utterances: AtomicU64,
}

impl Brain {
    /// `sink` is called on worker threads: wrap UI work in `slint::invoke_from_event_loop`.
    pub fn new(host: Arc<dyn TurnHost>, sink: Box<dyn Fn(BrainEvent) + Send + Sync>) -> Arc<Self> {
        let sink: Sink = Arc::from(sink);
        Arc::new(Self {
            host,
            agents: Arc::new(AgentRunner::new(sink.clone())),
            sink,
            current: Mutex::new((0, Arc::new(AtomicBool::new(false)))),
            utterances: AtomicU64::new(0),
        })
    }

    /// Cancels the turn in flight (if any) and starts a new generation.
    fn next_turn(&self) -> (u64, Arc<AtomicBool>) {
        let mut current = self.current.lock().unwrap();
        current.1.store(true, Ordering::SeqCst);
        *current = (current.0 + 1, Arc::new(AtomicBool::new(false)));
        (current.0, current.1.clone())
    }

    fn emit(&self, generation: u64, event: BrainEvent) {
        let current = self.current.lock().unwrap();
        if current.0 == generation {
            (self.sink)(event);
        }
    }

    /// Answers `text` (typed, or the finished transcript of a voice turn). Returns at once.
    pub fn ask(self: &Arc<Self>, text: String, mode: TurnMode, drew_loop: bool, tour_hint: Option<String>) {
        let (generation, cancel) = self.next_turn();
        self.emit(generation, BrainEvent::Thinking);
        self.preconnect();
        let brain = self.clone();
        std::thread::Builder::new()
            .name("turn".into())
            .spawn(move || Turn::run(&brain, generation, &cancel, text, mode, drew_loop, tour_hint))
            .ok();
    }

    /// Says a fixed line (no brain), as segments.
    pub fn say(&self, text: &str) {
        let (generation, _) = self.next_turn();
        let mut parser = ReplyParser::default();
        let mut events = parser.feed(text);
        events.extend(parser.finish());
        self.emit(generation, BrainEvent::ReplyStarted);
        for event in events {
            if let ReplyEvent::Segment(segment) = event {
                let id = self.utterances.fetch_add(1, Ordering::SeqCst) + 1;
                self.emit(generation, BrainEvent::Segment { id, segment });
            }
        }
        self.emit(generation, BrainEvent::Done { ok: true, pointed: false });
    }

    /// Stops whatever is being thought (the host stops speech).
    pub fn cancel(&self) {
        self.next_turn();
    }

    /// Opens the connection to the API now (the talk keys went down), so the request skips the handshake.
    pub fn preconnect(&self) {
        anthropic::preconnect(settings::get().key("anthropic").as_deref());
    }
}

/// One turn's state while it streams.
struct Turn<'a> {
    brain: &'a Brain,
    generation: u64,
    cancel: &'a AtomicBool,
    start: Instant,
    model: &'static str,
    shot: Option<Arc<Shot>>,
    /// Drawings from here on are on this screen (the turn's, then the latest PC action's).
    mark_shot: Option<Arc<Shot>>,
    parser: ReplyParser,
    started: bool,
    pointed: bool,
    pending_marks: Vec<PointTag>,
    mark_count: usize,
    /// This answer's sentences in order (id, lowercase text), to match a mark to the sentence naming it.
    sentences: Vec<(u64, String)>,
    /// Marks are placed in order: never on a sentence before the last placed one.
    mark_floor: usize,
    refused: bool,
    delegated: usize,
    /// With the PC tools (or skills) on, what's written before a tool call waits: if it only leads into
    /// instant actions it's dropped and only the result is said. A long reply is said as it comes.
    holding: bool,
    held: Vec<ReplySegment>,
    /// Dropped words' place in the raw reply, to cut them from what's saved.
    dropped_raw: Vec<Range<usize>>,
    said: HashSet<String>,
    reply_text: String,
}

impl<'a> Turn<'a> {
    fn cancelled(&self) -> bool {
        self.cancel.load(Ordering::SeqCst)
    }

    /// Turn timing, printed to stderr.
    fn mark(&self, what: &str) {
        eprintln!("turn +{} ms  {what}", self.start.elapsed().as_millis());
    }

    fn emit(&self, event: BrainEvent) {
        self.brain.emit(self.generation, event);
    }

    #[allow(clippy::too_many_arguments)]
    fn run(brain: &'a Brain, generation: u64, cancel: &'a AtomicBool, text: String, mode: TurnMode, drew_loop: bool, tour_hint: Option<String>) {
        let mut t = Turn {
            brain,
            generation,
            cancel,
            start: Instant::now(),
            model: "",
            shot: None,
            mark_shot: None,
            parser: ReplyParser::default(),
            started: false,
            pointed: false,
            pending_marks: Vec::new(),
            mark_count: 0,
            sentences: Vec::new(),
            mark_floor: 0,
            refused: false,
            delegated: 0,
            holding: false,
            held: Vec::new(),
            dropped_raw: Vec::new(),
            said: HashSet::new(),
            reply_text: String::new(),
        };
        t.answer(&text, mode, drew_loop, tour_hint.as_deref());
        if !t.cancelled() {
            store().set_streaming_reply(None);
        }
    }

    fn answer(&mut self, text: &str, mode: TurnMode, drew_loop: bool, tour_hint: Option<&str>) {
        let host = self.brain.host.clone();
        // Screen
        let shot = host.screenshot().map(Arc::new);
        self.mark(&shot.as_ref().map_or("no screenshot".into(), |s| format!("screenshot {}×{}, {} KB", s.pixel_width, s.pixel_height, s.jpeg.len() / 1024)));
        if self.cancelled() {
            return;
        }

        // Request: memory notes + summary, the main session's history (cached), then this turn.
        let store = store();
        let (history, summary, last_did) = store.with_main(|m| {
            let live = m.live();
            let did = live.iter().rev().find(|e| e.role == Role::Assistant).and_then(|e| e.actions.clone()).unwrap_or_default();
            (wire_history(&live), m.summary.clone(), did)
        });
        let settings = settings::get();
        let model = settings.brain_model();
        self.model = model.id;
        let turn = host.begin_turn(text, shot.as_deref());
        let can_control = turn.control.is_some();
        let skills = host.skills();
        let context = prompt::context(
            shot.as_deref(),
            mode,
            tour_hint,
            drew_loop,
            &turn.summary,
            &self.brain.agents.context_lines(4),
            turn.control.as_deref(),
            chrono::Local::now().naive_local(),
        );
        let mut parts = Vec::new();
        if let Some(s) = &shot
            && model.supports_images
        {
            parts.push(LlmPart::Image(s.jpeg.clone(), "image/jpeg"));
            if let Some(close_up) = &s.close_up {
                parts.push(LlmPart::Image(close_up.clone(), "image/jpeg"));
            }
        }
        let did = if last_did.is_empty() { String::new() } else { did_line(&last_did) + "\n" };
        parts.push(LlmPart::Text(format!("{context}\n\n{did}{text}")));
        let cache_through = history.len().checked_sub(1);
        let mut messages = history;
        messages.push(LlmMessage { role: LlmRole::User, parts });
        let system = prompt::make(&settings.vocabulary, settings.control_mode, &settings.control_instructions, &skills);
        // Room for an agent hand-off tag with a full task description.
        let mut request = LlmRequest::new(model.id, system, messages, if mode == TurnMode::Voice { 1000 } else { 1600 });
        request.memory = prompt::memory(&summary);
        request.cache_through = cache_through;
        // The user's connected tools, for quick lookups inside this answer, and the PC itself.
        request.tools = turn.tools;
        // Lots of the user's tools: keep the rarely needed ones out of view until a tool search finds them,
        // so the request stays small and fast. The search tool, skills and the PC stay loaded.
        let search = search_tool(&request.tools).map(|t| t.qualified_name.clone());
        let optional: Vec<&ToolDef> = request
            .tools
            .iter()
            .filter(|t| !t.qualified_name.starts_with("win__") && t.server_id != SKILLS_SERVER_ID && Some(&t.qualified_name) != search.as_ref())
            .collect();
        if optional.len() > defer_above() {
            // The servers this question is about stay fully loaded (no search step); only the rest wait.
            let relevant = relevant_servers(text, &optional);
            request.deferred_tools = optional.iter().filter(|t| !relevant.contains(&t.server_id)).map(|t| t.qualified_name.clone()).collect();
        }
        let on_demand = if request.deferred_tools.is_empty() { String::new() } else { format!(", {} on demand", request.deferred_tools.len()) };
        self.mark(&format!("tools offered: {}{on_demand}", request.tools.len()));
        // How-to for an app, or something that changes (versions, prices): search before answering.
        if needs_lookup(text)
            && let Some(search) = &search
        {
            request.force_tool_name = Some(search.clone());
            self.mark(&format!("looking it up first with {search}"));
        }
        if can_control {
            self.mark("pc tools on");
        }
        let mut entry = ChatEntry::new(Role::User, text, format!("{context}\n\n{text}"));
        entry.via = Some(if mode == TurnMode::Voice { "voice" } else { "text" }.into());
        store.append_to_main(entry);

        self.shot = shot.clone();
        self.mark_shot = shot;
        self.holding = can_control || !skills.is_empty();

        // A forced lookup can't say anything before it searches: say it for it, so there's no silence.
        if request.force_tool_name.is_some() {
            self.speak(ReplySegment { display: "one sec, checking.".into(), spoken: "one sec, checking.".into() });
        }
        let key = settings.key("anthropic");
        if let Err(e) = self.rounds(&mut request, text, can_control, key.as_deref(), settings.control_max_steps) {
            if self.cancelled() {
                return;
            }
            let message = e.user_message();
            self.emit(BrainEvent::Error(if message.is_empty() { "stopped".into() } else { message.clone() }));
            store.append_to_main(ChatEntry::new(Role::Note, format!("Couldn't answer: {message}"), ""));
            self.emit(BrainEvent::Done { ok: false, pointed: self.pointed });
            return;
        }
        if self.refused && !self.started {
            self.handle(vec![segment("i'd rather not help with that one, sorry.")]);
        }
        if !self.started {
            self.handle(vec![segment("hmm, i'm not sure what to say to that.")]);
        }

        // Keep the exchange (text only; screenshots aren't kept), and compact in the background when it's grown.
        // What it really did goes with the words, so later turns don't doubt it when the screen has moved on.
        let mut kept = self.parser.raw().to_owned();
        for range in self.dropped_raw.iter().rev() {
            if range.end <= kept.len() {
                kept.replace_range(range.clone(), "");
            }
        }
        let saved = kept.trim();
        let mut entry = ChatEntry::new(Role::Assistant, strip_action_notes(&self.reply_text), if saved.is_empty() { "…".into() } else { strip_action_notes(saved) });
        let actions = host.actions();
        if !actions.is_empty() {
            entry.actions = Some(actions);
        }
        store.append_to_main(entry);
        store.set_streaming_reply(None);
        if store.with_main(compactor::should_compact) {
            std::thread::spawn(|| compactor::compact_main(6));
        }
        self.emit(BrainEvent::Done { ok: true, pointed: self.pointed });
    }

    /// Streams the answer; when it asks for tools, runs them and continues the same answer.
    fn rounds(&mut self, request: &mut LlmRequest, text: &str, can_control: bool, key: Option<&str>, max_steps: u32) -> Result<(), ProviderError> {
        let host = self.brain.host.clone();
        let mut round = 0;
        let mut used_pc = false;
        let mut nudges = 0;
        loop {
            let mut tool_uses: Vec<(String, String, Value)> = Vec::new();
            let mut content: Option<Value> = None;
            let mut stop: Option<String> = None;
            let mut round_text = String::new();
            let round_raw_start = self.parser.raw().len();
            let cancel = self.cancel;
            anthropic::stream(request, key, cancel, &mut |event| {
                if self.cancelled() {
                    return;
                }
                match event {
                    LlmEvent::Text(t) => {
                        round_text += &t;
                        if !self.started && self.parser.raw().is_empty() {
                            self.mark(&format!("first words from {}", self.model));
                        }
                        let events = self.parser.feed(&t);
                        self.handle(events);
                    }
                    LlmEvent::Refusal => self.refused = true,
                    LlmEvent::ToolUse { id, name, input } => tool_uses.push((id, name, input)),
                    LlmEvent::AssistantContent(c) => content = Some(c),
                    LlmEvent::Done { stop_reason, input_tokens, .. } => {
                        stop = stop_reason;
                        if round == 0
                            && let Some(n) = input_tokens
                        {
                            store().update_main(|m| m.last_prompt_tokens = Some(n));
                        }
                    }
                }
            })?;
            if self.cancelled() {
                return Err(ProviderError::Cancelled);
            }
            used_pc = used_pc || tool_uses.iter().any(|u| u.1.starts_with("win__"));
            // Acting on the PC takes a round per step.
            let rounds = if used_pc || nudges > 0 { max_steps + 2 } else { MAX_TOOL_ROUNDS };
            let end_turn = stop.as_deref() == Some("end_turn");
            // Asked to do something and answered without a single tool call ("skipped."): that's a claim, not
            // an action. Drop it unsaid and make this round act.
            if end_turn && can_control && round == 0 && nudges < 1 && asks_for_action(text)
                && let Some(content) = content.clone()
            {
                nudges += 1;
                round += 1;
                let events = self.parser.finish();
                self.handle(events);
                if !self.held.is_empty() {
                    self.mark(&format!("dropped unbacked claim: {}", self.held_text()));
                    self.dropped_raw.push(round_raw_start..self.parser.raw().len());
                    self.held.clear();
                }
                request.messages.push(LlmMessage { role: LlmRole::Assistant, parts: vec![LlmPart::Blocks(content)] });
                request.messages.push(LlmMessage::user("(Nothing has been done yet: no tool was called. Do it now with the tools, then say the result in a few words.)"));
                request.force_tool = true;
                let events = self.parser.feed(" ");
                self.handle(events);
                continue;
            }
            // Said "I'll search for it next" and stopped: this round has to act (a plain "keep going" just
            // gets more talk).
            if end_turn && can_control && nudges < 1 && round < rounds && promises_more(&round_text)
                && let Some(content) = content.clone()
            {
                nudges += 1;
                round += 1;
                let events = self.parser.finish();
                self.handle(events);
                self.flush_held();
                self.mark("nudge: keep going");
                request.messages.push(LlmMessage { role: LlmRole::Assistant, parts: vec![LlmPart::Blocks(content)] });
                request.messages.push(LlmMessage::user("(You said you'd do that next: do it now with a tool call, don't describe it. If it's really all done, call win__look and say so in one short sentence.)"));
                request.force_tool = true;
                let events = self.parser.feed(" ");
                self.handle(events);
                continue;
            }
            request.force_tool = false;
            request.force_tool_name = None;
            let Some(content) = content.filter(|_| stop.as_deref() == Some("tool_use") && !tool_uses.is_empty() && round < rounds) else {
                break;
            };
            round += 1;
            // Say what's been written so far ("one sec, checking…") while the tools run; but words that only
            // announce instant actions (music, scripts, flows) are dropped: the result says it.
            let events = self.parser.finish();
            self.handle(events);
            if self.holding && round > 1 {
                // Between tool calls ("got the location. now the weather."): quiet; only the answer is said.
                if !self.held.is_empty() {
                    self.mark(&format!("dropped narration: {}", self.held_text()));
                    self.dropped_raw.push(round_raw_start..self.parser.raw().len());
                    self.held.clear();
                }
            } else if self.holding {
                let instant = tool_uses.iter().all(|u| INSTANT.contains(&u.1.as_str()));
                if instant && !self.held.is_empty() {
                    self.mark(&format!("dropped announcement: {}", self.held_text()));
                    self.dropped_raw.push(round_raw_start..self.parser.raw().len());
                    self.held.clear();
                    self.holding = false;
                } else {
                    self.flush_held();
                }
            }
            // The next round's words wait too: more tool calls (narration) or the answer.
            self.holding = true;
            let names: Vec<String> = tool_uses.iter().map(|u| u.1.clone()).collect();
            self.mark(&format!("tools: {}", names.join(", ")));
            self.emit(BrainEvent::ToolsRunning(names));
            let results = run_tools(&host, &tool_uses, &request.tools, self.cancel);
            if self.cancelled() {
                return Err(ProviderError::Cancelled);
            }
            self.mark("tool results");
            for e in results.as_array().into_iter().flatten().filter(|e| e["is_error"] == true) {
                self.mark(&format!("tool error: {}", super::prefix(&e["content"].to_string(), 160)));
            }
            // Drawings from here on are on the screen as it is now.
            if used_pc && let Some(fresh) = host.latest_shot() {
                self.mark_shot = Some(Arc::new(fresh));
            }
            request.messages.push(LlmMessage { role: LlmRole::Assistant, parts: vec![LlmPart::Blocks(content)] });
            request.messages.push(LlmMessage { role: LlmRole::User, parts: vec![LlmPart::Blocks(results)] });
            let events = self.parser.feed(" ");
            self.handle(events);
        }
        let events = self.parser.finish();
        self.handle(events);
        self.flush_held();
        // Tags bunched after the last words: each goes with the sentence that names it, in order, else the
        // last sentence, so marks always come in the order they're talked about.
        let mut from = self.mark_floor;
        for tag in std::mem::take(&mut self.pending_marks) {
            if let Some(i) = (from..self.sentences.len()).find(|&i| mentions(&self.sentences[i].1, &tag)) {
                self.attach(tag, self.sentences[i].0);
                from = i;
            } else if let Some(&(last, _)) = self.sentences.last() {
                self.attach(tag, last);
            } else if let Some(shot) = self.shot.clone() {
                self.emit(BrainEvent::Mark { utterance: None, tag, shot });
            }
        }
        Ok(())
    }

    fn held_text(&self) -> String {
        self.held.iter().map(|s| s.display.as_str()).collect::<Vec<_>>().join(" ")
    }

    fn flush_held(&mut self) {
        self.holding = false;
        for segment in std::mem::take(&mut self.held) {
            self.speak(segment);
        }
    }

    fn speak(&mut self, segment: ReplySegment) {
        // The same sentence again (before and after a tool call): once is enough.
        let key: String = segment.display.to_lowercase().chars().filter(|c| c.is_alphanumeric()).collect();
        if key.chars().count() > 12 && !self.said.insert(key) {
            self.mark(&format!("skipped repeat: {}", segment.display));
            return;
        }
        if !self.started {
            self.started = true;
            self.emit(BrainEvent::ReplyStarted);
        }
        self.reply_text = if self.reply_text.is_empty() { segment.display.clone() } else { format!("{} {}", self.reply_text, segment.display) };
        store().set_streaming_reply(Some(self.reply_text.clone()));
        let id = self.brain.utterances.fetch_add(1, Ordering::SeqCst) + 1;
        self.sentences.push((id, segment.display.to_lowercase()));
        self.emit(BrainEvent::Segment { id, segment });
        // A tag right before these words belongs to them.
        if !self.pending_marks.is_empty() {
            for tag in std::mem::take(&mut self.pending_marks) {
                self.attach(tag, id);
            }
            self.mark_floor = self.sentences.len() - 1;
        }
    }

    fn handle(&mut self, events: Vec<ReplyEvent>) {
        for event in events {
            match event {
                ReplyEvent::Segment(segment) => {
                    if self.holding {
                        self.held.push(segment);
                        if self.held.iter().map(|s| s.display.chars().count()).sum::<usize>() > 280 {
                            self.flush_held();
                        }
                    } else {
                        self.speak(segment);
                    }
                }
                ReplyEvent::Remember { file, note } => {
                    self.mark(&format!("remember {file}"));
                    if let Some(f) = MemoryFile::from_key(&file) {
                        f.remember(&note);
                    }
                    self.emit(BrainEvent::Remembered { file, note });
                }
                ReplyEvent::Delegate { title, task } => {
                    if self.delegated < 2 {
                        self.delegated += 1;
                        self.mark(&format!("agent {title}"));
                        self.brain.agents.start(&title, &task, None, self.brain.host.clone(), None);
                    }
                }
                ReplyEvent::Point(tag) => {
                    self.mark(&format!("{:?} {}", tag.shape, tag.label));
                    if self.shot.as_ref().is_some_and(|s| s.can_point) && self.mark_count < MAX_MARKS {
                        self.mark_count += 1;
                        // Written after the sentence that names it ("the trash is on the right… [[point]]"):
                        // that sentence. Otherwise it goes with the words that follow.
                        if let Some(i) = (self.mark_floor..self.sentences.len()).find(|&i| mentions(&self.sentences[i].1, &tag)) {
                            self.attach(tag, self.sentences[i].0);
                            self.mark_floor = i;
                        } else {
                            self.pending_marks.push(tag);
                        }
                        self.pointed = true;
                    }
                }
            }
        }
    }

    /// Draws `tag` when sentence `id` plays (now, if it already has).
    fn attach(&self, tag: PointTag, id: u64) {
        if let Some(shot) = self.mark_shot.clone() {
            self.emit(BrainEvent::Mark { utterance: Some(id), tag, shot });
        }
    }
}

fn segment(text: &str) -> ReplyEvent {
    ReplyEvent::Segment(ReplySegment { display: text.into(), spoken: text.into() })
}

// MARK: Bubble

/// Bubble text in sync with the voice (Brain.utteranceProgress/Finished/refreshBubble), for the host's
/// speech callbacks: whole words of each sentence revealed in proportion to what's been spoken.
#[derive(Default)]
pub struct Bubble {
    utterances: HashMap<u64, (String, usize)>,
    spoken_so_far: String,
    current_partial: String,
}

impl Bubble {
    /// A sentence was queued for speech.
    pub fn queued(&mut self, id: u64, segment: &ReplySegment) {
        self.utterances.insert(id, (segment.display.clone(), segment.spoken.chars().count().max(1)));
    }

    /// `chars` of sentence `id` have been spoken; returns the bubble text.
    pub fn progress(&mut self, id: u64, chars: usize) -> Option<String> {
        let (display, len) = self.utterances.get(&id)?;
        let fraction = (chars as f64 / *len as f64).min(1.0);
        let words: Vec<&str> = display.split(' ').filter(|w| !w.is_empty()).collect();
        let count = (words.len() as f64 * fraction).ceil() as usize;
        self.current_partial = words[..count.min(words.len())].join(" ");
        self.text()
    }

    /// Sentence `id` finished playing; returns the bubble text.
    pub fn finished(&mut self, id: u64) -> Option<String> {
        let (display, _) = self.utterances.remove(&id)?;
        self.spoken_so_far = if self.spoken_so_far.is_empty() { display } else { format!("{} {display}", self.spoken_so_far) };
        self.current_partial.clear();
        self.text()
    }

    fn text(&self) -> Option<String> {
        let mut text = match (self.spoken_so_far.is_empty(), self.current_partial.is_empty()) {
            (_, true) => self.spoken_so_far.clone(),
            (true, false) => self.current_partial.clone(),
            (false, false) => format!("{} {}", self.spoken_so_far, self.current_partial),
        };
        // Keep the bubble small: show the tail once it gets long.
        let count = text.chars().count();
        if count > 260 {
            let tail_start = text.char_indices().nth(count - 240).map_or(0, |(i, _)| i);
            if let Some(cut) = text[tail_start..].find(' ') {
                text = format!("…{}", &text[tail_start + cut..]);
            }
        }
        (!text.is_empty()).then_some(text)
    }
}

/// How long a piece of text takes to read, for revealing it without a voice.
pub fn reading_time(text: &str) -> f64 {
    (0.18 + text.split(' ').filter(|w| !w.is_empty()).count() as f64 * 0.07).min(4.0)
}

/// The brain's color name for a mark, or the shape's natural color (✗ red, ✓ green, marker yellow), as 0xRRGGBB.
pub fn mark_color(tag: &PointTag) -> Option<u32> {
    let name = tag.color.as_deref().or(match tag.shape {
        Shape::Cross => Some("red"),
        Shape::Check => Some("green"),
        Shape::Highlight => Some("yellow"),
        _ => None,
    })?;
    Some(match name {
        "red" => 0xF26B6B,
        "green" => 0x5FD08F,
        "yellow" => 0xF5C842,
        "blue" => 0x5894F8,
        "purple" => 0xA98BF0,
        "orange" => 0xF59C55,
        "pink" => 0xF58DC4,
        "white" => 0xFFFFFF,
        _ => return None,
    })
}

// MARK: Helpers

/// Whether a sentence names the thing a mark is about ("trash" in "the trash is on the right").
pub fn mentions(sentence: &str, tag: &PointTag) -> bool {
    const GENERIC: [&str; 13] = ["the", "this", "that", "here", "there", "icon", "button", "app", "one", "your", "and", "with", "for"];
    tag.label
        .to_lowercase()
        .split(|c: char| !c.is_alphanumeric())
        .filter(|w| w.chars().count() >= 3 && !GENERIC.contains(w))
        .any(|w| sentence.contains(w))
}

/// Runs the brain's tool calls (each capped at 25 s so a voice answer never hangs) and returns the
/// `tool_result` blocks, in order.
fn run_tools(host: &Arc<dyn TurnHost>, uses: &[(String, String, Value)], available: &[ToolDef], cancel: &AtomicBool) -> Value {
    let mut results: Vec<Option<ToolResult>> = vec![None; uses.len()];
    // PC actions one after another, in the order asked (each looks at what the last one did).
    for (i, (_, name, input)) in uses.iter().enumerate().filter(|(_, u)| u.1.starts_with("win__")) {
        if cancel.load(Ordering::SeqCst) {
            break;
        }
        results[i] = Some(host.call_tool(name, input));
    }
    let (tx, rx) = std::sync::mpsc::channel();
    let mut waiting = 0;
    for (i, (_, name, input)) in uses.iter().enumerate().filter(|(_, u)| !u.1.starts_with("win__")) {
        if !available.iter().any(|t| &t.qualified_name == name) {
            results[i] = Some(ToolResult::error(format!("There's no tool called {name}.")));
            continue;
        }
        let (host, tx, name, input) = (host.clone(), tx.clone(), name.clone(), input.clone());
        std::thread::spawn(move || tx.send((i, host.call_tool(&name, &input))).ok());
        waiting += 1;
    }
    let deadline = Instant::now() + Duration::from_secs(25);
    while waiting > 0 && !cancel.load(Ordering::SeqCst) {
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            break;
        }
        if let Ok((i, r)) = rx.recv_timeout(left.min(Duration::from_millis(50))) {
            results[i] = Some(r);
            waiting -= 1;
        }
    }
    let blocks: Vec<Value> = uses
        .iter()
        .zip(results)
        .map(|((id, name, _), result)| {
            let result = result.unwrap_or_else(|| match available.iter().find(|t| &t.qualified_name == name) {
                Some(tool) if !name.starts_with("win__") => ToolResult::error(format!("{} took too long to answer.", tool.name)),
                _ => ToolResult::error("No result."),
            });
            result_block(id, &result)
        })
        .collect();
    Value::Array(blocks)
}

/// One tool_result block. Voice answers only need the gist, so text is capped to keep the follow-up request
/// small and fast. A screenshot goes with the text; the API only takes text in an error result, so a failed
/// step that has one is a normal result whose text says it didn't work.
pub fn result_block(id: &str, result: &ToolResult) -> Value {
    let text = super::prefix(&result.text, 12_000);
    let mut block = json!({ "type": "tool_result", "tool_use_id": id, "content": text });
    if let Some(image) = &result.image {
        block["content"] = json!([
            { "type": "image", "source": { "type": "base64", "media_type": "image/jpeg", "data": base64::engine::general_purpose::STANDARD.encode(image) } },
            { "type": "text", "text": text },
        ]);
    } else if result.is_error {
        block["is_error"] = true.into();
    }
    block
}

static LOOKUP: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"\b(how (do|can|should) i|how to|teach me|show me how|walk me through|tutorial|where('s| is) the .* (setting|option|menu)|latest|newest|current version|what version|price of|how much (is|does|are)|release date|is it out)\b").unwrap()
});
static ACTION: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"^(hey |ok |okay |so |now |please |can you |could you |would you |just |and )*(play|pause|stop|resume|skip|next|previous|go back|turn (up|down|on|off)|mute|unmute|open|close|click|press|type|scroll|launch|start|switch|run|set|change|put on|shuffle)\b").unwrap()
});
static PROMISE: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"\b(i'll|i will|i'm going to|i am going to|let me|next i|now i)\b").unwrap());

/// Questions whose answer goes out of date: how to do things in apps and websites, latest versions, prices.
/// Not questions about what's on screen ("how do I close this?").
pub fn needs_lookup(text: &str) -> bool {
    let t = format!(" {} ", text.to_lowercase());
    let on_screen = [" this ", " this?", " here ", " here?", " that ", " my screen", " on screen", " these "];
    !on_screen.iter().any(|s| t.contains(s)) && LOOKUP.is_match(&t)
}

/// Servers whose name, tool names or descriptions share words with the question (best three), so a weather
/// question keeps the weather tools loaded.
pub fn relevant_servers(text: &str, tools: &[&ToolDef]) -> HashSet<String> {
    const STOP: [&str; 26] = [
        "the", "and", "for", "you", "can", "what", "how", "with", "this", "that", "from", "about", "please", "right", "now", "today", "tell",
        "show", "get", "find", "want", "need", "like", "some", "into", "your",
    ];
    let lower = text.to_lowercase();
    let words: HashSet<&str> = lower.split(|c: char| !c.is_alphanumeric()).filter(|w| w.chars().count() >= 3 && !STOP.contains(w)).collect();
    if words.is_empty() {
        return HashSet::new();
    }
    let mut scores: HashMap<&str, usize> = HashMap::new();
    for tool in tools {
        let hay = format!("{} {} {}", tool.server_name, tool.name, tool.description).to_lowercase();
        let hits = words.iter().filter(|w| hay.contains(**w)).count();
        if hits > 0 {
            *scores.entry(tool.server_id.as_str()).or_default() += hits;
        }
    }
    let mut ranked: Vec<(&str, usize)> = scores.into_iter().collect();
    ranked.sort_by(|a, b| b.1.cmp(&a.1));
    ranked.into_iter().take(3).map(|(id, _)| id.to_owned()).collect()
}

/// The user's web search tool, if one is attached (Tavily, Firecrawl, Exa…).
pub fn search_tool(tools: &[ToolDef]) -> Option<&ToolDef> {
    let candidates: Vec<&ToolDef> = tools
        .iter()
        .filter(|t| t.name.to_lowercase().contains("search") && !t.qualified_name.starts_with("win__") && t.server_id != SKILLS_SERVER_ID)
        .collect();
    candidates.iter().find(|t| t.name.to_lowercase().contains("web")).or(candidates.first()).copied()
}

/// The user is telling it to do something on the PC ("skip to the next song", "can you open File Explorer").
pub fn asks_for_action(text: &str) -> bool {
    ACTION.is_match(text.to_lowercase().trim())
}

/// For the next turn: what the last answer did on the PC, so a changed screen isn't mistaken for a mistake.
pub fn did_line(actions: &[String]) -> String {
    let actions: Vec<&str> = actions.iter().map(|a| a.trim_matches(['.', ' '])).collect();
    format!("(Your last answer really did this on the PC, and it worked: {}.)", actions.join("; "))
}

/// The end of a reply says it's about to do more ("I'll search for it next", "now let me open…") rather than
/// finishing or asking.
pub fn promises_more(text: &str) -> bool {
    let count = text.chars().count();
    let tail = text.chars().skip(count.saturating_sub(220)).collect::<String>().to_lowercase().replace('’', "'");
    if tail.trim().ends_with('?') {
        return false;
    }
    let last_sentence = tail.split(['.', '!', '?']).filter(|s| !s.is_empty()).last().unwrap_or(tail.as_str());
    PROMISE.is_match(last_sentence)
}

/// Saved lines as alternating API messages: starts with the user, merges repeats (a turn that failed leaves
/// a question without an answer), and ends on an answer so the new question follows.
pub fn wire_history(entries: &[&ChatEntry]) -> Vec<LlmMessage> {
    let mut out: Vec<(LlmRole, String)> = Vec::new();
    // What the previous answer really did, told in the next user line (never in the brain's own words, which
    // it would copy).
    let mut did: Vec<String> = Vec::new();
    for entry in entries.iter().filter(|e| e.role != Role::Note) {
        let role = if entry.role == Role::User { LlmRole::User } else { LlmRole::Assistant };
        if out.is_empty() && role == LlmRole::Assistant {
            continue;
        }
        let mut wire = entry.wire.clone();
        if role == LlmRole::User && !did.is_empty() {
            wire = did_line(&did) + "\n" + &wire;
            did.clear();
        }
        if role == LlmRole::Assistant {
            did = entry.actions.clone().unwrap_or_default();
        }
        match out.last_mut() {
            Some(last) if last.0 == role => {
                last.1 += "\n\n";
                last.1 += &wire;
            }
            _ => out.push((role, wire)),
        }
    }
    if out.last().is_some_and(|l| l.0 == LlmRole::User) {
        out.pop();
    }
    out.into_iter().map(|(role, text)| LlmMessage { role, parts: vec![LlmPart::Text(text)] }).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn helpers() {
        assert!(needs_lookup("how do I add a layer mask in Photoshop") && needs_lookup("what's the latest version of node"));
        assert!(!needs_lookup("how do I close this?") && !needs_lookup("tell me a joke"));
        assert!(asks_for_action("can you open File Explorer") && asks_for_action("hey skip to the next song"));
        assert!(!asks_for_action("what's playing?"));
        assert!(promises_more("got it. I’ll search for the playlist next.") && !promises_more("done! want me to play it?"));
        assert!(!promises_more("all done, the music is playing."));
        assert_eq!(did_line(&["Opened Spotify.".into(), " played Daft Punk ".into()]), "(Your last answer really did this on the PC, and it worked: Opened Spotify; played Daft Punk.)");
        let tag = |label: &str| PointTag::new(Shape::Tap, 0.0, 0.0, label);
        assert!(mentions("the trash is on the right", &tag("trash icon")) && !mentions("click it", &tag("the button")));
        assert_eq!(mark_color(&PointTag::new(Shape::Check, 0.0, 0.0, "")), Some(0x5FD08F));
        let tool = |server: &str, name: &str| ToolDef {
            server_id: server.into(),
            server_name: server.into(),
            name: name.into(),
            qualified_name: format!("{server}__{name}"),
            description: String::new(),
            input_schema: json!({}),
            read_only: true,
        };
        let tools = vec![tool("tavily", "search"), tool("exa", "web_search_exa"), tool("weather", "forecast")];
        assert_eq!(search_tool(&tools).unwrap().name, "web_search_exa");
        let refs: Vec<&ToolDef> = tools.iter().collect();
        assert_eq!(relevant_servers("what's the weather forecast in Dhaka", &refs), HashSet::from(["weather".to_owned()]));
        let failed = result_block("t1", &ToolResult::error("nope"));
        assert!(failed["is_error"] == true && failed["content"] == "nope");
    }

    #[test]
    fn history_alternates_and_carries_actions() {
        let e = |role, wire: &str| ChatEntry::new(role, wire, wire);
        let mut answer = e(Role::Assistant, "opening it");
        answer.actions = Some(vec!["opened Edge".into()]);
        let entries = [e(Role::Assistant, "orphan"), e(Role::User, "q1"), e(Role::User, "q1 again"), answer, e(Role::Note, "n"), e(Role::User, "q2"), e(Role::Assistant, "a2"), e(Role::User, "unanswered")];
        let refs: Vec<&ChatEntry> = entries.iter().collect();
        let texts: Vec<String> = wire_history(&refs).into_iter().map(|m| if let LlmPart::Text(t) = &m.parts[0] { t.clone() } else { String::new() }).collect();
        assert_eq!(texts, ["q1\n\nq1 again", "opening it", "(Your last answer really did this on the PC, and it worked: opened Edge.)\nq2", "a2"]);
    }

    #[test]
    fn bubble_reveals_words_and_keeps_the_tail() {
        let mut b = Bubble::default();
        let seg = ReplySegment { display: "one two three four".into(), spoken: "one two three four".into() };
        b.queued(1, &seg);
        assert_eq!(b.progress(1, 9).as_deref(), Some("one two"));
        assert_eq!(b.progress(1, 10).as_deref(), Some("one two three"));
        assert_eq!(b.finished(1).as_deref(), Some("one two three four"));
        let long = ReplySegment { display: "word ".repeat(70).trim().into(), spoken: "x".into() };
        b.queued(2, &long);
        let text = b.finished(2).unwrap();
        assert!(text.starts_with("… word") && text.chars().count() <= 242, "{text}");
        assert!((reading_time("a b c") - 0.39).abs() < 1e-9);
    }

    /// A fake app: one search tool, no screen.
    struct Host;
    impl TurnHost for Host {
        fn screenshot(&self) -> Option<Shot> {
            Some(Shot { pixel_width: 1512, pixel_height: 982, can_point: true, ..Shot::default() })
        }
        fn begin_turn(&self, _: &str, _: Option<&Shot>) -> TurnTools {
            TurnTools::default()
        }
        fn agent_tools(&self) -> Vec<ToolDef> {
            Vec::new()
        }
        fn skills(&self) -> Vec<Skill> {
            Vec::new()
        }
        fn call_tool(&self, _: &str, _: &Value) -> ToolResult {
            ToolResult::ok("sunny")
        }
    }

    #[test]
    fn a_turn_against_the_mock() {
        let _guard = crate::brain::TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let events = Arc::new(Mutex::new(Vec::new()));
        let log = events.clone();
        let brain = Brain::new(Arc::new(Host), Box::new(move |e| log.lock().unwrap().push(e)));
        let start = Instant::now();
        brain.ask("where is the start button? show me".into(), TurnMode::Text, false, None);
        let done = || events.lock().unwrap().iter().any(|e| matches!(e, BrainEvent::Done { .. }));
        while !done() && start.elapsed() < Duration::from_secs(10) {
            std::thread::sleep(Duration::from_millis(20));
        }
        let events = events.lock().unwrap();
        assert!(matches!(events[0], BrainEvent::Thinking) && matches!(events[1], BrainEvent::ReplyStarted), "{events:?}");
        let segments: Vec<&ReplySegment> = events.iter().filter_map(|e| if let BrainEvent::Segment { segment, .. } = e { Some(segment) } else { None }).collect();
        assert!(segments[0].display == "found something!" && segments.len() >= 2, "{segments:?}");
        let mark = events.iter().find_map(|e| if let BrainEvent::Mark { utterance, tag, .. } = e { Some((*utterance, tag.clone())) } else { None });
        let (utterance, tag) = mark.expect("a mark");
        assert!(tag.label == "start button" && tag.x == 547.0, "{tag:?}");
        // drawn with the sentence that names it, which comes right after the tag
        let naming = events.iter().find_map(|e| if let BrainEvent::Segment { id, segment } = e { segment.display.contains("start button").then_some(*id) } else { None });
        assert_eq!(utterance, naming);
        assert!(matches!(events.last(), Some(BrainEvent::Done { ok: true, pointed: true })));
        let main = store().main();
        let (question, answer) = (&main.entries[main.entries.len() - 2], main.entries.last().unwrap());
        assert!(question.role == Role::User && question.wire.starts_with("<context>\nNow: ") && question.via.as_deref() == Some("text"));
        assert!(answer.wire.contains("[[point:547,960,30|start button]]") && !answer.text.contains("[["), "{answer:?}");
        assert!(main.last_prompt_tokens.unwrap_or(0) > 0);
    }
}
