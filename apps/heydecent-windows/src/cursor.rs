//! The floating companion cursor, the freehand ink trail and the marks it draws (macOS App/CursorModel.swift +
//! Overlay/CursorOverlayView.swift). Coordinates are the screen window's own, in DIPs, top-left origin.
//! Time-driven: `update` runs every frame and advances the draw queue, the flights and the fades.

use crate::marks::{self, Mark, P, Rect};
use crate::motion::ease_in_out;
use std::fmt::Write;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Mode {
    Pointer,
    Listening,
    Thinking,
}

#[derive(Clone, Copy, Debug)]
struct Ink {
    x: f64,
    y: f64,
    t: f64,
}

/// One drawn mark with its label pill; `number` shows when an answer draws several.
#[derive(Clone, Debug)]
pub struct Drawn {
    pub id: u64,
    pub mark: Mark,
    pub label: String,
    pub number: u32,
    /// Overrides the cursor color for this mark (0xRRGGBB).
    pub color: Option<u32>,
    /// Where the label pill sits, chosen to stay clear of other marks. None for notes.
    pub label_center: Option<P>,
    /// When the pen starts.
    start: f64,
    pub progress: f64,
}

impl Drawn {
    pub fn is_step(&self) -> bool {
        self.mark.is_step()
    }

    pub fn label_rect(&self) -> Option<Rect> {
        let c = self.label_center?;
        (!self.label.is_empty() || self.is_step()).then(|| marks::label_rect(c, &self.label, self.is_step()))
    }
}

struct Pending {
    at: f64,
    mark: Mark,
    label: String,
    color: Option<u32>,
    hold: bool,
}

pub struct Cursor {
    pub x: f64,
    pub y: f64,
    pub mode: Mode,
    pub flight: Option<P>,
    /// After drawing, the cursor glides back to the pointer a little slower than it normally follows.
    returning: bool,
    ink: Vec<Ink>,
    /// The whole stroke drawn while talking (the ink fades, this doesn't), for finding a loop in it.
    stroke: Vec<P>,
    recording: bool,
    stroke_length: f64,
    last_update: f64,
    pub say_generation: u64,
    /// Marks on screen for the current answer, in the order they were drawn.
    pub annotations: Vec<Drawn>,
    pending: Vec<Pending>,
    queue_free_at: f64,
    next_id: u64,
    drawn_at: f64,
    /// Flies back to the pointer at this time, unless another mark came since.
    return_at: Option<(f64, u64)>,
    /// Clears the marks at this time (safety net, or the answer is done), unless they changed since.
    clear_at: Option<(f64, u64)>,
    generation: u64,
    /// Fading out since; the marks go once the fade is over.
    pub cleared_at: Option<f64>,
    /// Where it just clicked, and when.
    pub pulse: Option<(P, f64)>,
    /// The marks changed this frame (drawn, moved, progressed).
    pub marks_dirty: bool,
    pub screen: P,
}

pub const FOLLOW: P = (26.0, 24.0);
const INK_LIFE: f64 = 0.6;
/// How long one mark takes: fly in, draw, linger.
pub const DRAW_DURATION: f64 = 1.6;

impl Cursor {
    pub fn new() -> Self {
        Self {
            x: -100.0,
            y: -100.0,
            mode: Mode::Pointer,
            flight: None,
            returning: false,
            ink: Vec::new(),
            stroke: Vec::new(),
            recording: false,
            stroke_length: 0.0,
            last_update: 0.0,
            say_generation: 0,
            annotations: Vec::new(),
            pending: Vec::new(),
            queue_free_at: 0.0,
            next_id: 0,
            drawn_at: 0.0,
            return_at: None,
            clear_at: None,
            generation: 0,
            cleared_at: None,
            pulse: None,
            marks_dirty: false,
            screen: (1920.0, 1080.0),
        }
    }

