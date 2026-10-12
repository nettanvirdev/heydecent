//! Every flow, ported from macOS App/AppState.swift (07-state-and-flows.md). Rust owns the logic and
//! writes the `S` global both windows bind to; the per-frame `tick` drives the notch's springs, the
//! companion cursor, hover-to-peek, click-through and the meters.

use crate::cursor::{self, Cursor, Mode};
use crate::data::{self, Art, BRAND, Role, Status};
use crate::keys::{ALT, CTRL, Event as KeyEvent, Keys, SHIFT, WIN};
use crate::marks::{self, Mark};
use crate::motion::{Anim, ease_in, ease_out};
use crate::platform as os;
use crate::ui;
use slint::{ComponentHandle, ModelRc, SharedString, Timer, TimerMode, VecModel};
use std::cell::RefCell;
use std::rc::Rc;
use std::time::{Duration, Instant};
use ui::{CursorMode, Modal, NotchCard, NotchMode, Phase, S, ScreenWindow, SetupWindow, Voice};

#[path = "live.rs"]
mod live;
#[path = "pages.rs"]
mod pages;

thread_local! {
    static APP: RefCell<Option<App>> = const { RefCell::new(None) };
}

/// Runs `f` on the app (skipped if it's already busy: a nested call from inside a flow).
pub fn with<R>(f: impl FnOnce(&mut App) -> R) -> Option<R> {
    APP.with(|cell| cell.try_borrow_mut().ok()?.as_mut().map(f))
}

/// `f` after `seconds`, on the UI thread.
fn after(seconds: f64, f: impl FnOnce(&mut App) + 'static) {
    Timer::single_shot(Duration::from_secs_f64(seconds.max(0.0)), move || {
        with(f);
    });
}

fn model<T: Clone + 'static>(items: Vec<T>) -> ModelRc<T> {
    ModelRc::from(Rc::new(VecModel::from(items)))
}

fn strings(items: &[String]) -> ModelRc<SharedString> {
    model(items.iter().map(SharedString::from).collect())
}

fn onboarded_marker() -> Option<std::path::PathBuf> {
    std::env::var_os("APPDATA").map(|d| std::path::PathBuf::from(d).join("HeyDecent").join("onboarded"))
}

const HOME_W: f64 = 874.0;
const HOME_H: f64 = 560.0;
const CANVAS_W: f64 = 1000.0;

pub struct App {
    pub screen: ScreenWindow,
    setup: Option<SetupWindow>,
    screen_hwnd: Option<os::Hwnd>,
    setup_hwnd: Option<os::Hwnd>,
    clock: Instant,
    last_frame: f64,
    rng: u64,
    monitor: os::Monitor,
    scale: f64,
    w: f64,
    h: f64,
    hw: (f64, f64),
    /// Buddies (agents, suggestions, the top-right stack, the interview): off unless launched with
    /// `-buddies`, like macOS `Features.buddies`.
    pub buddies: bool,

    // phase & onboarding
    pub phase: Phase,
    onboarding_step: i32,
    fly_start: Option<f64>,
    card: (Anim, Anim),
    setup_center: Option<(f64, f64)>,
    /// While the card is being dragged: card centre minus pointer
    card_drag: Option<(f64, f64)>,

    // notch
    pub notch_mode: NotchMode,
    notch_card: NotchCard,
    permission_step: i32,
    permission_opened: [bool; 3],
    pub voice: Voice,
    voice_levels: [f32; 5],
    generation: u64,
    nw: Anim,
    nh: Anim,
    nr: Anim,
    target: (f64, f64, f64),
    home: Anim,
    home_shown: bool,
    hover_start: Option<f64>,
    leave_start: Option<f64>,
    /// QA scenes keep the peek open with the pointer elsewhere
    pub peek_pinned: bool,
    was_mouse_down: bool,
    click_through: Option<bool>,
    activatable: bool,
    hidden: bool,

    // tour
    tour_step: i32,
    tour_done: [bool; 7],
    bubbles: Vec<String>,
    interview_index: usize,
    interview_finished: bool,
    interview_speaking: bool,

    // home
    agents: Vec<data::Agent>,
    selected: String,
    route_settings: bool,
    /// The conversation (main session, or an agent session when `session` is set).
    route_chat: bool,
    session: Option<String>,
    /// The settings page you were last on; reopening Settings from the notch goes back there.
    last_section: i32,
    preview: Option<Art>,
    suggestion_index: i32,
    accepted: [bool; 3],
    stack: Vec<String>,
    toast: Option<String>,
    connected: Vec<String>,
    custom: Vec<String>,

    // settings / input
    keys: [Vec<String>; 4],
    recording: i32,
    recorded: u8,
    keyboard: Keys,
    mic_test: bool,
    input_device: String,

    // live
    cursor: Cursor,
    live: live::Live,
    pages: pages::Pages,
    mic_level: f32,
    pushed_cursor: (f32, f32),
    had_ink: bool,
    last_second: f64,
    last_meter: f64,
    _frame_timer: Timer,
}


impl App {
    // ── setup ──────────────────────────────────────────────────────────────

    pub fn create() -> Result<(), slint::PlatformError> {
        let screen = ScreenWindow::new()?;
        brand(&screen.global::<ui::Brand>());
        wire(&screen.global::<S>());
        pages::wire(&screen.global::<ui::St>());
        // one frame per display refresh (200 Hz screens get 200 frames), on 1 ms timers
        os::precise_timers();
        let frame_timer = Timer::default();
        frame_timer.start(TimerMode::Repeated, Duration::from_secs_f64(1.0 / f64::from(os::refresh_rate())), || {
            with(App::tick);
        });
        let app = App {
            screen,
            setup: None,
            screen_hwnd: None,
            setup_hwnd: None,
            clock: Instant::now(),
            last_frame: 0.0,
            rng: 0x9E37_79B9_7F4A_7C15,
            monitor: os::primary_monitor(),
            scale: 1.0,
            w: 1920.0,
            h: 1080.0,
            hw: (185.0, 32.0),
            buddies: std::env::args().any(|a| a == "-buddies"),
            phase: Phase::Onboarding,
            onboarding_step: 0,
            fly_start: None,
            card: (Anim::new(432.0), Anim::new(372.0)),
            setup_center: None,
            card_drag: None,
            notch_mode: NotchMode::Idle,
            notch_card: NotchCard::Live,
            permission_step: 0,
            permission_opened: [false; 3],
            voice: Voice::Idle,
            voice_levels: [0.35, 0.6, 0.9, 0.6, 0.35],
            generation: 0,
            nw: Anim::new(185.0),
            nh: Anim::new(32.0),
            nr: Anim::new(10.0),
            target: (185.0, 32.0, 10.0),
            home: Anim::new(0.0),
            home_shown: false,
            hover_start: None,
            leave_start: None,
            peek_pinned: false,
            was_mouse_down: false,
            click_through: None,
            activatable: false,
            hidden: false,
            tour_step: 0,
            tour_done: [false; 7],
            bubbles: Vec::new(),
            interview_index: 0,
            interview_finished: false,
            interview_speaking: false,
            agents: Vec::new(),
            selected: "suggestions".into(),
            route_settings: false,
            route_chat: false,
            session: None,
            last_section: 0,
            preview: None,
            suggestion_index: 0,
            accepted: [false; 3],
            stack: Vec::new(),
            toast: None,
            connected: Vec::new(),
            custom: Vec::new(),
            keys: data::default_keys(),
            recording: -1,
            recorded: 0,
            keyboard: Keys::default(),
            mic_test: false,
            input_device: "System default".into(),
            cursor: Cursor::new(),
            live: live::Live::new(),
            pages: pages::Pages::default(),
            mic_level: 0.0,
            pushed_cursor: (f32::NAN, f32::NAN),
            had_ink: false,
            last_second: 0.0,
            last_meter: 0.0,
            _frame_timer: frame_timer,
        };
        APP.with(|cell| *cell.borrow_mut() = Some(app));
        with(|a| {
            let s = a.s();
            s.set_suggestions(model(
                data::suggestions()
                    .into_iter()
                    .map(|x| ui::Suggestion { agent_name: x.agent.into(), palette: x.palette, source: x.source.into(), title: x.title.into(), body: x.body.into() })
                    .collect(),
            ));
            let buddies = a.buddies;
            a.each(|s| s.set_buddies(buddies));
            if let Some(keys) = crate::brain::settings::get().other.get("shortcuts").and_then(|v| serde_json::from_value(v.clone()).ok()) {
                a.keys = keys;
            }
            a.apply_shortcuts();
            a.push_lists();
            a.load_prefs();
            a.push_pages();
            a.push_recent();
            a.place_screen();
            a.screen.show().ok();
            a.place_screen();
        });
        // the conversation and the tool servers change on worker threads: refresh what shows them
        crate::brain::sessions::store().subscribe(|| {
            slint::invoke_from_event_loop(|| {
                with(|a| {
                    if a.route_chat {
                        a.push_chat();
                    }
                });
            })
            .ok();
        });
        with(|a| {
            a.live.tools.set_observer(Box::new(|| {
                slint::invoke_from_event_loop(|| {
                    with(|a| a.push_tools());
                })
                .ok();
            }));
        });
        // the native window exists once the loop runs (tick() styles it as an overlay)
        Timer::single_shot(Duration::from_millis(1), || {
            with(App::place_screen);
        });
        std::thread::spawn(|| {
            let devices = crate::audio::capture::devices();
            slint::invoke_from_event_loop(move || {
                with(|a| a.each(|s| s.set_input_devices(strings(&devices))));
            })
            .ok();
        });
        Ok(())
    }

