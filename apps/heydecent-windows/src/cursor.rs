//! The floating companion cursor, its speech bubble, the freehand ink trail and drawn annotations
//! (06-cursor-overlay-and-drawing.md; macOS App/CursorModel.swift + Overlay/CursorOverlayView.swift).
//! Coordinates are the screen window's own, in DIPs, top-left origin.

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

#[derive(Clone, Debug)]
pub struct Annotation {
    pub cx: f64,
    pub cy: f64,
    pub rx: f64,
    pub ry: f64,
    pub label: String,
    pub progress: f64,
    pub flip: bool,
    pub start: f64, // when the pen starts (0.45 s after the flight begins)
}

pub struct Cursor {
    pub x: f64,
    pub y: f64,
    pub mode: Mode,
    pub flight: Option<(f64, f64)>,
    pub annotation: Option<Annotation>,
    pub annotation_visible: bool,
    ink: Vec<Ink>,
    recording: bool,
    stroke_length: f64,
    anchor: Option<(f64, f64)>,
    last_mouse: (f64, f64),
    last_update: f64,
    pub say_generation: u64,
    pub annotation_generation: u64,
}

pub const FOLLOW: (f64, f64) = (26.0, 24.0);
const INK_LIFE: f64 = 0.6;

impl Cursor {
    pub fn new() -> Self {
        Self {
            x: -100.0,
            y: -100.0,
            mode: Mode::Pointer,
            flight: None,
            annotation: None,
            annotation_visible: false,
            ink: Vec::new(),
            recording: false,
            stroke_length: 0.0,
            anchor: None,
            last_mouse: (0.0, 0.0),
            last_update: 0.0,
            say_generation: 0,
            annotation_generation: 0,
        }
    }