    /// One frame: follow the pointer (or fly), record ink, run the draw queue. Returns whether the cursor or
    /// its ink moved; `marks_dirty` says whether the marks did.
    pub fn update(&mut self, mx: f64, my: f64, now: f64) -> bool {
        // the macOS easing factors are per 60 Hz frame; scale them to however long this frame was
        let frames = ((now - self.last_update) * 60.0).clamp(0.0, 6.0);
        self.last_update = now;
        self.run_queue(now);
        let mut changed = false;
        let target = self.flight.unwrap_or((mx + FOLLOW.0, my + FOLLOW.1));
        if self.x < -50.0 {
            (self.x, self.y) = target;
            changed = true;
        } else {
            let per_frame: f64 = if self.flight.is_some() { 0.12 } else if self.returning { 0.09 } else { 0.22 };
            let k = 1.0 - (1.0 - per_frame).powf(frames);
            let (dx, dy) = (target.0 - self.x, target.1 - self.y);
            if self.returning && dx.hypot(dy) < 3.0 {
                self.returning = false;
            }
            // skip the write (and the redraw it triggers) once the cursor has caught up
            if dx.abs() > 0.05 || dy.abs() > 0.05 {
                self.x += dx * k;
                self.y += dy * k;
                changed = true;
            }
        }
        if self.recording {
            match self.ink.last() {
                Some(last) => {
                    let d = (mx - last.x).hypot(my - last.y);
                    if d > 2.0 {
                        self.ink.push(Ink { x: mx, y: my, t: now });
                        self.stroke.push((mx, my));
                        self.stroke_length += d;
                    }
                }
                None => {
                    self.ink.push(Ink { x: mx, y: my, t: now });
                    self.stroke.push((mx, my));
                }
            }
        }
        if self.ink.first().is_some_and(|p| now - p.t > INK_LIFE) {
            self.ink.retain(|p| now - p.t <= INK_LIFE);
        }
        changed || !self.ink.is_empty()
    }

    fn run_queue(&mut self, now: f64) {
        while let Some(i) = self.pending.iter().position(|p| p.at <= now) {
            let p = self.pending.remove(i);
            self.perform(p, now);
        }
        if let Some((at, generation)) = self.return_at
            && now >= at
        {
            self.return_at = None;
            if generation == self.generation && self.flight.is_some() {
                self.flight = None;
                self.returning = true;
            }
        }
        if let Some((at, generation)) = self.clear_at
            && now >= at
        {
            self.clear_at = None;
            if generation == self.generation {
                self.clear_annotation(now);
            }
        }
        if let Some(at) = self.cleared_at
            && now - at > 0.35
        {
            self.cleared_at = None;
            self.annotations.clear();
            self.marks_dirty = true;
        }
        for a in &mut self.annotations {
            if a.progress < 1.0 && now >= a.start {
                a.progress = ease_in_out(((now - a.start) / 0.8).clamp(0.0, 1.0));
                self.marks_dirty = true;
            }
        }
        if self.pulse.is_some_and(|(_, t)| now - t > 0.7) {
            self.pulse = None;
        }
    }

    pub fn begin_stroke(&mut self) {
        self.ink.clear();
        self.stroke.clear();
        self.stroke_length = 0.0;
        self.recording = true;
    }

    /// Stops recording (the trail fades on its own); returns the drawn length.
    pub fn end_stroke(&mut self) -> f64 {
        self.recording = false;
        self.stroke_length
    }

    pub fn stroke(&self) -> &[P] {
        &self.stroke
    }

    pub fn has_ink(&self) -> bool {
        !self.ink.is_empty()
    }

    // ── drawing ────────────────────────────────────────────────────────────

    /// Several marks in a row: numbered.
    pub fn shows_numbers(&self) -> bool {
        self.annotations.iter().filter(|a| a.is_step()).count() > 1
    }

    /// Flies over, draws the mark, then glides back to the pointer. Marks stay while the pointer moves (the
    /// overlay is click-through): until `release` when `hold` (a spoken answer), otherwise a few seconds.
    /// Several marks are drawn one after another.
    pub fn draw(&mut self, mark: Mark, label: &str, color: Option<u32>, hold: bool, now: f64) {
        let wait = (self.queue_free_at - now).max(0.0);
        self.queue_free_at = now + wait + DRAW_DURATION;
        self.pending.push(Pending { at: now + wait, mark, label: label.into(), color, hold });
    }

