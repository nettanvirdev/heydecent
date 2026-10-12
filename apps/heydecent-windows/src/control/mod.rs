//! Decent using the PC for the user (ComputerControl.swift, MacBasics.swift, BackgroundControl.swift,
//! ScreenCapture.swift, MarkSnapper.swift): click, type, press keys, scroll, drag and open apps, plus the
//! background tools (media, PowerShell, Power Automate flows, PC info, apps, files, converting). Every
//! on-screen action returns a fresh screenshot and the front window's controls, so the brain can check each
//! step worked. Pure Rust, no Slint types; see README.md.
#![allow(dead_code)] // the app wires this in next

mod apps;
mod background;
mod basics;
pub mod capture;
mod input;
pub mod snap;
mod uia;
mod wic;

pub use snap::Rect;

use crate::brain::settings::{self, ControlMode};
use crate::brain::{PointTag, Shape, Shot, ToolDef, ToolResult};
use regex_lite::Regex;
use serde_json::{Value, json};
use std::collections::HashMap;
use std::ops::RangeInclusive;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, LazyLock, Mutex};
use std::thread::sleep;
use std::time::{Duration, Instant};

/// Marks the built-in PC tools among the request's tools ("win-" in hex, like the Mac's "mac-").
pub const SERVER_ID: &str = "77696E2D-0000-4000-8000-000000000001";
/// Most actions in one answer: Settings → Control's range.
pub const STEPS: RangeInclusive<u32> = 3..=25;
/// How long an approval question waits before the brain asks out loud instead.
pub const APPROVAL_TIMEOUT: Duration = Duration::from_secs(60);
/// Tools that never touch the screen (no screenshot after them).
const BACKGROUND: [&str; 7] = ["media", "powershell", "flow", "info", "apps", "files", "convert"];

/// Joins the multithreaded COM apartment (WIC, UI Automation, WinRT). Harmless when already joined.
pub(crate) fn com() {
    use windows::Win32::System::Com::{COINIT_MULTITHREADED, CoInitializeEx};
    let _ = unsafe { CoInitializeEx(None, COINIT_MULTITHREADED) };
}

pub(crate) fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain(Some(0)).collect()
}

/// A number from the brain's input (it sometimes sends "12" for 12).
pub(crate) fn number(v: &Value) -> Option<f64> {
    v.as_f64().or_else(|| v.as_str().and_then(|s| s.trim().parse().ok()))
}

fn text<'a>(a: &'a Value, key: &str) -> &'a str {
    a[key].as_str().unwrap_or("")
}

fn flag(a: &Value, key: &str) -> bool {
    a[key].as_bool().unwrap_or(false)
}

/// What the companion cursor does while Decent acts, in overlay coordinates.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Cue {
    /// Fly over to where it's about to act.
    Act { x: f64, y: f64 },
    /// Pulse there (the action happens now).
    Pulse { x: f64, y: f64 },
    /// Done acting: back to following the mouse.
    End,
}

/// Asks the user to OK something (one short sentence, e.g. "send the email to Sam"). Blocking: return
/// Some(true) for yes, Some(false) for no, None if they didn't answer. Called on a tool thread.
pub type Approver = Arc<dyn Fn(&str) -> Option<bool> + Send + Sync>;

/// What the UI does for Control. Both optional.
#[derive(Clone, Default)]
pub struct Hooks {
    /// Without one (or when it returns None, or after `APPROVAL_TIMEOUT`), the brain asks out loud and a
    /// "yes" next turn approves it, as on the Mac.
    pub approve: Option<Approver>,
    /// The companion's flights; called on tool threads (hop to the UI).
    pub cue: Option<Arc<dyn Fn(Cue) + Send + Sync>>,
}

enum Outcome {
    Done(String),
    /// Tried and it didn't work (the screen still comes back so the brain can see why).
    Failed(String),
    /// Not allowed (needs the user's OK, a password field…): nothing happened.
    Refused(String),
}

#[derive(Default)]
struct State {
    /// The screenshot the brain is looking at right now (the turn's, then each action's).
    shot: Option<Shot>,
    /// The controls from the latest look, by the id the brain sees, and their rects (physical pixels).
    elements: HashMap<u32, (uia::Element, Rect)>,
    steps: u32,
    /// What was done this turn, one line per action, saved with the answer so later turns know it happened.
    log: Vec<String>,
    /// Something the brain asked to do that needs the user's yes, and when.
    pending: Option<(String, Instant)>,
    /// The user said yes: this turn may do it.
    approved: bool,
    approved_what: Option<String>,
}

/// The PC tools. The host owns one (in an Arc) and calls it from the brain's worker threads.
pub struct Control {
    hooks: Hooks,
    /// The overlay's DPI scale (physical pixels per overlay unit).
    scale: Mutex<f64>,
    state: Mutex<State>,
    acting: AtomicBool,
    stopped: AtomicBool,
}

/// Clears the acting flag however a tool call ends.
struct Acting<'a>(&'a AtomicBool);

impl Drop for Acting<'_> {
    fn drop(&mut self) {
        self.0.store(false, Ordering::SeqCst);
    }
}

impl Control {
    /// `scale`: the overlay's DPI scale (1.5 at 150%).
    pub fn new(scale: f64, hooks: Hooks) -> Self {
        Self { hooks, scale: Mutex::new(scale), state: Mutex::default(), acting: AtomicBool::new(false), stopped: AtomicBool::new(false) }
    }

    pub fn set_scale(&self, scale: f64) {
        *self.scale.lock().unwrap() = scale;
    }