    /// One frame: follow the pointer (or fly), record ink, expire old ink. Returns whether anything moved.
    pub fn update(&mut self, mx: f64, my: f64, now: f64) -> bool {
        self.last_mouse = (mx, my);
        // the macOS easing factors are per 60 Hz frame; scale them to however long this frame was
        let frames = ((now - self.last_update) * 60.0).clamp(0.0, 6.0);
        self.last_update = now;
        let mut changed = false;
        if let Some((ax, ay)) = self.anchor
            && (mx - ax).hypot(my - ay) > 30.0
        {
            // the user moved on: drop the drawing and let the cursor fly back
            self.clear_annotation();
            changed = true;
        }
        let target = self.flight.unwrap_or((mx + FOLLOW.0, my + FOLLOW.1));
        if self.x < -50.0 {
            self.x = target.0;
            self.y = target.1;
            changed = true;
        } else {
            let per_frame: f64 = if self.flight.is_some() { 0.12 } else { 0.22 };
            let k = 1.0 - (1.0 - per_frame).powf(frames);
            let (dx, dy) = (target.0 - self.x, target.1 - self.y);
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
                        self.stroke_length += d;
                    }
                }
                None => self.ink.push(Ink { x: mx, y: my, t: now }),
            }
        }
        if self.ink.first().is_some_and(|p| now - p.t > INK_LIFE) {
            self.ink.retain(|p| now - p.t <= INK_LIFE);
        }
        changed || !self.ink.is_empty()
    }

    pub fn begin_stroke(&mut self) {
        self.ink.clear();
        self.stroke_length = 0.0;
        self.recording = true;
    }

    /// Stops recording (the trail fades on its own); returns the drawn length.
    pub fn end_stroke(&mut self) -> f64 {
        self.recording = false;
        self.stroke_length
    }

    pub fn has_ink(&self) -> bool {
        !self.ink.is_empty()
    }

    /// Starts drawing around `(cx, cy)`; the caller animates `progress` and arms the anchor.
    pub fn draw(&mut self, cx: f64, cy: f64, rx: f64, ry: f64, label: &str, screen_w: f64, now: f64) {
        let flip = cx + rx + 110.0 > screen_w;
        self.flight = Some((if flip { cx - rx - 40.0 } else { cx + rx + 18.0 }, cy + 6.0));
        self.anchor = None;
        self.annotation_generation += 1;
        self.annotation = Some(Annotation { cx, cy, rx, ry, label: label.into(), progress: 0.0, flip, start: now + 0.45 });
        self.annotation_visible = true;
    }

    /// Once drawn, the next real mouse movement dismisses it.
    pub fn arm_anchor(&mut self) {
        if self.annotation.is_some() {
            self.anchor = Some(self.last_mouse);
        }
    }

    pub fn clear_annotation(&mut self) {
        self.flight = None;
        self.anchor = None;
        self.annotation_visible = false;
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

    /// The wobbly loop, trimmed to the annotation's progress.
    pub fn circle_path(&self) -> String {
        let Some(a) = &self.annotation else { return String::new() };
        let (w, h) = (a.rx * 2.0 + 16.0, a.ry * 2.0 + 16.0);
        let pts: Vec<(f64, f64)> = (0..=90)
            .map(|i| {
                let t = f64::from(i) / 90.0;
                let angle = -std::f64::consts::PI * 0.85 + t * 2.12 * std::f64::consts::PI;
                let wobble = 1.0 + 0.045 * (t * 11.0).sin() + 0.03 * t;
                (a.cx + angle.cos() * w / 2.0 * wobble, a.cy + angle.sin() * h / 2.0 * wobble)
            })
            .collect();
        trimmed(&[pts], a.progress)
    }

    /// The arrow toward the target, trimmed to `progress × 1.6 − 0.6`.
    pub fn arrow_path(&self) -> String {
        let Some(a) = &self.annotation else { return String::new() };
        let p = (a.progress * 1.6 - 0.6).max(0.0);
        if p <= 0.0 {
            return String::new();
        }
        let (bw, bh) = (70.0, 34.0);
        let bx = if a.flip { a.cx - a.rx - 48.0 } else { a.cx + a.rx + 48.0 };
        let by = a.cy - a.ry - 6.0;
        let (min_x, min_y) = (bx - bw / 2.0, by - bh / 2.0);
        // in the box: a quad from top-right to bottom-left plus a two-line head, mirrored when flipped
        let m = |x: f64, y: f64| if a.flip { (bx - (x - bx), y) } else { (x, y) };
        let (sx, sy) = (min_x + bw, min_y);
        let (ex, ey) = (min_x, min_y + bh);
        let (qx, qy) = (min_x + bw / 2.0 + bw * 0.15, min_y + bh / 2.0 + bh * 0.25);
        let curve: Vec<(f64, f64)> = (0..=30)
            .map(|i| {
                let t = f64::from(i) / 30.0;
                let u = 1.0 - t;
                m(u * u * sx + 2.0 * u * t * qx + t * t * ex, u * u * sy + 2.0 * u * t * qy + t * t * ey)
            })
            .collect();
        let head = vec![m(ex + 13.0, ey - 1.0), m(ex, ey), m(ex + 3.0, ey - 13.0)];
        trimmed(&[curve, head], p)
    }

    /// Where the label pill's centre goes (kept on screen).
    pub fn label_center(&self, screen_w: f64) -> (f64, f64) {
        let Some(a) = &self.annotation else { return (0.0, 0.0) };
        #[allow(clippy::cast_precision_loss)] // a short label
        let half = a.label.chars().count() as f64 * 4.2 + 14.0;
        let x = a.cx.clamp(half + 8.0, (screen_w - half - 8.0).max(half + 8.0));
        let y = (a.cy - a.ry - 30.0).max(22.0);
        (x, y)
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

/// Polylines as path commands, trimmed to `progress` (0..1) of their total length.
fn trimmed(lines: &[Vec<(f64, f64)>], progress: f64) -> String {
    let lengths: Vec<f64> = lines
        .iter()
        .map(|l| l.windows(2).map(|w| (w[1].0 - w[0].0).hypot(w[1].1 - w[0].1)).sum())
        .collect();
    let total: f64 = lengths.iter().sum();
    let mut budget = total * progress.clamp(0.0, 1.0);
    let mut d = String::new();
    for line in lines {
        if budget <= 0.0 || line.is_empty() {
            break;
        }
        let _ = write!(d, "M{:.1} {:.1}", line[0].0, line[0].1);
        for w in line.windows(2) {
            let seg = (w[1].0 - w[0].0).hypot(w[1].1 - w[0].1);
            if seg <= budget {
                let _ = write!(d, " L{:.1} {:.1}", w[1].0, w[1].1);
                budget -= seg;
            } else {
                let f = budget / seg;
                let _ = write!(d, " L{:.1} {:.1}", w[0].0 + (w[1].0 - w[0].0) * f, w[0].1 + (w[1].1 - w[0].1) * f);
                budget = 0.0;
                break;
            }
        }
        d.push(' ');
    }
    d.trim_end().to_string()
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
    let pts: Vec<(f64, f64)> = (0..=80).map(|i| point(f64::from(i) / 80.0)).collect();
    let (cx, cy) = point(progress);
    (trimmed(&[pts], progress), cx, cy, fade)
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
    fn annotation_flips_near_the_right_edge() {
        let mut c = Cursor::new();
        c.draw(1880.0, 100.0, 34.0, 60.0, "your buddies", 1920.0, 0.0);
        assert!(c.annotation.as_ref().unwrap().flip);
        let (x, _) = c.label_center(1920.0);
        assert!(x + 12.0 * 4.2 + 14.0 <= 1920.0 - 8.0 + 0.001);
    }

    #[test]
    fn trimming_stops_partway() {
        let full = trimmed(&[vec![(0.0, 0.0), (10.0, 0.0)]], 0.5);
        assert_eq!(full, "M0.0 0.0 L5.0 0.0");
    }
}