    /// Draws at once, skipping the queue (QA: every mark in one still).
    pub fn draw_now(&mut self, mark: Mark, label: &str, color: Option<u32>, now: f64) {
        self.perform(Pending { at: now, mark, label: label.into(), color, hold: true }, now);
    }

    fn perform(&mut self, p: Pending, now: f64) {
        if self.cleared_at.take().is_some() {
            self.annotations.clear();
        }
        self.generation += 1;
        self.next_id += 1;
        let screen = self.screen;
        // what's already on screen (a spotlight is a backdrop, not something to avoid)
        let occupied = |list: &[Drawn], skip: Option<u64>| -> Vec<Rect> {
            let earlier: Vec<&Drawn> = list.iter().filter(|a| !matches!(a.mark, Mark::Spotlight(_)) && Some(a.id) != skip).collect();
            earlier.iter().map(|a| a.mark.bounds()).chain(earlier.iter().filter_map(|a| a.label_rect())).collect()
        };
        let taken = occupied(&self.annotations, None);
        let mut mark = p.mark;
        // crowded: rather than piling a loop onto an earlier mark, point at it with an arrow
        let piles = self.annotations.iter().any(|a| !matches!(a.mark, Mark::Spotlight(_)) && marks::overlap(&a.mark.bounds(), &mark.bounds()) > 0.25);
        if mark.encloses_area() && piles {
            mark = marks::pointer(&mark, &p.label, true, &taken, screen);
        }
        let step = mark.is_step();
        let number = if step { self.annotations.iter().filter(|a| a.is_step()).count() as u32 + 1 } else { 0 };
        let label_center = (!matches!(mark, Mark::Note(_))).then(|| marks::label_center(&mark, &p.label, step, &taken, screen));
        let id = self.next_id;
        let bounds = mark.bounds();
        self.flight = Some(mark.perch(screen.0));
        self.annotations.push(Drawn { id, mark, label: p.label, number, color: p.color, label_center, start: now + 0.4, progress: 0.0 });
        // earlier labels the new mark lands on step aside
        let new_label = self.annotations.last().and_then(Drawn::label_rect);
        for i in 0..self.annotations.len() - 1 {
            let Some(r) = self.annotations[i].label_rect() else { continue };
            if !(r.intersects(&bounds) || new_label.is_some_and(|n| r.intersects(&n))) {
                continue;
            }
            let avoid = occupied(&self.annotations, Some(self.annotations[i].id));
            let a = &self.annotations[i];
            let moved = marks::label_center(&a.mark, &a.label, a.is_step(), &avoid, screen);
            self.annotations[i].label_center = Some(moved);
        }
        self.returning = false;
        self.drawn_at = now;
        self.marks_dirty = true;
        // drawn: linger a beat, then head back to the pointer unless another mark is coming
        self.return_at = Some((now + DRAW_DURATION, self.generation));
        // safety net: never leave a drawing up forever
        self.clear_at = Some((now + if p.hold { 45.0 } else { 5.0 }, self.generation));
    }

    /// The answer is done: fade the drawing after `hold`, but never before it's been up a moment.
    pub fn release(&mut self, hold: f64, now: f64) {
        if self.annotations.is_empty() && self.queue_free_at <= now {
            return;
        }
        // wait for queued marks to finish, and let the last one be seen
        let last_drawn = self.drawn_at.max(self.queue_free_at - DRAW_DURATION);
        let at = now + hold.max(last_drawn + 3.0 - now);
        // a mark still queued bumps the generation when it's drawn: wait for it
        let generation = self.generation + self.pending.len() as u64;
        self.clear_at = Some((at, generation));
    }

    pub fn clear_annotation(&mut self, now: f64) {
        if self.flight.is_some() {
            self.returning = true;
        }
        self.flight = None;
        self.generation += 1;
        self.pending.clear();
        self.queue_free_at = 0.0;
        self.return_at = None;
        self.clear_at = None;
        if !self.annotations.is_empty() && self.cleared_at.is_none() {
            self.cleared_at = Some(now);
            self.marks_dirty = true;
        }
    }

    // ── acting (clicking and typing for the user) ──────────────────────────

    /// Flies over to where it's about to act.
    pub fn act(&mut self, at: P) {
        self.mode = Mode::Pointer;
        self.returning = false;
        self.flight = Some((at.0 + 6.0, at.1 + 8.0));
    }