    fn scale(&self) -> f64 {
        let s = *self.scale.lock().unwrap();
        if s > 0.0 { s } else { 1.0 }
    }

    /// The screen now, ready for the brain, with the user's loop (overlay points) drawn in. Blocking (~tens of ms).
    pub fn screenshot(&self, loop_points: &[(f64, f64)]) -> Option<Shot> {
        capture::shot(self.scale(), loop_points)
    }

    /// A brain mark moved onto the real words and controls of `shot`. Blocking; call it off the UI thread.
    pub fn snap(&self, tag: &PointTag, shot: &Shot) -> PointTag {
        snap::snap(tag, shot, self.scale())
    }

    // MARK: Turn

    /// Starts a turn: resets the per-turn state (a "yes" approves what was asked last turn) and returns this
    /// turn's PC tools and, when the screen tools are attached, the extra context lines for the brain
    /// (`TurnTools::control`). The basic tools (info, apps, files, convert) come whenever Control isn't off.
    pub fn begin_turn(&self, text: &str, shot: Option<&Shot>) -> (Vec<ToolDef>, Option<String>) {
        {
            let mut s = self.state.lock().unwrap();
            s.shot = shot.cloned();
            s.elements.clear();
            s.steps = 0;
            s.log.clear();
            self.stopped.store(false, Ordering::SeqCst);
            let direct = is_direct_command(text);
            let fresh = s.pending.as_ref().is_some_and(|p| p.1.elapsed() < Duration::from_secs(180));
            (s.approved, s.approved_what) = if fresh && (is_yes(text) || direct) {
                (true, s.pending.as_ref().map(|p| p.0.clone()))
            } else {
                // "Send it." is already the OK; asking again is just friction.
                (direct, None)
            };
            s.pending = None;
        }
        if settings::get().control_mode == ControlMode::Off {
            return (Vec::new(), None);
        }
        let mut tools = basic_tools();
        if !shot.is_some_and(|s| s.can_point) {
            return (tools, None);
        }
        tools.extend(screen_tools());
        (tools, Some(self.turn_context()))
    }

    /// For the turn's context: what the user said yes to, their flows, and what's playing.
    fn turn_context(&self) -> String {
        let mut lines = Vec::new();
        if let Some(line) = self.approval_line() {
            lines.push(line);
        }
        if background::flows_available() {
            lines.push("Power Automate Desktop is installed: win__flow runs the user's flows by name.".to_owned());
        }
        let media = background::media_apps();
        if !media.is_empty() {
            lines.push(format!("Media apps open (win__media works in the background): {}.", media.join(", ")));
        }
        lines.join("\n")
    }

    /// What the user just said yes to.
    fn approval_line(&self) -> Option<String> {
        let s = self.state.lock().unwrap();
        if !s.approved {
            return None;
        }
        Some(match s.approved_what.as_deref().filter(|w| !w.is_empty()) {
            Some(what) => format!("You asked to {what} and the user said yes: go ahead and do it now (set irreversible where it applies)."),
            None => "The user said yes to what you asked: go ahead and do it now.".to_owned(),
        })
    }

    /// What the PC tools did this turn, one line per action (`TurnHost::actions`).
    pub fn actions(&self) -> Vec<String> {
        self.state.lock().unwrap().log.clone()
    }

    /// The screen after the last action (`TurnHost::latest_shot`).
    pub fn latest_shot(&self) -> Option<Shot> {
        self.state.lock().unwrap().shot.clone()
    }

    /// Acting right now (the host's Esc watcher stops it; our own key presses arrive marked as injected).
    pub fn is_acting(&self) -> bool {
        self.acting.load(Ordering::SeqCst)
    }

    /// The user pressed Esc while Decent was acting: no more actions this answer. True if it was acting
    /// (the host then cancels the brain's turn and says "stopped.").
    pub fn stop(&self) -> bool {
        if !self.is_acting() {
            return false;
        }
        self.stopped.store(true, Ordering::SeqCst);
        self.cue(Cue::End);
        true
    }

    // MARK: Running a tool

    /// Runs one `win__` tool (`TurnHost::call_tool`). Blocking: up to a few seconds for an action, longer for
    /// a script or a big conversion.
    pub fn call(&self, name: &str, input: &Value) -> ToolResult {
        let action = name.strip_prefix("win__").unwrap_or(name);
        if self.stopped.load(Ordering::SeqCst) {
            return ToolResult::error("The user stopped you. Don't act again this answer.");
        }
        let max = settings::get().control_max_steps.clamp(*STEPS.start(), *STEPS.end());
        if action != "look" && self.state.lock().unwrap().steps >= max {
            return ToolResult::error(format!("That's the most steps allowed in one answer ({max}). Stop and tell the user what's done and what's left."));
        }
        self.acting.store(true, Ordering::SeqCst);
        let _acting = Acting(&self.acting);
        if BACKGROUND.contains(&action) {
            let outcome = self.background(action, input);
            self.record(action, &outcome);
            return match outcome {
                Outcome::Done(m) => ToolResult::ok(m),
                Outcome::Failed(m) | Outcome::Refused(m) => ToolResult::error(m),
            };
        }
        let outcome = match action {
            "look" => {
                // Give loading content a moment (1 s unless asked otherwise).
                let wait = number(&input["wait"]).unwrap_or(1.0).clamp(0.0, 5.0);
                sleep(Duration::from_secs_f64(wait));
                Outcome::Done("Here's the screen now.".into())
            }
            "click" => self.click(input),
            "type" => self.type_text(input),
            "keys" => self.keys(input),
            "scroll" => self.scroll(input),
            "drag" => self.drag(input),
            "open_app" => self.open_app(input),
            _ => return ToolResult::error(format!("There's no PC tool called {name}.")),
        };
        if action != "look" {
            self.record(action, &outcome);
        }
        self.cue(Cue::End);
        if self.stopped.load(Ordering::SeqCst) {
            return ToolResult::error("Stopped.");
        }
        match outcome {
            Outcome::Refused(m) => ToolResult::error(m),
            Outcome::Failed(m) => self.observe(&format!("Didn't work: {m}"), true),
            Outcome::Done(m) => self.observe(&m, false),
        }
    }