    fn s(&self) -> S<'_> {
        self.screen.global::<S>()
    }

    /// Sets something both windows show.
    fn each(&self, f: impl Fn(&S)) {
        f(&self.screen.global::<S>());
        if let Some(setup) = &self.setup {
            f(&setup.global::<S>());
        }
    }

    fn now(&self) -> f64 {
        self.clock.elapsed().as_secs_f64()
    }

    fn random(&mut self, lo: f32, hi: f32) -> f32 {
        self.rng ^= self.rng << 13;
        self.rng ^= self.rng >> 7;
        self.rng ^= self.rng << 17;
        #[allow(clippy::cast_precision_loss)]
        let unit = (self.rng >> 40) as f32 / (1u64 << 24) as f32;
        lo + (hi - lo) * unit
    }

    /// The screen window covers the primary monitor (one pixel short, so Windows doesn't take it for a
    /// full-screen app and hide the taskbar).
    fn place_screen(&mut self) {
        self.monitor = os::primary_monitor();
        let (l, t, r, b) = self.monitor.rect;
        let win = self.screen.window();
        win.set_position(slint::PhysicalPosition::new(l, t));
        win.set_size(slint::PhysicalSize::new((r - l) as u32, (b - t - 1).max(1) as u32));
        self.scale = f64::from(win.scale_factor());
        self.w = f64::from(r - l) / self.scale;
        self.h = f64::from(b - t - 1) / self.scale;
        self.cursor.screen = (self.w, self.h);
        self.live.pc.control.set_scale(self.scale);
    }

    /// Pointer in this window's logical coordinates.
    fn pointer(&self) -> (f64, f64) {
        let (x, y) = os::cursor();
        (f64::from(x - self.monitor.rect.0) / self.scale, f64::from(y - self.monitor.rect.1) / self.scale)
    }

    fn work_area(&self) -> (f64, f64, f64, f64) {
        let (l, t, r, b) = self.monitor.work;
        let (ml, mt) = (self.monitor.rect.0, self.monitor.rect.1);
        (f64::from(l - ml) / self.scale, f64::from(t - mt) / self.scale, f64::from(r - ml) / self.scale, f64::from(b - mt) / self.scale)
    }

    // ── sync to the UI ─────────────────────────────────────────────────────

    /// The recorded shortcuts drive the keyboard state machine.
    fn apply_shortcuts(&mut self) {
        let saved = serde_json::to_value(&self.keys).unwrap_or_default();
        crate::brain::settings::update(|s| {
            s.other.insert("shortcuts".into(), saved);
        });
        self.keyboard.talk = crate::keys::flags_of(&self.keys[0]);
        self.keyboard.tap = crate::keys::flags_of(&self.keys[1]);
        self.keyboard.dictate = crate::keys::flags_of(&self.keys[2]);
        self.push_keys();
    }

    fn push_keys(&self) {
        let k = &self.keys;
        self.each(|s| {
            s.set_keys_talk(strings(&k[0]));
            s.set_keys_text(strings(&k[1]));
            s.set_keys_dictate(strings(&k[2]));
            s.set_keys_hands_free(strings(&k[3]));
            s.set_recording_shortcut(self.recording);
        });
    }

    fn push_lists(&self) {
        let s = self.s();
        let q = s.get_integration_search().to_lowercase();
        let items = data::INTEGRATIONS
            .iter()
            .enumerate()
            .filter(|(_, (n, b))| q.is_empty() || n.to_lowercase().contains(&q) || b.to_lowercase().contains(&q))
            .map(|(i, (n, b))| ui::Integration { kind: i as i32, name: (*n).into(), blurb: (*b).into(), connected: self.connected.iter().any(|c| c == n) })
            .collect();
        s.set_integrations(model(items));
        s.set_custom_connectors(strings(&self.custom));
        let q = s.get_language_search().to_lowercase();
        let langs = data::LANGUAGES
            .iter()
            .filter(|(n, native)| q.is_empty() || n.to_lowercase().contains(&q) || native.to_lowercase().contains(&q))
            .map(|(n, native)| ui::Language { name: (*n).into(), native: (*native).into() })
            .collect();
        s.set_languages(model(langs));
    }

    fn ui_agent(a: &data::Agent) -> ui::Agent {
        let art = |x: &Art| ui::ArtifactData { id: x.id.into(), file_name: x.file_name.into(), short_name: x.short_name.into(), kind: x.kind };
        ui::Agent {
            id: a.id.as_str().into(),
            name: a.name.as_str().into(),
            role: a.role.as_str().into(),
            summary: a.summary.as_str().into(),
            description: a.description.as_str().into(),
            palette: a.palette,
            background: if a.suggestions { slint::Color::from_argb_u8(0, 0, 0, 0) } else { slint::Color::from_rgb_u8((a.background >> 16) as u8, (a.background >> 8) as u8, a.background as u8) },
            time: a.time.as_str().into(),
            unread: a.unread,
            badge: a.badge,
            suggestions: a.suggestions,
            status: match a.status {
                Status::Done => 0,
                Status::Working => 1,
                Status::Idle => 2,
            },
            artifacts: model(a.artifacts.iter().map(art).collect()),
            messages: model(a.messages.iter().map(|m| Self::ui_message(m, &art)).collect()),
            next_steps: strings(&a.next_steps),
            latest_update: a.latest.as_str().into(),
        }
    }

    fn ui_message(m: &data::Msg, art: &impl Fn(&Art) -> ui::ArtifactData) -> ui::Message {
        ui::Message {
            role: match m.role {
                Role::User => 0,
                Role::Agent => 1,
                Role::Activity => 2,
            },
            text: m.text.as_str().into(),
            artifact: m.art.as_ref().map(art).unwrap_or_default(),
            has_artifact: m.art.is_some(),
            meta: m.meta.as_str().into(),
        }
    }

    /// Everything that comes from the Buddy list: the lists, the stack, the toast, the badge.
    fn push_agents(&self) {
        let s = self.s();
        let all: Vec<ui::Agent> = self.agents.iter().map(Self::ui_agent).collect();
        let q = s.get_home_search().trim().to_lowercase();
        let visible: Vec<ui::Agent> = self
            .agents
            .iter()
            .filter(|a| q.is_empty() || a.name.to_lowercase().contains(&q) || a.summary.to_lowercase().contains(&q))
            .map(Self::ui_agent)
            .collect();
        let index = visible.iter().position(|a| a.id == self.selected).unwrap_or(0);
        let stack: Vec<ui::Agent> = self.stack.iter().filter_map(|id| self.agent(id)).map(Self::ui_agent).collect();
        s.set_agents(model(all));
        s.set_visible_agents(model(visible));
        s.set_selected_index(index as i32);
        s.set_stack(model(stack));
        s.set_unread_count(self.agents.iter().filter(|a| a.unread).count() as i32);
        s.set_selected_id(self.selected.as_str().into());
        s.set_route_settings(self.route_settings);
        s.set_route_chat(self.route_chat);
        if let Some(a) = self.agent(&self.selected) {
            s.set_current_agent(Self::ui_agent(a));
        }
        match self.toast.as_ref().and_then(|id| self.agent(id)) {
            Some(a) => {
                s.set_toast(Self::ui_agent(a));
                let art = |x: &Art| ui::ArtifactData { id: x.id.into(), file_name: x.file_name.into(), short_name: x.short_name.into(), kind: x.kind };
                let last: Vec<ui::Message> = a.messages.iter().rev().take(4).rev().map(|m| Self::ui_message(m, &art)).collect();
                s.set_toast_history(model(last));
                s.set_toast_visible(true);
            }
            None => s.set_toast_visible(false),
        }
        let mut acc = self.accepted.to_vec();
        acc.resize(3, false);
        s.set_accepted(model(acc));
        s.set_suggestion_index(self.suggestion_index);
        s.set_preview_open(self.preview.is_some());
        if let Some(p) = &self.preview {
            let title = if p.file_name.chars().count() > 22 {
                let c: Vec<char> = p.file_name.chars().collect();
                format!("{}...{}", c[..9].iter().collect::<String>(), c[c.len() - 10..].iter().collect::<String>())
            } else {
                p.file_name.to_string()
            };
            s.set_preview_title(title.into());
            s.set_preview(ui::ArtifactData { id: p.id.into(), file_name: p.file_name.into(), short_name: p.short_name.into(), kind: p.kind });
        }
    }

    fn agent(&self, id: &str) -> Option<&data::Agent> {
        self.agents.iter().find(|a| a.id == id)
    }

    fn agent_mut(&mut self, id: &str) -> Option<&mut data::Agent> {
        self.agents.iter_mut().find(|a| a.id == id)
    }

    fn set_phase(&mut self, p: Phase) {
        self.phase = p;
        self.each(|s| s.set_phase(p));
        self.push_cursor_shown();
    }

    fn set_voice(&mut self, v: Voice) {
        self.voice = v;
        self.each(|s| s.set_voice(v));
        self.update_notch_target();
    }

    fn set_cursor_mode(&mut self, m: Mode) {
        self.cursor.mode = m;
        self.s().set_cursor_mode(match m {
            Mode::Pointer => CursorMode::Pointer,
            Mode::Listening => CursorMode::Listening,
            Mode::Thinking => CursorMode::Thinking,
        });
    }

    fn set_status(&self, text: &str) {
        self.each(|s| s.set_tour_status(text.into()));
    }

    fn push_cursor_shown(&self) {
        let shown = !self.s().get_hide_cursor() && self.phase != Phase::Onboarding;
        self.s().set_cursor_shown(shown);
    }

    fn push_tour(&self) {
        let done = self.tour_done.to_vec();
        let bubbles: Vec<String> = self.bubbles.clone();
        let (count, index) = (self.tour_steps().len() as i32, self.tour_index() as i32);
        self.each(|s| {
            s.set_tour_step(self.tour_step);
            s.set_tour_count(count);
            s.set_tour_index(index);
            s.set_tour_done(model(done.clone()));
            s.set_interview_bubbles(strings(&bubbles));
            s.set_interview_finished(self.interview_finished);
            s.set_interview_speaking(self.interview_speaking);
        });
    }

    // ── notch geometry ─────────────────────────────────────────────────────

    fn update_notch_target(&mut self) {
        let (hw, hh) = self.hw;
        let (w, h, r) = match self.notch_mode {
            NotchMode::Idle | NotchMode::Home => {
                if self.voice != Voice::Idle {
                    (hw + 158.0, hh, 10.0)
                } else if self.phase == Phase::Main && self.agents.iter().any(|a| a.unread) {
                    (hw + 70.0, hh, 10.0)
                } else {
                    (hw, hh, 10.0)
                }
            }
            NotchMode::Card => (470.0, 214.0, 14.0),
            // the close/speaker row beside the notch, then the field clear of the notch's bottom edge
            NotchMode::TextMode => (406.0, (hh + 8.0 + 40.0 + 16.0).max(100.0), 18.0),
            // the hover panel: Buddies and their files, or (without Buddies) recent questions
            NotchMode::Peek => if self.buddies { (440.0, 477.0, 20.0) } else { (420.0, 330.0, 20.0) },
        };
        if (w, h, r) == self.target {
            return;
        }
        self.target = (w, h, r);
        let now = self.now();
        // opening springs out; collapsing moves at once and settles without a bounce
        if self.notch_mode == NotchMode::Idle || self.notch_mode == NotchMode::Home {
            for (a, v) in [(&mut self.nw, w), (&mut self.nh, h), (&mut self.nr, r)] {
                a.curve(v, 0.36, now, 0.25, 0.8, 0.25, 1.0);
            }
        } else {
            for (a, v) in [(&mut self.nw, w), (&mut self.nh, h), (&mut self.nr, r)] {
                a.spring(v, 0.42, 0.8);
            }
        }
        self.s().set_target_w(w as f32);
    }

    fn set_notch_mode(&mut self, mode: NotchMode) {
        let was = self.notch_mode;
        self.notch_mode = mode;
        self.s().set_notch_mode(mode);
        if mode == NotchMode::Home {
            self.home_shown = true;
            self.s().set_home_shown(true);
            self.home.spring(1.0, 0.45, 0.82);
        } else if was == NotchMode::Home {
            // a touch slower than macOS's 0.36 s, so the collapse into the notch reads (no overshoot)
            self.home.spring(0.0, 0.42, 1.0);
            self.s().set_home_shown(false);
            // the notch comes back at its resting size, without morphing from Home
            self.update_notch_target();
            let (w, h, r) = self.target;
            self.nw.snap(w);
            self.nh.snap(h);
            self.nr.snap(r);
        }
        self.update_notch_target();
        self.update_focus();
    }

    fn update_focus(&mut self) {
        let wants = matches!(self.notch_mode, NotchMode::Home | NotchMode::TextMode);
        let Some(h) = self.screen_hwnd else { return };
        if wants != self.activatable {
            self.activatable = wants;
            os::set_activatable(h, wants);
        }
        if wants {
            os::take_focus(h);
            if self.notch_mode == NotchMode::TextMode {
                after(0.15, |a| a.screen.invoke_focus_text());
            } else {
                self.screen.invoke_focus_home();
            }
        }
    }

    /// The notch's clickable rect (screen logical), from where the shape is heading.
    fn notch_rect(&self) -> (f64, f64, f64, f64) {
        let x0 = (self.w - CANVAS_W) / 2.0;
        if self.notch_mode == NotchMode::Home {
            return (x0 + (CANVAS_W - HOME_W) / 2.0, 0.0, HOME_W, self.hw.1 + HOME_H);
        }
        let (w, h, _) = self.target;
        let pad = if self.notch_mode == NotchMode::Idle { 2.0 } else { 0.0 };
        (x0 + (CANVAS_W - w) / 2.0 - 6.0 - pad, 0.0, w + 12.0 + 2.0 * pad, h + pad)
    }

    // ── onboarding (phase A) ───────────────────────────────────────────────

    pub fn begin_onboarding(&mut self) {
        self.generation += 1;
        self.set_phase(Phase::Onboarding);
        self.onboarding_step = 0;
        self.fly_start = None;
        self.agents.clear();
        self.stack.clear();
        self.toast = None;
        self.set_notch_mode(NotchMode::Idle);
        self.each(|s| {
            s.set_onboarding_step(0);
            s.set_fly(0.0);
        });
        self.push_agents();
        self.show_setup();
    }

    fn card_size(&self) -> (f64, f64) {
        if self.phase == Phase::Tour {
            return if self.tour_step == 2 { (760.0, 594.0) } else { (498.0, 570.0) };
        }
        (432.0, 372.0)
    }

    fn show_setup(&mut self) {
        if self.setup.is_none() {
            let Ok(setup) = SetupWindow::new() else { return };
            brand(&setup.global::<ui::Brand>());
            wire(&setup.global::<S>());
            self.setup = Some(setup);
            self.sync_setup();
            let (w, h) = self.card_size();
            self.card.0.snap(w);
            self.card.1.snap(h);
            self.setup_center = None;
        }
        self.sync_setup();
        self.resize_setup();
        if let Some(setup) = &self.setup {
            setup.show().ok();
            // tick() styles the native window once it exists (and again if winit swaps it)
            self.setup_hwnd = None;
        }
    }

    /// A bare transparent window floating above other apps (macOS: a .floating panel): the card, its
    /// 34-pt corners and its shadow are all drawn by Slint. Applied to whatever native window
    /// currently backs the setup card.
    fn style_setup(&mut self) {
        let Some(setup) = &self.setup else { return };
        let live = os::hwnd(setup.window());
        if live.is_none() || live == self.setup_hwnd {
            return;
        }
        self.setup_hwnd = live;
        use slint::winit_030::WinitWindowAccessor;
        use slint::winit_030::winit::platform::windows::{CornerPreference, WindowExtWindows};
        use slint::winit_030::winit::window::{Theme, WindowLevel};
        setup.window().with_winit_window(|w| {
            w.set_theme(Some(Theme::Light));
            w.set_undecorated_shadow(false);
            w.set_corner_preference(CornerPreference::DoNotRound);
            w.set_skip_taskbar(true);
            w.set_window_level(WindowLevel::AlwaysOnTop);
            w.focus_window();
        });
        if let Some(h) = live {
            os::set_capturable(h, self.s().get_show_in_recordings());
        }
        self.resize_setup();
    }

    fn hide_setup(&mut self) {
        if let Some(setup) = self.setup.take() {
            setup.hide().ok();
        }
        self.setup_hwnd = None;
        self.setup_center = None;
    }

    /// Writes everything the setup window shows into its copy of `S`.
    fn sync_setup(&self) {
        let Some(setup) = &self.setup else { return };
        let s = setup.global::<S>();
        let src = self.s();
        s.set_buddies(self.buddies);
        s.set_phase(self.phase);
        s.set_onboarding_step(self.onboarding_step);
        s.set_voice(self.voice);
        s.set_input_device(self.input_device.as_str().into());
        s.set_input_devices(src.get_input_devices());
        s.set_tour_status(src.get_tour_status());
        let (w, h) = self.card_size();
        s.set_card_w(w as f32);
        s.set_card_h(h as f32);
        self.push_tour();
        self.push_keys();
    }

    /// Sizes the setup window to the (sprung) card, keeping its centre where it is.
    fn resize_setup(&mut self) {
        let Some(setup) = &self.setup else { return };
        let fly = self.fly_start.map_or(0.0, |s| ease_in(((self.now() - s) / 0.5).clamp(0.0, 1.0)));
        let k = 1.0 - 0.88 * fly;
        let (w, h) = (self.card.0.value, self.card.1.value);
        let win = setup.window();
        let scale = f64::from(win.scale_factor());
        let center = self.setup_center.unwrap_or_else(|| {
            let (l, t, r, b) = self.work_area();
            ((l + r) / 2.0, (t + b) / 2.0 - 10.0)
        });
        let (cx, cy) = (center.0, center.1 - 0.62 * 760.0 * fly);
        let m = 2.0 * f64::from(setup.get_margin());
        let (sw, sh) = (((w + m) * k).max(2.0), ((h + m) * k).max(2.0));
        let (ml, mt) = (self.monitor.rect.0, self.monitor.rect.1);
        win.set_size(slint::PhysicalSize::new((sw * scale).round() as u32, (sh * scale).round() as u32));
        win.set_position(slint::PhysicalPosition::new(ml + ((cx - sw / 2.0) * scale).round() as i32, mt + ((cy - sh / 2.0) * scale).round() as i32));
        let s = setup.global::<S>();
        s.set_card_w(w as f32);
        s.set_card_h(h as f32);
        s.set_fly(fly as f32);
    }

    /// Reads where the user dragged the card, so it keeps resizing around that spot.
    fn read_setup_center(&mut self) {
        let Some(setup) = &self.setup else { return };
        use slint::winit_030::WinitWindowAccessor;
        let scale = self.scale;
        let (ml, mt) = (self.monitor.rect.0, self.monitor.rect.1);
        let c = setup
            .window()
            .with_winit_window(|w| {
                let p = w.outer_position().ok()?;
                let s = w.outer_size();
                Some((f64::from(p.x - ml) / scale + f64::from(s.width) / scale / 2.0, f64::from(p.y - mt) / scale + f64::from(s.height) / scale / 2.0))
            })
            .flatten();
        if c.is_some() {
            self.setup_center = c;
        }
    }

    fn set_onboarding_step(&mut self, step: i32) {
        self.onboarding_step = step;
        self.each(|s| s.set_onboarding_step(step));
        self.retarget_card();
    }

    fn retarget_card(&mut self) {
        self.read_setup_center();
        let (w, h) = self.card_size();
        self.card.0.spring(w, 0.45, 0.86);
        self.card.1.spring(h, 0.45, 0.86);
    }


    fn give_me_a_home(&mut self) {
        self.read_setup_center();
        self.fly_start = Some(self.now());
        after(0.5, |a| {
            a.fly_start = None;
            a.hide_setup();
            a.set_phase(Phase::NotchSetup);
            a.notch_card = NotchCard::Live;
            a.s().set_notch_card(NotchCard::Live);
            a.set_notch_mode(NotchMode::Card);
        });
    }

    // ── notch setup (phase B) ──────────────────────────────────────────────

    fn set_card(&mut self, card: NotchCard) {
        self.notch_card = card;
        self.s().set_notch_card(card);
        if self.notch_mode != NotchMode::Card {
            self.set_notch_mode(NotchMode::Card);
        }
        self.update_notch_target();
    }

    fn lets_start(&mut self) {
        self.permission_step = 0;
        self.s().set_permission_step(0);
        self.set_card(NotchCard::Permission);
    }

    fn permission_action(&mut self) {
        let step = self.permission_step as usize;
        if self.permission_opened[step] {
            self.advance_permission();
            return;
        }
        self.permission_opened[step] = true;
        self.s().set_permission_opened(model(self.permission_opened.to_vec()));
        match step {
            0 => {
                // Windows has no consent prompt for desktop apps: try the microphone, and if a privacy
                // switch blocks it, open that page (the button now reads Continue)
                // a failure to open it arrives as an audio error, which opens that page
                self.live.mic_probe = true;
                let device = self.input_name();
                self.live.capture.start(device.as_deref());
                after(1.0, |a| {
                    a.live.mic_probe = false;
                    a.update_mic();
                });
                self.advance_permission();
            }
            1 => self.advance_permission(), // Windows lets desktop apps capture the screen
            _ => {
                os::set_start_with_windows(true);
                self.advance_permission();
            }
        }
    }

    fn advance_permission(&mut self) {
        if self.permission_step < 2 {
            self.permission_step += 1;
            self.s().set_permission_step(self.permission_step);
            self.set_card(NotchCard::Permission);
        } else {
            self.set_card(NotchCard::AllSet);
        }
    }

    fn skip_step(&mut self) {
        match self.notch_card {
            NotchCard::Permission => self.advance_permission(),
            NotchCard::AllSet => self.meet(),
            _ => {}
        }
    }

    /// "Meet HeyDecent" on the All set card: straight into the hands-on tour.
    pub fn meet(&mut self) {
        self.set_notch_mode(NotchMode::Idle);
        if self.buddies {
            self.spawn("shippy");
            self.spawn("research-buddy");
        }
        self.start_tour();
    }

    fn spawn(&mut self, id: &str) {
        if self.agent(id).is_some() {
            return;
        }
        if let Some(a) = data::agents().into_iter().find(|a| a.id == id) {
            if a.unread {
                self.stack.push(id.into());
            }
            self.agents.push(a);
            self.push_agents();
        }
    }

    fn spawn_quietly(&mut self, id: &str) {
        if self.agent(id).is_none()
            && let Some(a) = data::agents().into_iter().find(|a| a.id == id)
        {
            self.agents.push(a);
            self.push_agents();
        }
    }

    // ── tour (phase D) ─────────────────────────────────────────────────────

    pub fn start_tour(&mut self) {
        self.set_phase(Phase::Tour);
        self.tour_step = 0;
        self.tour_done = [false; 7];
        self.reset_interview();
        self.fly_start = None;
        self.set_status("waiting for you...");
        self.show_setup();
        self.push_tour();
        self.retarget_card();
        self.update_mic();
    }

    /// Tour steps in order. Without Buddies there's no interview and no "one more thing" reveal.
    fn tour_steps(&self) -> &'static [i32] {
        if self.buddies { &[0, 1, 2, 3, 4, 5, 6] } else { &[0, 1, 3, 4, 5] }
    }

    fn tour_index(&self) -> usize {
        self.tour_steps().iter().position(|&s| s == self.tour_step).unwrap_or(0)
    }

    fn tour_next(&mut self) {
        let (steps, i) = (self.tour_steps(), self.tour_index());
        match steps.get(i + 1) {
            Some(&next) => self.go_to_tour(next),
            None => self.finish_tour(),
        }
    }

    fn tour_back(&mut self) {
        let (steps, i) = (self.tour_steps(), self.tour_index());
        if i > 0 {
            self.go_to_tour(steps[i - 1]);
        }
    }

    pub fn go_to_tour(&mut self, step: i32) {
        self.clear_annotation();
        self.tour_step = step.clamp(0, 6);
        self.set_status("waiting for you...");
        self.push_tour();
        self.retarget_card();
        if self.tour_step == 2 && self.bubbles.is_empty() {
            self.start_interview();
        }
        if self.tour_step == 5 && self.notch_mode == NotchMode::TextMode {
            self.close_text_mode();
        }
        self.update_mic();
    }

    pub fn finish_tour(&mut self) {
        self.hide_setup();
        self.clear_annotation();
        if let Some(p) = onboarded_marker() {
            if let Some(d) = p.parent() {
                std::fs::create_dir_all(d).ok();
            }
            std::fs::write(p, b"1").ok();
        }
        self.enter_main(self.buddies);
        after(0.8, |a| {
            let text = format!("(^_^)v hold {} + {} and i'll help you with anything", a.keys[0][0].to_lowercase(), a.keys[0][1].to_lowercase());
            a.say(&text, 5.0);
        });
    }

    pub fn enter_main(&mut self, open_home: bool) {
        self.set_phase(Phase::Main);
        if !self.buddies {
            self.agents.clear();
            self.stack.clear();
            self.push_agents();
            self.update_notch_target();
            self.update_mic();
            return;
        }
        let all = data::agents();
        for a in &all {
            if self.agent(&a.id).is_none() {
                self.agents.push(a.clone());
            }
        }
        let order = |id: &str| all.iter().position(|a| a.id == id).unwrap_or(usize::MAX);
        self.agents.sort_by_key(|a| order(&a.id));
        self.stack = self.agents.iter().filter(|a| a.unread).map(|a| a.id.clone()).collect();
        self.push_agents();
        self.update_notch_target();
        if open_home {
            self.open_home("suggestions");
        }
        self.update_mic();
    }

    fn reset_interview(&mut self) {
        self.bubbles.clear();
        self.interview_index = 0;
        self.interview_finished = false;
        self.interview_speaking = false;
        self.each(|s| s.set_interview_typed("".into()));
    }

    pub fn start_interview(&mut self) {
        self.reset_interview();
        self.speak_bubbles(data::interview_intro(), None);
    }

    fn speak_bubbles(&mut self, lines: Vec<String>, then: Option<Box<dyn FnOnce(&mut App)>>) {
        self.interview_speaking = true;
        self.set_voice(Voice::Speaking);
        self.push_tour();
        let generation = self.generation;
        let n = lines.len();
        for (i, line) in lines.into_iter().enumerate() {
            after(0.15 + i as f64 * 0.9, move |a| {
                if a.generation != generation {
                    return;
                }
                a.bubbles.push(line);
                if a.bubbles.len() > 5 {
                    let extra = a.bubbles.len() - 5;
                    a.bubbles.drain(..extra);
                }
                a.push_tour();
            });
        }
        after(0.15 + n as f64 * 0.9, move |a| {
            if a.generation != generation {
                return;
            }
            a.interview_speaking = false;
            if a.voice == Voice::Speaking {
                a.set_voice(Voice::Idle);
            }
            a.push_tour();
            if let Some(then) = then {
                then(a);
            }
        });
    }

    pub fn answer_interview(&mut self) {
        if self.interview_finished || self.interview_speaking {
            return;
        }
        let i = self.interview_index;
        self.each(|s| s.set_interview_typed("".into()));
        self.bubbles.clear();
        self.push_tour();
        self.set_voice(Voice::Thinking);
        after(0.8, move |a| {
            if i + 1 < data::INTERVIEW_QUESTIONS.len() {
                a.interview_index = i + 1;
                a.speak_bubbles(vec![data::interview_ack(i), data::INTERVIEW_QUESTIONS[i + 1].into()], None);
            } else {
                a.speak_bubbles(
                    data::interview_closing(),
                    Some(Box::new(|a: &mut App| {
                        a.interview_finished = true;
                        a.tour_done[2] = true;
                        for id in ["build-desk", "market-radar", "vibe-lab"] {
                            a.spawn_quietly(id);
                        }
                        a.push_tour();
                    })),
                );
            }
        });
    }

    // ── voice (push to talk, simulated) ────────────────────────────────────

    fn talk_allowed(&self) -> bool {
        matches!(self.phase, Phase::Tour | Phase::Main)
    }

    pub fn push_to_talk_began(&mut self) {
        if !self.talk_allowed() {
            return;
        }
        if self.phase == Phase::Tour && ((self.tour_step == 2 && (self.interview_speaking || self.interview_finished)) || self.tour_step == 6) {
            return;
        }
        self.generation += 1;
        self.clear_annotation();
        self.hide_reply();
        self.cursor.begin_stroke();
        self.set_cursor_mode(Mode::Listening);
        self.set_voice(Voice::Listening);
        self.set_status("listening...");
        if self.phase == Phase::Tour && self.tour_step == 2 {
            // the interview stays scripted (it creates Buddies)
            self.update_mic();
            return;
        }
        self.begin_listening();
    }

    pub fn push_to_talk_ended(&mut self) {
        if self.voice != Voice::Listening {
            return;
        }
        let length = self.cursor.end_stroke();
        let drawn = if length > 140.0 { live::extract_loop(self.cursor.stroke()).unwrap_or_default() } else { Vec::new() };
        if self.phase == Phase::Tour && self.tour_step == 2 {
            self.think(App::answer_interview);
            self.update_mic();
            return;
        }
        if self.phase == Phase::Tour && self.tour_step == 4 && drawn.is_empty() {
            self.cancel_listening();
            self.set_voice(Voice::Idle);
            self.set_cursor_mode(Mode::Pointer);
            self.set_status("waiting for you...");
            self.update_mic();
            self.speak("try drawing a little loop with the mouse while you hold the keys", None);
            return;
        }
        self.set_voice(Voice::Thinking);
        self.set_cursor_mode(Mode::Thinking);
        if self.phase == Phase::Tour {
            self.set_status("thinking...");
        }
        self.end_listening(drawn);
        self.update_mic();
    }

    /// Scripted beat used by the interview (which stays on demo data with Buddies).
    fn think(&mut self, then: impl FnOnce(&mut App) + 'static) {
        let generation = self.generation;
        self.set_voice(Voice::Thinking);
        self.set_cursor_mode(Mode::Thinking);
        if self.phase == Phase::Tour && self.tour_step != 2 {
            self.set_status("thinking...");
        }
        after(1.0, move |a| {
            if a.generation == generation {
                then(a);
            }
        });
    }

    /// Streams words into the bubble (0.11 s each), holds, then fades. Returns the streaming time.
    pub fn say(&mut self, text: &str, hold: f64) -> f64 {
        self.cursor.say_generation += 1;
        let generation = self.cursor.say_generation;
        let words: Vec<String> = text.split(' ').map(str::to_string).collect();
        self.s().set_bubble("".into());
        self.s().set_bubble_visible(true);
        let step = 0.11;
        for i in 0..words.len() {
            let shown = words[..=i].join(" ");
            after(i as f64 * step, move |a| {
                if a.cursor.say_generation == generation {
                    a.s().set_bubble(shown.into());
                }
            });
        }
        let duration = words.len() as f64 * step;
        after(duration + hold, move |a| {
            if a.cursor.say_generation == generation {
                a.s().set_bubble_visible(false);
            }
        });
        duration
    }

    // ── text mode ──────────────────────────────────────────────────────────

    pub fn control_double_tapped(&mut self) {
        if !self.talk_allowed() {
            return;
        }
        if self.notch_mode == NotchMode::TextMode {
            self.close_text_mode();
            return;
        }
        if matches!(self.notch_mode, NotchMode::Home | NotchMode::Peek) {
            return;
        }
        self.open_text_mode();
        if self.phase == Phase::Tour && self.tour_step == 5 {
            self.tour_done[5] = true;
            self.push_tour();
            after(0.4, |a| {
                a.say("found it. that box is always a double-tap away (ˆ▽ˆ)", 4.0);
            });
        }
    }

    pub fn open_text_mode(&mut self) {
        self.set_notch_mode(NotchMode::TextMode);
    }

    fn close_text_mode(&mut self) {
        self.set_notch_mode(NotchMode::Idle);
        self.s().set_text_input("".into());
    }

    fn submit_text(&mut self) {
        let text = self.s().get_text_input().trim().to_string();
        if text.is_empty() {
            return;
        }
        self.close_text_mode();
        self.generation += 1;
        self.clear_annotation();
        self.ask(text);
    }

    // ── drawing ────────────────────────────────────────────────────────────

    /// Circles `(cx, cy)` (tour and demo drawings).
    fn draw(&mut self, cx: f64, cy: f64, rx: f64, ry: f64, label: &str) {
        let now = self.now();
        self.cursor.draw(Mark::Circle { c: (cx, cy), r: (rx, ry) }, label, None, false, now);
    }

    fn clear_annotation(&mut self) {
        let now = self.now();
        self.cursor.clear_annotation(now);
    }

    /// The marks as Slint paints them.
    fn push_marks(&self) {
        const CURSOR: [u32; 4] = [0xF17266, 0x5894F8, 0xD6B04C, 0x6DC797];
        let s = self.s();
        let cursor = CURSOR[s.get_cursor_color().clamp(0, 3) as usize];
        let numbers = self.cursor.shows_numbers();
        let screen = (self.w, self.h);
        let views: Vec<ui::MarkView> = self.cursor.annotations.iter().map(|a| mark_view(a, cursor, numbers, screen)).collect();
        s.set_marks(model(views));
        s.set_marks_visible(self.cursor.cleared_at.is_none());
    }

    /// Main-mode demo: circle the Buddy stack (or the notch when there's none).
    fn draw_demo_annotation(&mut self) {
        let collapsed = self.s().get_stack_collapsed();
        if !self.stack.is_empty() && !collapsed {
            let count = self.stack.len() as f64;
            let top = 54.0 + 18.0 + 8.0;
            let height = count * 40.0 + (count - 1.0) * 8.0;
            self.draw(self.w - 24.0 - 21.0, top + height / 2.0, 34.0, height / 2.0 + 14.0, "your buddies");
        } else {
            self.draw(self.w / 2.0, self.hw.1 + 40.0, 110.0, 26.0, "i live up here");
        }
    }

    pub fn draw_photos_demo(&mut self) {
        self.draw(self.w * 0.3, self.h * 0.45, 60.0, 40.0, "photos app");
    }

    // ── home ───────────────────────────────────────────────────────────────

    fn first_unread_or_suggestions(&self) -> String {
        self.agents.iter().find(|a| a.unread).map_or_else(|| "suggestions".into(), |a| a.id.clone())
    }

    pub fn notch_clicked(&mut self) {
        if self.phase == Phase::Main && matches!(self.notch_mode, NotchMode::Idle | NotchMode::Peek) {
            let id = self.first_unread_or_suggestions();
            self.open_home(&id);
        }
    }

    pub fn open_peek(&mut self) {
        self.push_recent();
        self.set_notch_mode(NotchMode::Peek);
    }

    fn close_peek(&mut self) {
        if self.notch_mode == NotchMode::Peek {
            self.set_notch_mode(NotchMode::Idle);
        }
    }

    pub fn open_home(&mut self, id: &str) {
        // without Buddies, Home is just Settings
        if !self.buddies {
            self.open_settings(0);
            return;
        }
        self.select_agent(id);
        self.set_notch_mode(NotchMode::Home);
    }

    /// `section` < 0: the page you were last on.
    pub fn open_settings(&mut self, section: i32) {
        let section = if section < 0 { self.last_section } else { section };
        self.last_section = section;
        if self.notch_mode == NotchMode::Peek {
            self.close_peek();
        }
        if self.notch_mode != NotchMode::Home {
            self.set_notch_mode(NotchMode::Home);
        }
        self.route_settings = true;
        self.route_chat = false;
        self.preview = None;
        let s = self.s();
        s.set_section(section);
        s.set_profile_open(false);
        self.push_agents();
        self.push_accent();
        self.push_pages();
        self.load_memory_text();
    }

    /// The main session's conversation (or, with `session`, an agent's), in the notch window.
    pub fn open_chat(&mut self, session: Option<String>) {
        if self.notch_mode == NotchMode::Peek {
            self.close_peek();
        }
        if self.notch_mode != NotchMode::Home {
            self.set_notch_mode(NotchMode::Home);
        }
        self.route_settings = false;
        self.route_chat = true;
        self.session = session;
        self.preview = None;
        self.s().set_profile_open(false);
        self.screen.global::<ui::St>().set_chat_route(i32::from(self.session.is_some()));
        self.live.brain.agents.set_watching(self.session.clone());
        if let Some(id) = &self.session {
            crate::brain::sessions::store().update_session(id, |s| s.unread = false);
        }
        self.push_agents();
        self.push_accent();
        self.push_chat();
    }

    /// Settings pages and the conversation each glow in their own color; toggles and rings pick it up.
    fn push_accent(&self) {
        // the order of SettingsInfo.accents (ui/settings/common.slint)
        const ACCENTS: [u32; 13] = [0xB49BEE, 0xF58DC4, 0xF7B955, 0x6FD6E0, 0x7FB2FF, 0x7FB2FF, 0xB49BEE, 0xB49BEE, 0x7EE0A6, 0xF59C7A, 0x6FD6E0, 0xF7B955, 0x7FB2FF];
        let rgb = if self.route_settings {
            ACCENTS[self.last_section.clamp(0, 12) as usize]
        } else if self.route_chat && self.session.is_some() {
            0x6FD6E0
        } else {
            0x7FB2FF
        };
        self.screen.global::<ui::Accent>().set_current(slint::Color::from_rgb_u8((rgb >> 16) as u8, (rgb >> 8) as u8, rgb as u8));
    }

    pub fn close_home(&mut self) {
        let s = self.s();
        s.set_modal(Modal::None);
        s.set_shortcuts_popover(false);
        self.set_notch_mode(NotchMode::Idle);
    }

    pub fn select_agent(&mut self, id: &str) {
        self.selected = id.into();
        self.preview = None;
        self.route_settings = false;
        self.route_chat = false;
        self.s().set_profile_open(false);
        self.s().set_chat_typing(false);
        if id != "suggestions" {
            if let Some(a) = self.agent_mut(id) {
                a.unread = false;
            }
            self.stack.retain(|s| s != id);
            if self.toast.as_deref() == Some(id) {
                self.toast = None;
            }
        }
        self.push_agents();
        self.update_notch_target();
    }

    fn respond_suggestion(&mut self, accept: bool) {
        let i = self.suggestion_index as usize;
        if accept {
            self.accepted[i] = true;
            let sug = &data::suggestions()[i];
            let (agent, title) = (sug.agent, sug.title);
            if let Some(a) = self.agents.iter_mut().find(|a| a.name == agent) {
                a.status = Status::Working;
                a.messages.push(data::Msg::new(Role::Agent, format!("On it! {title}.")));
                a.latest = "Working on it now.".into();
            }
            self.say("on it! i'll ping you when it's done (ˆ▽ˆ)", 3.0);
        }
        self.suggestion_index = (self.suggestion_index + 1) % 3;
        let left = 3 - self.accepted.iter().filter(|a| **a).count() as i32;
        if let Some(s) = self.agent_mut("suggestions") {
            s.badge = left.max(0);
        }
        self.push_agents();
    }

    fn send_chat(&mut self, id: &str, text: &str) {
        let text = text.trim().to_string();
        if text.is_empty() {
            return;
        }
        if let Some(a) = self.agent_mut(id) {
            a.messages.push(data::Msg::new(Role::User, text.clone()));
            a.messages.push(data::Msg::new(Role::Activity, "Working on it…"));
            a.status = Status::Working;
        }
        self.s().set_chat_draft("".into());
        self.push_agents();
        let id = id.to_string();
        after(1.6, move |a| {
            if let Some(ag) = a.agent_mut(&id) {
                if let Some(i) = ag.messages.iter().rposition(|m| m.role == Role::Activity) {
                    ag.messages.remove(i);
                }
                ag.messages.push(data::Msg::new(Role::Agent, format!("Got it. I'll take care of “{text}” and drop the result here when it's ready.")));
                ag.status = Status::Done;
                ag.latest = format!("I'll take care of “{text}”.");
            }
            a.push_agents();
        });
    }

    fn hold_talk(&mut self, id: &str, down: bool) {
        if down {
            self.set_voice(Voice::Listening);
            self.set_cursor_mode(Mode::Listening);
            self.s().set_holding_talk(true);
            self.update_mic();
        } else {
            self.s().set_holding_talk(false);
            self.set_cursor_mode(Mode::Pointer);
            self.set_voice(Voice::Thinking);
            self.update_mic();
            let id = id.to_string();
            after(0.6, move |a| {
                a.set_voice(Voice::Idle);
                let next = a.agent(&id).and_then(|x| x.next_steps.first().cloned()).unwrap_or_else(|| "Can you keep going?".into());
                a.send_chat(&id, &next);
            });
        }
    }

    fn create_buddy(&mut self, name: &str, job: &str, palette: i32) {
        let name = name.trim();
        self.rng ^= self.clock.elapsed().as_nanos() as u64;
        let id = format!("custom-{:06x}", self.rng & 0xFF_FFFF);
        let task = if job.trim().is_empty() { "Ready when you are.".to_string() } else { job.to_string() };
        let greeting = format!("Hi! I'm {name}. {}", if job.trim().is_empty() { "Tell me what you need." } else { "I'll get started on that now." });
        self.agents.push(data::Agent {
            id: id.clone(),
            name: name.into(),
            role: "Helper".into(),
            summary: task.clone(),
            description: task.clone(),
            palette,
            background: 0xEDE6_F7,
            time: "Now".into(),
            unread: false,
            badge: 0,
            suggestions: false,
            status: Status::Working,
            artifacts: Vec::new(),
            messages: vec![data::Msg::new(Role::Agent, greeting)],
            next_steps: Vec::new(),
            latest: task,
        });
        self.s().set_modal(Modal::None);
        self.select_agent(&id);
    }

    // ── top right ──────────────────────────────────────────────────────────

    pub fn show_toast(&mut self, id: &str) {
        self.s().set_toast_history_open(false);
        self.toast = Some(id.into());
        self.push_agents();
    }

    fn dismiss_toast(&mut self) {
        self.toast = None;
        self.push_agents();
    }

    fn mark_read(&mut self, id: &str) {
        if let Some(a) = self.agent_mut(id) {
            a.unread = false;
        }
        self.stack.retain(|s| s != id);
        self.push_agents();
        self.update_notch_target();
    }

    // ── settings ───────────────────────────────────────────────────────────

    fn setting_changed(&mut self, key: &str) {
        self.save_pref(key);
        let s = self.s();
        match key {
            "show-in-taskbar" => os::show_taskbar_button(s.get_show_in_taskbar()),
            "show-in-recordings" => {
                let on = s.get_show_in_recordings();
                for h in [self.screen_hwnd, self.setup_hwnd].into_iter().flatten() {
                    os::set_capturable(h, on);
                }
            }
            "hide-cursor" => self.push_cursor_shown(),
            "home-search" => self.push_agents(),
            "integration-search" | "language-search" => self.push_lists(),
            _ => {}
        }
    }

    pub fn replay_tour(&mut self) {
        self.s().set_modal(Modal::None);
        self.close_home();
        self.generation += 1;
        self.toast = None;
        self.push_agents();
        self.start_tour();
    }

    fn pick_input_device(&mut self, name: &str) {
        self.input_device = name.into();
        self.each(|s| s.set_input_device(name.into()));
        if self.live.capture.running() {
            let device = self.input_name();
            self.live.capture.restart(device.as_deref());
        }
    }

    /// The microphone is open only while something shows its level.
    fn mic_wanted(&self) -> bool {
        self.voice == Voice::Listening || self.live.dictating || (self.phase == Phase::Tour && self.tour_step == 0) || self.mic_test
    }

    fn update_mic(&mut self) {
        let wanted = self.mic_wanted();
        if wanted && !self.live.capture.running() {
            let device = self.input_name();
            self.live.capture.start(device.as_deref());
        } else if !wanted && self.live.capture.running() && !self.live.mic_probe {
            self.live.capture.stop();
        }
    }

    // ── keys ───────────────────────────────────────────────────────────────

    pub fn on_key(&mut self, key: os::Key, down: bool) {
        // Esc stops Decent while it's clicking and typing (its own presses never reach here)
        if key == os::Key::Esc && down && self.live.pc.control.is_acting() {
            self.live.pc.control.stop();
            self.cancel_turn();
            self.say("stopped.", 2.0);
        }
        let Some(flags) = self.keyboard.modifiers(key, down) else { return };
        let (ctrl, alt) = (flags & CTRL != 0, flags & ALT != 0);
        self.each(|s| {
            s.set_held_ctrl(ctrl);
            s.set_held_alt(alt);
        });

        if self.recording >= 0 {
            if flags == 0 {
                if self.recorded != 0 {
                    let r = self.recorded;
                    let labels: Vec<String> = [(CTRL, "Ctrl"), (ALT, "Alt"), (SHIFT, "Shift"), (WIN, "Win")]
                        .iter()
                        .filter(|(b, _)| r & b != 0)
                        .map(|(_, n)| (*n).to_string())
                        .collect();
                    // text mode is a double tap of one key; hands-free is the dictation chord twice
                    let labels = match self.recording {
                        1 => labels.iter().take(1).chain(labels.iter().take(1)).cloned().collect(),
                        3 => labels.iter().chain(labels.iter()).cloned().collect(),
                        _ => labels,
                    };
                    self.keys[self.recording as usize] = labels;
                    self.recording = -1;
                    self.recorded = 0;
                    self.apply_shortcuts();
                }
            } else {
                self.recorded |= flags;
            }
            self.keyboard.skip(flags);
            return;
        }

        // a chord with the Win key: releasing it would open the Start menu, so mask that while it's held
        if flags & WIN != 0 && (flags == self.keyboard.dictate || flags == self.keyboard.talk) {
            os::mask_start_menu();
        }
        for event in self.keyboard.events(flags, self.now()) {
            match event {
                KeyEvent::TalkBegan => self.push_to_talk_began(),
                KeyEvent::TalkEnded => self.push_to_talk_ended(),
                KeyEvent::DoubleCtrl => self.control_double_tapped(),
                KeyEvent::DictationBegan { hands_free } => self.dictation_began(hands_free),
                KeyEvent::DictationEnded { insert } => self.dictation_ended(insert),
            }
        }
    }

    // ── the frame ──────────────────────────────────────────────────────────

    #[allow(clippy::too_many_lines)] // one pass over everything that moves, like WindowRegistry.tick
    fn tick(&mut self) {
        let now = self.now();
        let dt = (now - self.last_frame).clamp(0.0, 0.1);
        self.last_frame = now;
        let (mx, my) = self.pointer();
        let screen = self.screen.clone_strong();
        let s = screen.global::<S>();

        // Slint's winit backend may swap the native window (first show, hide/show) or rewrite its
        // styles: whenever the live one isn't a click-through overlay, make it one again, otherwise
        // a full-screen window would swallow every click on the desktop
        let live = os::hwnd(screen.window());
        if live != self.screen_hwnd || live.is_some_and(|h| !os::is_overlay(h)) {
            self.screen_hwnd = live;
            self.click_through = None;
            if let Some(h) = live {
                os::make_overlay(h);
                os::set_activatable(h, self.activatable);
                os::set_capturable(h, s.get_show_in_recordings());
                os::keep_on_top(h);
            }
        }

        // once a second: stay on top, step aside for full-screen apps, follow monitor changes
        if now - self.last_second > 1.0 {
            self.last_second = now;
            if let Some(h) = self.screen_hwnd {
                let ours: Vec<os::Hwnd> = [self.screen_hwnd, self.setup_hwnd].into_iter().flatten().collect();
                let hide = os::fullscreen_app_in_front(&ours);
                if hide != self.hidden {
                    self.hidden = hide;
                    if hide { self.screen.hide().ok(); } else { self.screen.show().ok(); }
                }
                if !self.hidden {
                    os::keep_on_top(h);
                }
            }
            if os::primary_monitor() != self.monitor || f64::from(self.screen.window().scale_factor()) != self.scale {
                self.place_screen();
            }
        }

        // what takes clicks
        let inside = |r: (f64, f64, f64, f64)| mx >= r.0 && mx < r.0 + r.2 && my >= r.1 && my < r.1 + r.3;
        let notch = self.notch_rect();
        let mut hit = inside(notch);
        if self.notch_mode == NotchMode::Home && s.get_shortcuts_popover() {
            // it hangs below Home's sidebar (home.slint)
            hit |= inside((notch.0 + 187.0 - 150.0, notch.3 - 15.0, 300.0, 200.0));
        }
        if !self.stack.is_empty() {
            let n = if s.get_stack_collapsed() { 0.0 } else { self.stack.len() as f64 };
            hit |= inside((self.w - 70.0, 52.0, 70.0, 34.0 + n * 48.0 + 10.0));
        }
        if self.toast.is_some() {
            hit |= inside((self.w - 300.0, 60.0, 300.0, f64::from(self.screen.get_toast_height()) + 10.0));
        }
        if let Some(h) = self.screen_hwnd
            && self.click_through != Some(!hit)
        {
            self.click_through = Some(!hit);
            os::set_click_through(h, !hit);
        }

        // click outside closes Home, text mode and the peek
        let down = os::mouse_down();
        if down && !self.was_mouse_down && !inside(notch) {
            match self.notch_mode {
                NotchMode::Home => self.close_home(),
                NotchMode::TextMode => self.close_text_mode(),
                NotchMode::Peek => self.close_peek(),
                _ => {}
            }
        }
        if !down && self.was_mouse_down {
            // the user may have dragged the setup card
            self.read_setup_center();
        }
        self.was_mouse_down = down;

        // the companion cursor (on this screen only)
        if mx >= -1.0 && my >= -1.0 && mx <= self.w + 1.0 && my <= self.h + 2.0 && self.cursor.update(mx, my, now) {
            let (cx, cy) = (self.cursor.x as f32, self.cursor.y as f32);
            if (cx, cy) != self.pushed_cursor {
                self.pushed_cursor = (cx, cy);
                s.set_cursor_x(cx);
                s.set_cursor_y(cy);
            }
        }
        if self.cursor.has_ink() || self.had_ink {
            let [halo, glow, core] = self.cursor.ink_paths(now);
            s.set_ink_halo(halo.into());
            s.set_ink_glow(glow.into());
            s.set_ink_core(core.into());
            self.had_ink = self.cursor.has_ink();
        }
        if std::mem::take(&mut self.cursor.marks_dirty) {
            self.push_marks();
        }
        // the bubble beside the cursor, clear of the marks
        if s.get_bubble_visible() {
            let text = s.get_bubble();
            let size = marks::bubble_size(&text, 310.0);
            let (bx, by) = marks::bubble_origin((self.cursor.x, self.cursor.y), size, &self.cursor.occupied(), (self.w, self.h));
            s.set_bubble_x(bx as f32);
            s.set_bubble_y(by as f32);
            s.set_bubble_flip(bx + size.0 / 2.0 < self.cursor.x);
        }
        match self.cursor.pulse {
            Some(((px, py), t)) => {
                s.set_pulse_x(px as f32);
                s.set_pulse_y(py as f32);
                s.set_pulse_phase(ease_out((now - t) / 0.6) as f32);
            }
            None if s.get_pulse_phase() >= 0.0 => s.set_pulse_phase(-1.0),
            None => {}
        }
        let over = matches!(self.notch_mode, NotchMode::Home | NotchMode::Peek | NotchMode::TextMode | NotchMode::Card) && inside(notch);
        if over != s.get_cursor_over_notch() {
            s.set_cursor_over_notch(over);
        }

        // hover to peek
        if self.phase == Phase::Main {
            match self.notch_mode {
                NotchMode::Idle => {
                    self.leave_start = None;
                    if s.get_quick_peek() && self.voice == Voice::Idle {
                        let (hw, hh) = self.hw;
                        let hot = (self.w / 2.0 - hw / 2.0 - 40.0, 0.0, hw + 80.0, hh + 2.0);
                        if inside(hot) {
                            let start = *self.hover_start.get_or_insert(now);
                            if now - start > 0.15 {
                                self.hover_start = None;
                                self.open_peek();
                            }
                        } else {
                            self.hover_start = None;
                        }
                    } else {
                        self.hover_start = None;
                    }
                }
                NotchMode::Peek => {
                    self.hover_start = None;
                    let r = self.notch_rect();
                    if self.peek_pinned || inside((r.0 - 14.0, r.1 - 14.0, r.2 + 28.0, r.3 + 28.0)) {
                        self.leave_start = None;
                    } else {
                        let start = *self.leave_start.get_or_insert(now);
                        if now - start > 0.35 {
                            self.leave_start = None;
                            self.close_peek();
                        }
                    }
                }
                _ => {
                    self.hover_start = None;
                    self.leave_start = None;
                }
            }
        }

        // springs
        let mut moved = false;
        for a in [&mut self.nw, &mut self.nh, &mut self.nr] {
            moved |= a.step(dt, now);
        }
        if moved {
            s.set_notch_w(self.nw.value as f32);
            s.set_notch_h(self.nh.value as f32);
            s.set_notch_r(self.nr.value.max(0.0) as f32);
        }
        if self.home.step(dt, now) || self.home.moving() {
            s.set_home_grow(self.home.value.clamp(0.0, 1.2) as f32);
        } else if self.home_shown && self.notch_mode != NotchMode::Home {
            self.home_shown = false;
            s.set_home_grow(0.0);
        }
        self.style_setup();
        // dragging the card: moved here rather than by the system's move loop, which would freeze
        // every frame (and the companion cursor) until the button is released
        let mut dragged = false;
        if let Some((ox, oy)) = self.card_drag {
            if os::mouse_down() && self.fly_start.is_none() {
                self.setup_center = Some((mx + ox, my + oy));
                dragged = true;
            } else {
                self.card_drag = None;
            }
        }
        let card_moving = self.card.0.step(dt, now) | self.card.1.step(dt, now);
        if card_moving || dragged || self.fly_start.is_some() {
            self.resize_setup();
        }

        // 15 Hz, whatever the display rate: microphone level and the voice bars
        if now - self.last_meter >= 1.0 / 15.0 {
            self.last_meter = now;
            let level = self.mic_level;
            self.each(|s| s.set_mic_level(level));
            if self.voice != Voice::Idle || self.interview_speaking {
                let base = match self.voice {
                    Voice::Listening => (self.mic_level * 1.4).max(0.25),
                    Voice::Speaking => 0.75,
                    _ => 0.3,
                };
                for i in 0..5 {
                    let center = 1.0 - (i as f32 - 2.0).abs() * 0.22;
                    let jitter = self.random(0.55, 1.15);
                    self.voice_levels[i] = (base * center * jitter).clamp(0.2, 1.0);
                }
                let levels = self.voice_levels.to_vec();
                self.each(|s| s.set_voice_levels(model(levels.clone())));
            }
        }

        // the tour's "circle anything" clip
        if self.phase == Phase::Tour && self.tour_step == 4
            && let Some(setup) = &self.setup
        {
            let (path, cx, cy, fade) = cursor::clip_frame(now);
            let ss = setup.global::<S>();
            ss.set_clip_loop(path.into());
            ss.set_clip_cursor_x(cx as f32);
            ss.set_clip_cursor_y(cy as f32);
            ss.set_clip_fade(fade as f32);
        }
    }
}