    /// A ring that grows and fades where it just clicked.
    pub fn click_pulse(&mut self, at: P, now: f64) {
        self.pulse = Some((at, now));
    }

    /// Done acting: back to following the pointer (unless it's off drawing).
    pub fn end_acting(&mut self, now: f64) {
        if self.flight.is_some() && self.queue_free_at <= now {
            self.flight = None;
            self.returning = true;
        }
    }

    // ── geometry for the UI ────────────────────────────────────────────────

    /// The ink as three tapered ribbons (halo, glow, core), as SVG path commands.
    pub fn ink_paths(&self, now: f64) -> [String; 3] {
        let samples = smooth(&self.ink, now);
        if samples.len() < 2 {
            return [String::new(), String::new(), String::new()];
        }
        [ribbon(&samples, 6.0), ribbon(&samples, 4.5), ribbon(&samples, 1.7)]
    }

    /// What the bubble must stay clear of: the marks (not spotlights) and their labels.
    pub fn occupied(&self) -> Vec<Rect> {
        let drawn: Vec<&Drawn> = self.annotations.iter().filter(|a| !matches!(a.mark, Mark::Spotlight(_))).collect();
        drawn.iter().map(|a| a.mark.bounds()).chain(drawn.iter().filter_map(|a| a.label_rect())).collect()
    }
}

/// Catmull-Rom smoothing (4 samples per segment); each sample carries its remaining life (1 new → 0 gone).
fn smooth(points: &[Ink], now: f64) -> Vec<(f64, f64, f64)> {
    let live: Vec<&Ink> = points.iter().filter(|p| now - p.t < INK_LIFE).collect();
    if live.len() < 2 {
        return Vec::new();
    }
    let life = |t: f64| (1.0 - (now - t) / INK_LIFE).max(0.0);
    let n = live.len();
    let mut out = Vec::with_capacity(n * 4 + 1);
    for i in 0..n - 1 {
        let (p0, p1, p2, p3) = (live[i.saturating_sub(1)], live[i], live[i + 1], live[(i + 2).min(n - 1)]);
        let (l1, l2) = (life(p1.t), life(p2.t));
        for s in 0..4 {
            let t = f64::from(s) / 4.0;
            let (t2, t3) = (t * t, t * t * t);
            let cr = |a: f64, b: f64, c: f64, d: f64| {
                0.5 * ((2.0 * b) + (-a + c) * t + (2.0 * a - 5.0 * b + 4.0 * c - d) * t2 + (-a + 3.0 * b - 3.0 * c + d) * t3)
            };
            out.push((cr(p0.x, p1.x, p2.x, p3.x), cr(p0.y, p1.y, p2.y, p3.y), l1 + (l2 - l1) * t));
        }
    }
    let last = live[n - 1];
    out.push((last.x, last.y, life(last.t)));
    out
}

/// A filled outline whose width follows each sample's life, with a round head at the newest end.
fn ribbon(s: &[(f64, f64, f64)], half: f64) -> String {
    let mut left = Vec::with_capacity(s.len());
    let mut right = Vec::with_capacity(s.len());
    for i in 0..s.len() {
        let prev = s[i.saturating_sub(1)];
        let next = s[(i + 1).min(s.len() - 1)];
        let (mut dx, mut dy) = (next.0 - prev.0, next.1 - prev.1);
        let len = dx.hypot(dy).max(0.0001);
        dx /= len;
        dy /= len;
        let w = half * (0.15 + 0.85 * s[i].2);
        left.push((s[i].0 - dy * w, s[i].1 + dx * w));
        right.push((s[i].0 + dy * w, s[i].1 - dx * w));
    }
    let mut d = String::with_capacity(s.len() * 28);
    let _ = write!(d, "M{:.1} {:.1}", left[0].0, left[0].1);
    for p in left.iter().skip(1).chain(right.iter().rev()) {
        let _ = write!(d, " L{:.1} {:.1}", p.0, p.1);
    }
    d.push_str(" Z");
    if let Some(head) = s.last() {
        let r = half * (0.15 + 0.85 * head.2);
        let _ = write!(
            d,
            " M{:.1} {:.1} A{r:.2} {r:.2} 0 1 0 {:.1} {:.1} A{r:.2} {r:.2} 0 1 0 {:.1} {:.1} Z",
            head.0 + r, head.1, head.0 - r, head.1, head.0 + r, head.1
        );
    }
    d
}