    fn record(&self, action: &str, outcome: &Outcome) {
        let mut s = self.state.lock().unwrap();
        match outcome {
            Outcome::Done(m) => {
                s.steps += 1;
                s.log.push(m.clone());
            }
            Outcome::Failed(m) => s.log.push(format!("tried to {action}, didn't work: {m}")),
            Outcome::Refused(_) => s.log.push(format!("asked before {action} (not done)")),
        }
    }

    /// A fresh screenshot and the front window's controls, as the tool's result.
    fn observe(&self, prefix: &str, is_error: bool) -> ToolResult {
        // Let animations and page loads settle.
        sleep(Duration::from_millis(350));
        let Some(fresh) = self.screenshot(&[]) else {
            return ToolResult { text: format!("{prefix}\n(Couldn't take a new screenshot.)"), is_error, image: None };
        };
        let (listing, elements) = uia::list_controls(&fresh, self.scale());
        let image = Some(fresh.jpeg.to_vec());
        {
            let mut s = self.state.lock().unwrap();
            s.shot = Some(fresh);
            s.elements = elements;
        }
        ToolResult { text: format!("{prefix}\n{listing}"), is_error, image }
    }

    fn cue(&self, cue: Cue) {
        if let Some(f) = &self.hooks.cue {
            f(cue);
        }
    }

    /// The companion flies over and pulses where it's about to act (a physical screen point).
    fn fly(&self, (x, y): (i32, i32)) {
        if self.hooks.cue.is_none() {
            return;
        }
        let s = self.scale();
        let (x, y) = (f64::from(x) / s, f64::from(y) / s);
        self.cue(Cue::Act { x, y });
        sleep(Duration::from_millis(320));
        self.cue(Cue::Pulse { x, y });
    }

    // MARK: Actions

    fn click(&self, a: &Value) -> Outcome {
        let label = text(a, "label");
        let (double, right) = (flag(a, "double"), flag(a, "right"));
        let Some((point, element)) = self.resolve(a, label) else {
            let what = if label.is_empty() { "that".to_owned() } else { format!("\"{label}\"") };
            return Outcome::Failed(format!(
                "couldn't find {what} on screen. Element ids only come from the latest controls list; otherwise give x,y from the latest screenshot."
            ));
        };
        let name = element.as_ref().map(uia::Element::name).unwrap_or_default();
        let shown = if label.is_empty() { name.as_str() } else { label };
        if let Some(refusal) = self.gate(&format!("click {shown}"), flag(a, "irreversible"), &[label, &name], false) {
            return Outcome::Refused(refusal);
        }
        self.fly(point);
        // Press it directly when the app lets us: exact, and the pointer doesn't move.
        if !double && !right && element.as_ref().is_some_and(uia::press) {
            return Outcome::Done(format!("Clicked {}.", describe(label, &name)));
        }
        if !settings::get().control_move_mouse {
            return Outcome::Refused(
                "Can't click there without moving the pointer, and the user turned that off. Ask the user to click it, or try a keyboard shortcut.".into(),
            );
        }
        input::click(point, right, if double { 2 } else { 1 });
        Outcome::Done(format!("Clicked {}{}.", describe(label, &name), if double { " twice" } else { "" }))
    }

    fn type_text(&self, a: &Value) -> Outcome {
        let typed = text(a, "text");
        if typed.is_empty() {
            return Outcome::Refused("Nothing to type.".into());
        }
        let submit = flag(a, "submit");
        let label = text(a, "label");
        let move_mouse = settings::get().control_move_mouse;
        // Click into the field first when one is named.
        if !a["element"].is_null() || !a["x"].is_null() {
            let Some((point, element)) = self.resolve(a, label) else { return Outcome::Failed("couldn't find the field to type in.".into()) };
            self.fly(point);
            if element.as_ref().is_some_and(uia::Element::is_password) {
                return Outcome::Refused("That's a password field. Never type into password fields; ask the user to do it.".into());
            }
            element.as_ref().map(uia::Element::set_focus);
            // Focused through UI Automation; click as well so web fields get the caret.
            if move_mouse {
                input::click(point, false, 1);
            }
            sleep(Duration::from_millis(120));
        }
        let focused = uia::focused();
        if focused.as_ref().is_some_and(uia::Element::is_password) {
            return Outcome::Refused("The focused field is a password field. Never type passwords; ask the user to do it.".into());
        }
        let field = focused.as_ref().map(uia::Element::name).unwrap_or_default();
        let short = crate::brain::prefix(typed, 40);
        let refusal = if submit {
            let sending = focused.as_ref().is_some_and(uia::Element::is_message_field);
            self.gate(&format!("type \"{short}\" and press Enter"), flag(a, "irreversible"), &[&field, label], sending)
        } else {
            self.gate(&format!("type \"{short}\""), false, &[], false)
        };
        if let Some(refusal) = refusal {
            return Outcome::Refused(refusal);
        }
        input::type_text(typed);
        if submit {
            sleep(Duration::from_millis(60));
            input::press(input::KeyCombo::parse("enter").expect("enter"));
        }
        Outcome::Done(format!("Typed {} characters{}.", typed.chars().count(), if submit { " and pressed Enter" } else { "" }))
    }