fn brand(b: &ui::Brand) {
    b.set_name(BRAND.name.into());
    b.set_agent(BRAND.agent.into());
    b.set_agents(BRAND.agents.into());
    b.set_version(BRAND.version.into());
}

/// Every UI request, routed to the app.
#[allow(clippy::too_many_lines)] // one line per callback
fn wire(s: &S) {
    s.on_blank(|t| t.trim().is_empty());
    s.on_get_started(|| { with(|a| a.set_onboarding_step(1)); });
    s.on_give_me_a_home(|| { with(App::give_me_a_home); });
    s.on_lets_start(|| { with(App::lets_start); });
    s.on_permission_action(|| { with(App::permission_action); });
    s.on_skip_step(|| { with(App::skip_step); });
    s.on_start_setup_over(|| { with(App::begin_onboarding); });
    s.on_meet(|| { with(App::meet); });
    s.on_tour_next(|| { with(App::tour_next); });
    s.on_tour_back(|| { with(App::tour_back); });
    s.on_skip_tour(|| { with(App::finish_tour); });
    s.on_finish_tour(|| { with(App::finish_tour); });
    s.on_answer_interview(|_| { with(App::answer_interview); });
    s.on_pick_input_device(|d| { with(|a| a.pick_input_device(&d)); });
    s.on_drag_onboarding(|| {
        with(|a| {
            a.read_setup_center();
            let (mx, my) = a.pointer();
            let (cx, cy) = a.setup_center.unwrap_or_else(|| {
                let (l, t, r, b) = a.work_area();
                ((l + r) / 2.0, (t + b) / 2.0 - 10.0)
            });
            a.card_drag = Some((cx - mx, cy - my));
        });
    });

    s.on_notch_clicked(|| { with(App::notch_clicked); });
    s.on_open_chat(|| { with(|a| a.open_chat(None)); });
    s.on_open_home(|id| { with(|a| a.open_home(&id)); });
    s.on_open_settings(|i| { with(|a| a.open_settings(i)); });
    s.on_set_section(|i| { with(|a| a.open_settings(i)); });
    s.on_close_home(|| { with(App::close_home); });
    s.on_compact_view(|| {
        with(|a| {
            a.close_home();
            after(0.35, App::open_peek);
        });
    });
    s.on_select_agent(|id| { with(|a| a.select_agent(&id)); });
    s.on_back_from_settings(|| { with(|a| { let id = a.selected.clone(); a.select_agent(&id); }); });
    s.on_suggestion_step(|d| { with(|a| { a.suggestion_index = (a.suggestion_index + d).clamp(0, 2); a.push_agents(); }); });
    s.on_respond_suggestion(|yes| { with(|a| a.respond_suggestion(yes)); });
    s.on_adjust_suggestion(|| {
        with(|a| {
            let title = data::suggestions()[a.suggestion_index as usize].title;
            a.s().set_modal(Modal::None);
            a.close_home();
            a.s().set_text_input(format!("Adjust: {title}").into());
            after(0.3, App::open_text_mode);
        });
    });
    s.on_send_chat(|id, text| { with(|a| a.send_chat(&id, &text)); });
    s.on_hold_talk(|id, down| { with(|a| a.hold_talk(&id, down)); });
    s.on_open_preview(|art| {
        with(|a| {
            a.preview = [data::BRIEF, data::HERO, data::HERO_ALT, data::PLAN].into_iter().find(|x| x.id == art.id.as_str());
            a.push_agents();
        });
    });
    s.on_close_preview(|| { with(|a| { a.preview = None; a.push_agents(); }); });
    s.on_copy_message(|text| {
        os::copy(&text);
        with(|a| a.say("copied!", 1.2));
    });
    s.on_preview_open_in_app(|| { with(|a| a.say("opening it… (demo)", 2.0)); });
    s.on_preview_show_folder(|| {
        if let Some(home) = std::env::var_os("USERPROFILE") {
            os::open(&home.to_string_lossy());
        }
    });
    s.on_create_buddy(|name, job, p| { with(|a| a.create_buddy(&name, &job, p)); });
    s.on_set_palette(|id, p| {
        with(|a| {
            if let Some(x) = a.agent_mut(&id) {
                x.palette = p;
            }
            a.push_agents();
        });
    });
    s.on_add_connector(|name, _url| {
        with(|a| {
            let name = name.trim().to_string();
            a.custom.push(name.clone());
            a.connected.push(name);
            a.s().set_modal(Modal::None);
            a.push_lists();
        });
    });
    s.on_remove_connector(|name| {
        with(|a| {
            a.custom.retain(|c| c != name.as_str());
            a.connected.retain(|c| c != name.as_str());
            a.push_lists();
        });
    });
    s.on_set_connected(|name, on| {
        with(|a| {
            a.connected.retain(|c| c != name.as_str());
            if on {
                a.connected.push(name.into());
            }
            a.push_lists();
        });
    });
    s.on_quit(|| { slint::quit_event_loop().ok(); });

    s.on_toast_dismiss(|| { with(App::dismiss_toast); });
    s.on_toast_close(|id| { with(|a| { a.mark_read(&id); a.dismiss_toast(); }); });
    s.on_toast_open(|id| { with(|a| { a.dismiss_toast(); a.open_home(&id); }); });
    s.on_toast_file(|id| {
        with(|a| {
            a.dismiss_toast();
            a.open_home(&id);
            a.preview = a.agent(&id).and_then(|x| x.artifacts.first().cloned());
            a.push_agents();
        });
    });
    s.on_toast_next(|id, text| { with(|a| { a.dismiss_toast(); a.open_home(&id); a.send_chat(&id, &text); }); });
    s.on_toast_follow_up(|id| {
        with(|a| {
            let name = a.agent(&id).map(|x| x.name.to_lowercase()).unwrap_or_default();
            let text = format!("hold {} + {} and talk to {name}", a.keys[0][0].to_lowercase(), a.keys[0][1].to_lowercase());
            a.say(&text, 3.0);
        });
    });
    s.on_toast_type(|| { with(|a| { a.dismiss_toast(); a.open_text_mode(); }); });
    s.on_stack_clicked(|id| {
        with(|a| {
            if a.toast.as_deref() == Some(id.as_str()) { a.dismiss_toast() } else { a.show_toast(&id) }
        });
    });

    s.on_text_submit(|| { with(App::submit_text); });
    s.on_text_close(|| { with(App::close_text_mode); });
    s.on_attach_file(|| {
        let file = rfd::FileDialog::new().set_title("Attach a file").pick_file();
        if let Some(f) = file {
            with(|a| {
                let name = f.file_name().map(|n| n.to_string_lossy().to_string()).unwrap_or_default();
                let mut text = a.s().get_text_input().to_string();
                if !text.is_empty() {
                    text.push(' ');
                }
                text.push_str(&format!("[{name}]"));
                a.s().set_text_input(text.into());
                a.screen.invoke_focus_text();
            });
        }
    });

    s.on_setting_changed(|key| { with(|a| a.setting_changed(&key)); });
    s.on_check_updates(|| {
        with(|a| {
            a.s().set_update_state(1);
            after(1.4, |a| {
                a.s().set_update_state(2);
                after(3.0, |a| a.s().set_update_state(0));
            });
        });
    });
    s.on_replay_tour(|| { with(App::replay_tour); });
    s.on_test_microphone(|| {
        with(|a| {
            a.mic_test = true;
            a.s().set_mic_test_active(true);
            a.update_mic();
            after(6.0, |a| {
                a.mic_test = false;
                a.s().set_mic_test_active(false);
                a.update_mic();
            });
        });
    });
    s.on_choose_folder(|| {
        if let Some(dir) = rfd::FileDialog::new().set_title("Use Folder").pick_folder() {
            let name = dir.file_name().map_or_else(|| dir.display().to_string(), |n| n.to_string_lossy().to_string());
            with(|a| a.s().set_agent_folder(name.into()));
        }
    });
    s.on_open_files_privacy(|| os::open("ms-settings:privacy-broadfilesystemaccess"));
    s.on_preview_voice(|name| { with(|a| a.say(&format!("hi! i'm {} (ˆ▽ˆ)", name.to_lowercase()), 1.6)); });
    s.on_record_shortcut(|id| {
        with(|a| {
            a.recording = if a.recording == id { -1 } else { id };
            a.recorded = 0;
            a.push_keys();
        });
    });
    s.on_reset_shortcuts(|| {
        with(|a| {
            a.keys = data::default_keys();
            a.recording = -1;
            a.apply_shortcuts();
        });
    });
}