/// The "circle anything" demo clip in the tour: a loop drawn over 1.6 s of a 4 s cycle, in a 320 × 194
/// box. Returns the trimmed loop, the cursor's position, and the fade.
pub fn clip_frame(time: f64) -> (String, f64, f64, f64) {
    let t = time.rem_euclid(4.0);
    let progress = ((t - 0.6) / 1.6).clamp(0.0, 1.0);
    let fade = if t > 3.4 { 1.0 - (t - 3.4) / 0.6 } else { 1.0 };
    let (w, h) = (80.0, 62.0);
    let (ox, oy) = (160.0 - 70.0, 97.0 - 40.0);
    let point = |t: f64| {
        let angle = -std::f64::consts::FRAC_PI_2 + t * 2.15 * std::f64::consts::PI;
        let wobble = 1.0 + 0.06 * (t * 9.0).sin();
        (ox + angle.cos() * w / 2.0 * wobble, oy + angle.sin() * h / 2.0 * wobble)
    };
    let pts: Vec<P> = (0..=80).map(|i| point(f64::from(i) / 80.0)).collect();
    let (cx, cy) = point(progress);
    (marks::trimmed(&[pts], progress), cx, cy, fade)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ink_fades_and_measures_its_length() {
        let mut c = Cursor::new();
        c.begin_stroke();
        for i in 0..60 {
            let a = f64::from(i) / 60.0 * std::f64::consts::TAU;
            c.update(500.0 + 80.0 * a.cos(), 400.0 + 80.0 * a.sin(), f64::from(i) / 120.0);
        }
        let length = c.end_stroke();
        assert!(length > 140.0, "a loop of radius 80 counts as a circle: {length}");
        assert!(!c.ink_paths(0.5)[2].is_empty());
        c.update(500.0, 400.0, 2.0);
        assert!(!c.has_ink(), "the tail is gone 0.6 s after the last point");
    }

    #[test]
    fn marks_queue_number_and_clear() {
        let mut c = Cursor::new();
        c.draw(Mark::Circle { c: (300.0, 300.0), r: (40.0, 30.0) }, "one", None, true, 0.0);
        c.draw(Mark::Box(Rect::new(800.0, 500.0, 120.0, 60.0)), "two", None, true, 0.0);
        c.update(0.0, 0.0, 0.01);
        assert_eq!(c.annotations.len(), 1, "the second waits its turn");
        assert!(c.flight.is_some());
        c.update(0.0, 0.0, DRAW_DURATION + 0.01);
        assert_eq!(c.annotations.len(), 2);
        assert_eq!((c.annotations[0].number, c.annotations[1].number), (1, 2));
        assert!(c.shows_numbers());
        c.update(0.0, 0.0, DRAW_DURATION + 1.3);
        assert!(c.annotations.iter().all(|a| a.progress == 1.0));
        // the pointer moving doesn't dismiss them; the answer ending does, a moment later
        c.update(900.0, 900.0, 4.0);
        assert_eq!(c.annotations.len(), 2);
        c.release(1.5, 4.0);
        c.update(0.0, 0.0, 6.0);
        assert!(c.cleared_at.is_some(), "fading after 3 s on screen");
        c.update(0.0, 0.0, 6.5);
        assert!(c.annotations.is_empty());
    }

    #[test]
    fn a_crowded_loop_becomes_an_arrow() {
        let mut c = Cursor::new();
        c.draw(Mark::Circle { c: (500.0, 500.0), r: (60.0, 40.0) }, "a", None, true, 0.0);
        c.draw(Mark::Circle { c: (510.0, 505.0), r: (50.0, 30.0) }, "b", None, true, 0.0);
        c.update(0.0, 0.0, 0.0);
        c.update(0.0, 0.0, DRAW_DURATION);
        assert!(matches!(c.annotations[1].mark, Mark::Arrow(..)), "{:?}", c.annotations[1].mark);
    }
}