    fn keys(&self, a: &Value) -> Outcome {
        let spec = text(a, "keys");
        let Some(combo) = input::KeyCombo::parse(spec) else {
            return Outcome::Refused("Didn't understand the keys. Use names like ctrl+n, ctrl+shift+t, alt+tab, esc, tab, enter, down, space.".into());
        };
        let times = number(&a["repeat"]).map_or(1, |n| n as u32).clamp(1, 20);
        if let Some(refusal) = self.gate(&format!("press {spec}"), flag(a, "irreversible") || combo.is_risky(), &[], false) {
            return Outcome::Refused(refusal);
        }
        for _ in 0..times {
            input::press(combo);
            sleep(Duration::from_millis(40));
        }
        Outcome::Done(format!("Pressed {spec}{}.", if times > 1 { format!(" {times} times") } else { String::new() }))
    }

    fn scroll(&self, a: &Value) -> Outcome {
        let direction = a["direction"].as_str().map_or_else(|| "down".to_owned(), str::to_lowercase);
        let amount = number(&a["amount"]).map_or(5, |n| n as u32).clamp(1, 30);
        if let Some(refusal) = self.gate("scroll", false, &[], false) {
            return Outcome::Refused(refusal);
        }
        let shot = self.state.lock().unwrap().shot.clone();
        let at = match (shot, number(&a["x"]), number(&a["y"])) {
            (Some(shot), Some(x), Some(y)) => Some(capture::to_screen(&shot, (x, y))),
            _ => None,
        };
        if let Some(p) = at {
            self.fly(p);
        }
        input::scroll(&direction, amount, at.filter(|_| settings::get().control_move_mouse));
        Outcome::Done(format!("Scrolled {direction}."))
    }

    fn drag(&self, a: &Value) -> Outcome {
        let (from_label, to_label) = (text(a, "from_label"), text(a, "to_label"));
        // Each end as its own element / x / y.
        let end = |prefix: &str| {
            let mut d = json!({});
            for key in ["element", "x", "y"] {
                d[key] = a[format!("{prefix}_{key}")].clone();
            }
            d
        };
        let (Some(from), Some(to)) = (self.resolve(&end("from"), from_label), self.resolve(&end("to"), to_label)) else {
            return Outcome::Failed("couldn't find where to drag from or to. Look again and use ids or exact x,y.".into());
        };
        let to_name = to.1.as_ref().map(uia::Element::name).unwrap_or_default();
        let what = format!(
            "drag {} to {}",
            if from_label.is_empty() { "that" } else { from_label },
            if to_label.is_empty() { "there" } else { to_label }
        );
        if let Some(refusal) = self.gate(&what, flag(a, "irreversible"), &[to_label, &to_name], false) {
            return Outcome::Refused(refusal);
        }
        if !settings::get().control_move_mouse {
            return Outcome::Refused("Dragging needs the pointer, and the user turned that off. Ask the user to drag it.".into());
        }
        self.fly(from.0);
        let s = self.scale();
        let local = (f64::from(to.0.0) / s, f64::from(to.0.1) / s);
        self.cue(Cue::Act { x: local.0, y: local.1 });
        input::drag(from.0, to.0);
        self.cue(Cue::Pulse { x: local.0, y: local.1 });
        let it = if from_label.is_empty() { "it".to_owned() } else { format!("\"{from_label}\"") };
        let there = if to_label.is_empty() { "the spot".to_owned() } else { format!("\"{to_label}\"") };
        Outcome::Done(format!("Dragged {it} to {there}."))
    }

    fn open_app(&self, a: &Value) -> Outcome {
        let link = text(a, "url").trim();
        if !link.is_empty() {
            let url = if link.contains("://") { link.to_owned() } else { format!("https://{link}") };
            let lower = url.to_lowercase();
            if !(lower.starts_with("http://") || lower.starts_with("https://")) || url.contains(['"', ' ']) {
                return Outcome::Refused("Only web links (http or https) can be opened.".into());
            }
            let host = url.split("://").nth(1).and_then(|r| r.split(['/', '?', '#']).next()).unwrap_or(link);
            if let Some(refusal) = self.gate(&format!("open {host}"), false, &[], false) {
                return Outcome::Refused(refusal);
            }
            if !apps::shell_open(&url) {
                return Outcome::Failed("Windows couldn't open that link.".into());
            }
            sleep(Duration::from_millis(900));
            return Outcome::Done(format!("Opened {url}."));
        }
        let name = text(a, "name").trim();
        if name.is_empty() {
            return Outcome::Refused("Say which app (name) or website (url) to open.".into());
        }
        let Some(target) = apps::find_app(name) else { return Outcome::Failed(format!("there's no app called {name} on this PC.")) };
        if let Some(refusal) = self.gate(&format!("open {name}"), false, &[], false) {
            return Outcome::Refused(refusal);
        }
        let app_name = match target {
            apps::Target::Running(hwnd, app) => {
                apps::activate(hwnd);
                app
            }
            apps::Target::Installed(app) => {
                if !apps::launch(&app) {
                    return Outcome::Failed(format!("Windows couldn't start {}.", app.name));
                }
                app.name
            }
        };
        // Wait until it's actually in front (big apps take a few seconds to start).
        let deadline = Instant::now() + Duration::from_secs(6);
        while Instant::now() < deadline {
            if apps::front_is(&app_name) {
                sleep(Duration::from_millis(350));
                return Outcome::Done(format!("{app_name} is open and in front."));
            }
            sleep(Duration::from_millis(150));
        }
        Outcome::Failed(format!("{app_name} is starting but isn't in front with a window yet. Look again (wait 2) before saying it's open."))
    }