/// QA hooks used by `-scene` (src/scenes.rs).
impl App {
    pub fn scene_setup_card(&mut self, card: NotchCard, step: i32) {
        self.hide_setup();
        self.set_phase(Phase::NotchSetup);
        self.permission_step = step;
        self.s().set_permission_step(step);
        self.set_card(card);
    }

    pub fn scene_onboarding_step(&mut self, step: i32) {
        self.begin_onboarding();
        self.set_onboarding_step(step);
        let (w, h) = self.card_size();
        self.card.0.snap(w);
        self.card.1.snap(h);
        self.resize_setup();
    }

    pub fn scene_tour(&mut self, step: i32) {
        self.start_tour();
        self.tour_step = step;
        self.push_tour();
        let (w, h) = self.card_size();
        self.card.0.snap(w);
        self.card.1.snap(h);
        self.resize_setup();
        if step == 2 {
            self.start_interview();
        }
        self.update_mic();
    }

    pub fn scene_main(&mut self) {
        self.hide_setup();
        self.enter_main(false);
    }

    pub fn scene_voice(&mut self, v: Voice, m: Mode) {
        self.scene_main();
        self.set_voice(v);
        self.set_cursor_mode(m);
    }

    pub fn scene_modal(&mut self, id: &str, modal: Modal) {
        self.scene_main();
        self.open_home(id);
        self.s().set_modal_arg(id.into());
        self.s().set_modal(modal);
    }