    // MARK: In the background (no clicking)

    fn background(&self, action: &str, a: &Value) -> Outcome {
        let result = |r: Result<String, String>| match r {
            Ok(m) => Outcome::Done(m),
            Err(m) => Outcome::Failed(m),
        };
        match action {
            "media" => self.media(a),
            "info" => Outcome::Done(basics::info()),
            "apps" => {
                let which = text(a, "which").to_lowercase();
                Outcome::Done(apps::apps(if which.is_empty() { "running" } else { &which }, text(a, "query")))
            }
            "files" => result(basics::files(a)),
            "convert" => {
                let first = a["inputs"].get(0).and_then(Value::as_str).or(a["input"].as_str()).unwrap_or("the file");
                if let Some(refusal) = self.gate(&format!("convert {first}"), false, &[], false) {
                    return Outcome::Refused(refusal);
                }
                result(basics::convert(a))
            }
            "powershell" => {
                let script = text(a, "script");
                if script.trim().is_empty() {
                    return Outcome::Refused("No script given.".into());
                }
                if let Some(reason) = background::forbidden(script) {
                    return Outcome::Refused(reason);
                }
                let app = text(a, "app");
                let changes = flag(a, "irreversible") || background::changes_things(script);
                let on = if app.is_empty() { String::new() } else { format!(" on {app}") };
                let what = format!("run this{on}: {}", crate::brain::prefix(script, 80));
                if let Some(refusal) = self.gate(&what, changes, &[], false) {
                    return Outcome::Refused(refusal);
                }
                let r = background::powershell(script, Duration::from_secs(20));
                if r.ok {
                    Outcome::Done(if r.output.is_empty() { "Done.".into() } else { format!("Done. It returned: {}", crate::brain::prefix(&r.output, 3000)) })
                } else if r.error.is_empty() {
                    Outcome::Failed("the script didn't work.".into())
                } else {
                    Outcome::Failed(crate::brain::prefix(&r.error, 600).to_owned())
                }
            }
            "flow" => {
                let name = text(a, "name").trim();
                if name.is_empty() {
                    return Outcome::Refused("Say which flow to run.".into());
                }
                if let Some(refusal) = self.gate(&format!("run the flow {name}"), flag(a, "irreversible"), &[name], false) {
                    return Outcome::Refused(refusal);
                }
                result(background::run_flow(name))
            }
            _ => Outcome::Refused("Unknown action.".into()),
        }
    }

    fn media(&self, a: &Value) -> Outcome {
        let action = a["action"].as_str().map_or_else(|| "play_pause".to_owned(), str::to_lowercase);
        let value = a["value"].as_str().map(str::to_owned).or_else(|| number(&a["value"]).map(|n| (n as i64).to_string()));
        if let Some(refusal) = self.gate(&format!("{} the music", action.replace('_', " ")), false, &[], false) {
            return Outcome::Refused(refusal);
        }
        match background::media(&action, a["app"].as_str(), value.as_deref()) {
            Ok(m) => Outcome::Done(m),
            Err(m) => Outcome::Failed(m),
        }
    }

    // MARK: Permission

    /// None when the action may go ahead; otherwise why not. With an approver, the user is asked right
    /// away; without one (or no answer), the request is remembered so a "yes" next turn allows it.
    fn gate(&self, what: &str, flagged: bool, words: &[&str], sending_field: bool) -> Option<String> {
        if self.state.lock().unwrap().approved {
            return None;
        }
        let risky = flagged || sending_field || words.iter().any(|w| sounds_risky(w));
        let message = match settings::get().control_mode {
            ControlMode::Off => return Some("Using the PC is turned off.".into()),
            ControlMode::Ask => {
                "The user wants to OK actions first. Nothing was done. Tell them in one short sentence what you'll do (all the steps), ask if that's ok, and stop."
            }
            ControlMode::Auto if !risky => return None,
            ControlMode::Auto => {
                "This one needs the user's OK (it may send, submit, delete, buy or be hard to undo). Nothing was done. Ask them in one short sentence, then stop."
            }
        };
        match self.confirm(what) {
            Some(true) => {
                let mut s = self.state.lock().unwrap();
                s.approved = true;
                s.approved_what = Some(what.to_owned());
                None
            }
            Some(false) => Some(format!("The user said no to this ({what}). Nothing was done; don't try it another way. Say so in a few words.")),
            None => {
                self.state.lock().unwrap().pending = Some((what.to_owned(), Instant::now()));
                Some(message.into())
            }
        }
    }

    /// Asks the approver (on its own thread, so a stuck UI can't hold the step forever).
    fn confirm(&self, what: &str) -> Option<bool> {
        let approve = self.hooks.approve.clone()?;
        let what = what.to_owned();
        let (tx, rx) = std::sync::mpsc::channel();
        std::thread::spawn(move || tx.send(approve(&what)).ok());
        rx.recv_timeout(APPROVAL_TIMEOUT).ok().flatten()
    }

    // MARK: Finding things

    /// Where to act (a physical screen point): a control from the latest list, or the brain's x,y snapped
    /// onto the real words or button, or the label's words anywhere on screen.
    fn resolve(&self, a: &Value, label: &str) -> Option<((i32, i32), Option<uia::Element>)> {
        let (shot, hit) = {
            let s = self.state.lock().unwrap();
            let hit = number(&a["element"]).and_then(|id| s.elements.get(&(id as u32)).cloned());
            (s.shot.clone(), hit)
        };
        if let Some((element, rect)) = hit {
            let (x, y) = rect.mid();
            return Some(((x.round() as i32, y.round() as i32), Some(element)));
        }
        let shot = shot?;
        let words = snap::words(&shot).unwrap_or_default();
        let width = f64::from(shot.pixel_width);
        let point = match (number(&a["x"]), number(&a["y"])) {
            (Some(x), Some(y)) => {
                let tag = PointTag::new(Shape::Tap, x, y, label);
                let scale = self.scale();
                let snapped = snap::snap_with(&tag, &words, width, |p| {
                    uia::control_near(capture::to_screen(&shot, p), scale).map(|r| capture::to_shot(&shot, r))
                });
                (snapped.x, snapped.y)
            }
            // No usable id or x,y: find the label's words anywhere on screen.
            _ if !label.is_empty() => {
                let middle = (width / 2.0, f64::from(shot.pixel_height) / 2.0);
                snap::find_label(label, middle, &words, width * 20.0)?.mid()
            }
            _ => return None,
        };
        let p = capture::to_screen(&shot, point);
        Some((p, uia::element_at(p)))
    }
}

fn describe(label: &str, name: &str) -> String {
    let shown = if label.is_empty() { name } else { label };
    if shown.is_empty() { "there".into() } else { format!("\"{shown}\"") }
}

// MARK: Words

pub const RISKY_WORDS: [&str; 36] = [
    "send", "submit", "delete", "remove", "trash", "erase", "buy", "purchase", "pay", "checkout", "check out", "place order", "order now", "post",
    "publish", "tweet", "reply all", "confirm", "sign out", "log out", "logout", "uninstall", "discard", "don't save", "transfer", "unsubscribe",
    "deactivate", "close account", "empty", "reset", "format", "sign in", "log in", "accept", "agree", "allow",
];

/// Whole words only ("posted" in a title is fine; "post" the button isn't).
pub fn sounds_risky(text: &str) -> bool {
    let t = text.to_lowercase().replace('’', "'");
    RISKY_WORDS.iter().any(|word| {
        t.match_indices(word).any(|(i, _)| {
            let before = t[..i].chars().next_back();
            let after = t[i + word.len()..].chars().next();
            !before.is_some_and(|c| c.is_ascii_lowercase()) && !after.is_some_and(|c| c.is_ascii_lowercase())
        })
    })
}

static DIRECT: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"^(ok,? |okay,? |yes,? |yeah,? |now |go ahead and |please |just )*(send|submit|post|publish|delete|remove|trash|buy|order|pay|reply|confirm|sign out|log out|accept|unsubscribe|empty)\b").unwrap()
});
static NO: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^(no|nope|nah|don't|do not|stop|wait|cancel|never)\b").unwrap());
static YES: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"^(yes|yeah|yea|yep|yup|ya|sure|ok|okay|k|go|go ahead|go for it|do it|please do|please|confirm|confirmed|approved|sounds good|alright|all right|of course|definitely|absolutely|send it|yes please)\b").unwrap()
});

/// The user plainly told it to do the risky thing ("send it", "delete that email"), not a question about it.
pub fn is_direct_command(text: &str) -> bool {
    let t = text.trim().to_lowercase();
    !t.is_empty() && !t.contains('?') && DIRECT.is_match(&t)
}

pub fn is_yes(text: &str) -> bool {
    let t = text.to_lowercase();
    let t = t.trim_matches(|c: char| c.is_whitespace() || c.is_ascii_punctuation());
    !t.is_empty() && !NO.is_match(t) && YES.is_match(t)
}

// MARK: Tool definitions

fn tool(name: &str, description: &str, schema: Value, read_only: bool) -> ToolDef {
    ToolDef {
        server_id: SERVER_ID.into(),
        server_name: "PC".into(),
        name: name.into(),
        qualified_name: format!("win__{name}"),
        description: description.into(),
        input_schema: schema,
        read_only,
    }
}