    pub fn s_modal(&self, m: Modal) {
        self.s().set_modal(m);
    }

    pub fn scene_preview(&mut self) {
        self.scene_main();
        self.open_home("research-buddy");
        self.preview = Some(data::BRIEF);
        self.push_agents();
    }

    pub fn scene_profile(&mut self) {
        self.scene_main();
        self.open_home("research-buddy");
        self.s().set_profile_open(true);
    }

    pub fn scene_popover(&mut self) {
        self.scene_main();
        self.open_home("suggestions");
        after(0.8, |a| a.s().set_shortcuts_popover(true));
    }

    /// One of each mark, quickly, to see them all (QA).
    pub fn scene_marks(&mut self) {
        use marks::Rect;
        let now = self.now();
        let c = &mut self.cursor;
        let all = [
            (Mark::Circle { c: (300.0, 260.0), r: (70.0, 40.0) }, "the start button", None),
            (Mark::Box(Rect::new(520.0, 200.0, 220.0, 110.0)), "this panel", None),
            (Mark::Underline((820.0, 300.0), (1060.0, 300.0)), "this line", None),
            (Mark::Arrow((1300.0, 420.0), (1180.0, 280.0)), "drag here", None),
            (Mark::Highlight(Rect::new(240.0, 520.0, 260.0, 24.0)), "", Some(0xF5C842)),
            (Mark::Cross((640.0, 540.0), 48.0), "not this", None),
            (Mark::Check((820.0, 540.0), 44.0), "this one", None),
            (Mark::Tap((1000.0, 540.0)), "click", None),
            (Mark::Note((1180.0, 560.0)), "Save first, then close the window.", None),
            (Mark::Path(vec![(260.0, 760.0), (360.0, 700.0), (480.0, 780.0), (600.0, 720.0)]), "route", Some(0x5FD08F)),
            (Mark::Spotlight(Rect::new(760.0, 690.0, 260.0, 90.0)), "look here", None),
        ];
        for (m, label, color) in all {
            c.draw_now(m, label, color, now);
        }
    }