/// The tools that use the screen and apps (with the Control mode on and a screen to check results on).
pub fn screen_tools() -> Vec<ToolDef> {
    let irreversible = json!({"type": "boolean", "description": "True if this sends, submits, posts, deletes, buys, signs in or out, or can't easily be undone."});
    let x = json!({"type": "number", "description": "X in the latest screenshot's pixels."});
    let y = json!({"type": "number", "description": "Y in the latest screenshot's pixels."});
    let element = json!({"type": "integer", "description": "A control's id from the latest controls list (best when you have one)."});
    vec![
        tool("click", "Click something on screen: a control by id from the latest list, or x,y from the latest screenshot. The result has a fresh screenshot and the controls list.", json!({
            "type": "object",
            "properties": {"element": element, "x": x, "y": y,
                           "label": {"type": "string", "description": "The thing's visible text or name, e.g. \"New chat\". Used to land exactly on it."},
                           "double": {"type": "boolean"}, "right": {"type": "boolean", "description": "Right-click."},
                           "irreversible": irreversible},
            "required": ["label"],
        }), false),
        tool("type", "Type text where the cursor is, or click into a field first (element or x,y). submit presses Enter after.", json!({
            "type": "object",
            "properties": {"text": {"type": "string"}, "element": element, "x": x, "y": y,
                           "label": {"type": "string", "description": "The field's name or placeholder."},
                           "submit": {"type": "boolean", "description": "Press Enter after typing."},
                           "irreversible": irreversible},
            "required": ["text"],
        }), false),
        tool("keys", "Press a key or shortcut: ctrl+n, ctrl+shift+t, ctrl+l, alt+tab, win+d, esc, tab, enter, space, up, down, left, right, backspace, delete, pageup, pagedown, f1-f12.", json!({
            "type": "object",
            "properties": {"keys": {"type": "string"}, "repeat": {"type": "integer", "description": "How many times (default 1)."}, "irreversible": irreversible},
            "required": ["keys"],
        }), false),
        tool("scroll", "Scroll at x,y (or wherever the pointer is) to see more.", json!({
            "type": "object",
            "properties": {"direction": {"type": "string", "enum": ["up", "down", "left", "right"]}, "x": x, "y": y,
                           "amount": {"type": "integer", "description": "1 to 30, about three lines each (default 5)."}},
            "required": ["direction"],
        }), false),
        tool("drag", "Drag from one thing to another (move a file, a slider, a window, reorder a list). Each end is an id from the latest list or x,y.", json!({
            "type": "object",
            "properties": {"from_element": element, "from_x": x, "from_y": y,
                           "from_label": {"type": "string", "description": "What's being dragged (its visible text)."},
                           "to_element": element, "to_x": x, "to_y": y,
                           "to_label": {"type": "string", "description": "Where it goes (its visible text)."},
                           "irreversible": irreversible},
            "required": ["from_label", "to_label"],
        }), false),
        tool("media", "Control music and video in the background, without opening anything: play, pause, next, previous, volume, shuffle, what's playing, or play a Spotify link/URI. Works on whatever Windows shows in its media controls (Spotify, browsers, players); otherwise the media keys.", json!({
            "type": "object",
            "properties": {"action": {"type": "string", "enum": ["play", "pause", "play_pause", "next", "previous", "volume_up", "volume_down", "mute",
                                                                 "set_volume", "shuffle_on", "shuffle_off", "play_uri", "now_playing"]},
                           "app": {"type": "string", "description": "The app to control, e.g. Spotify (optional: whatever is playing)."},
                           "value": {"type": "string", "description": "play_uri: a spotify: URI or open.spotify.com link. set_volume: 0-100 (the PC's volume)."}},
            "required": ["action"],
        }), false),
        tool("powershell", "Run a PowerShell script in the background, without a window, and get its output: control scriptable apps and Windows itself (Office apps through COM, the clipboard, processes, windows, settings with cmdlets), e.g. Get-Clipboard. Prefer this over clicking when it can do it. Never to download or run other scripts.", json!({
            "type": "object",
            "properties": {"script": {"type": "string"}, "app": {"type": "string", "description": "The app it controls, if any."}, "irreversible": irreversible},
            "required": ["script"],
        }), false),
        tool("flow", "Run one of the user's Power Automate Desktop flows by name, in the background.", json!({
            "type": "object",
            "properties": {"name": {"type": "string"}, "irreversible": irreversible},
            "required": ["name"],
        }), false),
        tool("open_app", "Open or switch to an app by name (\"Edge\", \"Notepad\", \"File Explorer\"), or open a website by url.", json!({
            "type": "object",
            "properties": {"name": {"type": "string"}, "url": {"type": "string"}},
        }), false),
        tool("look", "Wait a moment, then take a fresh screenshot and list the front window's controls. Use when something is still loading (wait longer each time), or to get control ids.", json!({
            "type": "object",
            "properties": {"wait": {"type": "number", "description": "Seconds to wait first, 0 to 5 (default 1)."}},
        }), false),
    ]
}

/// PC info, apps, files and converting: no screen needed, so they're on unless Control is off.
pub fn basic_tools() -> Vec<ToolDef> {
    let path = json!({"type": "string", "description": "A path like ~\\Downloads\\report.pdf (or desktop, documents, downloads)."});
    vec![
        tool("info", "This PC's specs right now: model, CPU, RAM, Windows version, storage total and free, battery, displays, uptime. Instant.", json!({
            "type": "object", "properties": {},
        }), true),
        tool("apps", "Which apps are running (and in front) or installed. Instant.", json!({
            "type": "object",
            "properties": {"which": {"type": "string", "enum": ["running", "installed", "all"]},
                           "query": {"type": "string", "description": "Only apps whose name contains this."}},
        }), true),
        tool("files", "The user's files, without opening File Explorer: list a folder (newest first), find files by name, read a file's text (text, code, PDF, Word, RTF, HTML), get a file's info, or show it in File Explorer.", json!({
            "type": "object",
            "properties": {"action": {"type": "string", "enum": ["list", "find", "read", "info", "reveal"]}, "path": path,
                           "query": {"type": "string", "description": "find: part of the file name."}},
            "required": ["action"],
        }), true),
        tool("convert", "Convert files, saving new files next to the originals (never overwrites): pdf_to_text, merge_pdfs, images_to_pdf, pdf_to_images, resize_image (width), convert_image (format png/jpg/heic/tiff/gif/bmp).", json!({
            "type": "object",
            "properties": {"action": {"type": "string", "enum": ["pdf_to_text", "merge_pdfs", "images_to_pdf", "pdf_to_images", "resize_image", "convert_image"]},
                           "inputs": {"type": "array", "items": path, "description": "Input file paths, in order."},
                           "format": {"type": "string"}, "width": {"type": "number"},
                           "name": {"type": "string", "description": "Name for the new file (merge / images_to_pdf)."}},
            "required": ["action", "inputs"],
        }), false),
    ]
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::brain::prompt;

    #[test]
    fn risky_words_yes_and_commands() {
        assert!(sounds_risky("Send") && sounds_risky("Delete account") && sounds_risky("Place order") && sounds_risky("Don’t Save"));
        assert!(!sounds_risky("Posted 3h ago") && !sounds_risky("Sidebar") && !sounds_risky("Settings") && !sounds_risky("New chat"));
        assert!(is_yes("yes") && is_yes("Yeah, go ahead.") && is_yes("ok do it") && is_yes("sure!"));
        assert!(!is_yes("no") && !is_yes("don't do that") && !is_yes("wait") && !is_yes("what's the weather"));
        assert!(is_direct_command("Send it.") && is_direct_command("ok delete that email") && is_direct_command("please post it"));
        assert!(!is_direct_command("how do I delete my account?") && !is_direct_command("open spotify") && !is_direct_command("what does send do"));
    }

    #[test]
    fn tool_definitions() {
        let names: Vec<String> = screen_tools().into_iter().map(|t| t.qualified_name).collect();
        assert_eq!(
            names,
            ["win__click", "win__type", "win__keys", "win__scroll", "win__drag", "win__media", "win__powershell", "win__flow", "win__open_app", "win__look"]
        );
        let basics: Vec<String> = basic_tools().into_iter().map(|t| t.qualified_name).collect();
        assert_eq!(basics, ["win__info", "win__apps", "win__files", "win__convert"]);
        let valid = Regex::new("^[a-zA-Z0-9_-]{1,64}$").unwrap();
        for t in screen_tools().into_iter().chain(basic_tools()) {
            assert!(valid.is_match(&t.qualified_name) && t.input_schema["type"] == "object" && t.server_id == SERVER_ID);
        }
        // Every tool the prompt promises exists.
        let rules = prompt::control(ControlMode::Auto, "");
        for name in Regex::new(r"win__[a-z_]+").unwrap().find_iter(&rules).map(|m| m.as_str()) {
            assert!(screen_tools().iter().chain(basic_tools().iter()).any(|t| t.qualified_name == name), "{name}");
        }
    }

    #[test]
    fn ask_first_then_a_yes_next_turn() {
        let _guard = crate::brain::TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let saved = settings::get().control_mode;
        let control = Control::new(1.0, Hooks::default());
        let shot = Shot { pixel_width: 1280, pixel_height: 720, can_point: true, ..Shot::default() };

        settings::update(|s| s.control_mode = ControlMode::Off);
        assert!(control.begin_turn("open a new tab", Some(&shot)).0.is_empty(), "off: no tools");

        // Ask first: keys are refused before anything is pressed.
        settings::update(|s| s.control_mode = ControlMode::Ask);
        let (tools, context) = control.begin_turn("open a new tab", Some(&shot));
        assert!(tools.len() == 14 && context.is_some());
        let asked = control.call("win__keys", &json!({"keys": "ctrl+t"}));
        assert!(asked.is_error && asked.text.contains("OK") && asked.image.is_none(), "{}", asked.text);
        assert_eq!(control.actions(), ["asked before keys (not done)"]);
        let (_, context) = control.begin_turn("yes please", Some(&shot));
        assert!(context.unwrap().contains("You asked to press ctrl+t and the user said yes"));
        let (_, context) = control.begin_turn("never mind", Some(&shot));
        assert!(!context.unwrap().contains("said yes"), "approval doesn't stick around");

        // Automatic: risky keys need a yes; "send it" needs no second yes.
        settings::update(|s| s.control_mode = ControlMode::Auto);
        control.begin_turn("quit it", Some(&shot));
        let quit = control.call("win__keys", &json!({"keys": "alt+f4"}));
        assert!(quit.is_error && quit.text.contains("OK"), "{}", quit.text);
        assert!(control.begin_turn("go ahead", Some(&shot)).1.unwrap().contains("press alt+f4"));
        assert!(control.begin_turn("Send it.", Some(&shot)).1.unwrap().contains("said yes"));
        let (tools, context) = control.begin_turn("what's on screen", None);
        assert!(tools.len() == 4 && context.is_none() && control.actions().is_empty(), "no screen: only the basics");

        // An approver answers right away: no means no, and nothing is pressed.
        let asked_about = Arc::new(Mutex::new(String::new()));
        let seen = asked_about.clone();
        let approve: Approver = Arc::new(move |what: &str| {
            *seen.lock().unwrap() = what.to_owned();
            Some(false)
        });
        let control = Control::new(1.0, Hooks { approve: Some(approve), cue: None });
        control.begin_turn("close it", Some(&shot));
        let no = control.call("win__keys", &json!({"keys": "alt+f4"}));
        assert!(no.is_error && no.text.contains("said no"), "{}", no.text);
        assert_eq!(*asked_about.lock().unwrap(), "press alt+f4");
        assert!(!control.begin_turn("yes", Some(&shot)).1.unwrap().contains("said yes"), "a no isn't pending");

        // Unknown tools and the step limit.
        assert!(control.call("win__fly", &json!({})).text.contains("no PC tool"));
        settings::update(|s| s.control_mode = saved);
    }
}