    pub fn scene_draw_buddies(&mut self) {
        self.scene_main();
        after(0.5, App::draw_demo_annotation);
    }

    pub fn start(&mut self) {
        let done = onboarded_marker().is_some_and(|p| p.exists());
        if done {
            self.enter_main(false);
        } else {
            self.begin_onboarding();
        }
    }
}

/// One mark as Slint paints it (CursorOverlayView.AnnotationView).
fn mark_view(a: &crate::cursor::Drawn, cursor: u32, numbers: bool, screen: (f64, f64)) -> ui::MarkView {
    use marks::Rect;
    let rgb = |hex: u32, alpha: f64| slint::Color::from_argb_u8((alpha.clamp(0.0, 1.0) * 255.0) as u8, (hex >> 16) as u8, (hex >> 8) as u8, hex as u8);
    let hex = a.color.unwrap_or(cursor);
    let p = a.progress;
    // the pill matches the mark: the default blue for the cursor color, else the mark's color, deepened
    let pill = a.color.map_or(0x4F86F7, |c| {
        let d = |v: u32| ((v & 0xFF) as f64 * 0.82) as u32;
        (d(c >> 16) << 16) | (d(c >> 8) << 8) | d(c)
    });
    let mut v = ui::MarkView {
        stroke: marks::trimmed(&marks::strokes(&a.mark), p).into(),
        stroke_width: marks::stroke_width(&a.mark) as f32,
        glow: true,
        color: rgb(hex, 1.0),
        pill_color: rgb(pill, 1.0),
        text: a.label.as_str().into(),
        number: if numbers && a.is_step() { a.number as i32 } else { 0 },
        ..Default::default()
    };
    match &a.mark {
        Mark::Box(r) => {
            v.fill = marks::rounded_rect(&r.inset(-8.0, -8.0), 12.0, false).into();
            v.fill_color = rgb(hex, 0.10 * p);
        }
        Mark::Highlight(r) => {
            // a marker swipe, left to right
            let band = r.inset(-4.0, -2.0);
            if p > 0.0 {
                v.fill = marks::rounded_rect(&Rect::new(band.x, band.y, band.w * p, band.h), 4.0, false).into();
            }
            v.fill_color = rgb(hex, 0.32);
        }
        Mark::Spotlight(r) => {
            let hole = r.inset(-10.0, -10.0);
            v.fill = format!("M-50 -50 L10000 -50 L10000 10000 L-50 10000 Z {}", marks::rounded_rect(&hole, 14.0, true)).into();
            v.fill_color = rgb(0, 0.5 * p);
            v.evenodd = true;
            v.stroke = marks::rounded_rect(&hole, 14.0, false).into();
            v.stroke_width = 2.0;
            v.glow = false;
            v.color = rgb(hex, 0.9 * p);
        }
        Mark::Tap(pt) => {
            v.tap = true;
            (v.x, v.y) = (pt.0 as f32, pt.1 as f32);
            v.alpha = p as f32;
        }
        Mark::Note(pt) => {
            v.note = true;
            (v.x, v.y) = (pt.0 as f32, pt.1 as f32);
            // hang to the right of the pin, or to the left near the edge; keep it on screen
            let flip = pt.0 + 220.0 + 24.0 > screen.0;
            v.note_x = (if flip { pt.0 - 14.0 - 220.0 } else { pt.0 + 14.0 }) as f32;
            v.note_y = (pt.1 + 10.0).clamp(40.0, screen.1 - 60.0) as f32;
            v.note_shown = p > 0.3;
        }
        _ => {}
    }
    if let Some((x, y)) = a.label_center
        && (!a.label.is_empty() || v.number > 0)
    {
        v.pill = true;
        (v.pill_x, v.pill_y) = (x as f32, y as f32);
        v.pill_shown = p > 0.5;
    }
    v
}
