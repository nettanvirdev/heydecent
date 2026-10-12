//! What the companion draws on screen and where its labels go (macOS CursorModel.Mark, App/MarkLayout.swift
//! and the shapes of Overlay/CursorOverlayView.swift). Overlay DIPs, top-left origin. Shapes become SVG path
//! commands trimmed to how far the pen has got, for Slint to stroke.

use std::f64::consts::PI;
use std::fmt::Write;

pub type P = (f64, f64);

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Rect {
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
}

impl Rect {
    pub fn new(x: f64, y: f64, w: f64, h: f64) -> Self {
        Self { x, y, w, h }
    }
    pub fn max_x(&self) -> f64 {
        self.x + self.w
    }
    pub fn max_y(&self) -> f64 {
        self.y + self.h
    }
    pub fn mid(&self) -> P {
        (self.x + self.w / 2.0, self.y + self.h / 2.0)
    }
    pub fn inset(&self, dx: f64, dy: f64) -> Self {
        Self::new(self.x + dx, self.y + dy, self.w - 2.0 * dx, self.h - 2.0 * dy)
    }
    fn intersection_area(&self, o: &Rect) -> f64 {
        let w = self.max_x().min(o.max_x()) - self.x.max(o.x);
        let h = self.max_y().min(o.max_y()) - self.y.max(o.y);
        if w > 0.0 && h > 0.0 { w * h } else { 0.0 }
    }
    pub fn intersects(&self, o: &Rect) -> bool {
        self.intersection_area(o) > 0.0
    }
    fn contains(&self, p: P) -> bool {
        p.0 >= self.x && p.0 <= self.max_x() && p.1 >= self.y && p.1 <= self.max_y()
    }
    fn contains_rect(&self, o: &Rect) -> bool {
        o.x >= self.x && o.y >= self.y && o.max_x() <= self.max_x() && o.max_y() <= self.max_y()
    }
}

#[derive(Clone, Debug, PartialEq)]
pub enum Mark {
    /// A hand-drawn loop around one thing (half width and height).
    Circle { c: P, r: P },
    /// A rounded box around a region: a panel, a row of buttons, a paragraph.
    Box(Rect),
    /// A hand-drawn line under a word or a line of text.
    Underline(P, P),
    /// An arrow from one place to another ("drag this here").
    Arrow(P, P),
    /// A see-through marker over text.
    Highlight(Rect),
    /// An ✗ over something ("not this one").
    Cross(P, f64),
    /// A ✓ beside something ("this one").
    Check(P, f64),
    /// A pulsing ripple where to click.
    Tap(P),
    /// Dims everything except a region.
    Spotlight(Rect),
    /// A sticky note with a short sentence (the label), pinned at a point.
    Note(P),
    /// A freehand line through points: a route, an outline, a gesture.
    Path(Vec<P>),
}

impl Mark {
    /// Where the companion hovers while drawing it.
    pub fn perch(&self, screen_w: f64) -> P {
        match self {
            Mark::Circle { c, r } => {
                let flip = c.0 + r.0 + 110.0 > screen_w;
                (if flip { c.0 - r.0 - 40.0 } else { c.0 + r.0 + 18.0 }, c.1 + 6.0)
            }
            Mark::Box(r) => (if r.max_x() + 110.0 > screen_w { r.x - 30.0 } else { r.max_x() + 14.0 }, r.mid().1),
            Mark::Underline(_, to) => (to.0 + 8.0, to.1 + 4.0),
            Mark::Arrow(_, to) => (to.0 + 6.0, to.1 + 4.0),
            Mark::Highlight(r) | Mark::Spotlight(r) => (if r.max_x() + 110.0 > screen_w { r.x - 30.0 } else { r.max_x() + 12.0 }, r.max_y()),
            Mark::Cross(c, s) | Mark::Check(c, s) => (c.0 + s / 2.0 + 12.0, c.1 + s / 2.0),
            Mark::Tap(p) | Mark::Note(p) => (p.0 + 18.0, p.1 + 16.0),
            Mark::Path(points) => {
                let end = points.last().copied().unwrap_or_default();
                (end.0 + 8.0, end.1 + 6.0)
            }
        }
    }

    /// The area the mark covers.
    pub fn bounds(&self) -> Rect {
        match self {
            Mark::Circle { c, r } => Rect::new(c.0 - r.0 - 8.0, c.1 - r.1 - 8.0, r.0 * 2.0 + 16.0, r.1 * 2.0 + 16.0),
            Mark::Box(r) => r.inset(-8.0, -8.0),
            Mark::Highlight(r) | Mark::Spotlight(r) => r.inset(-4.0, -2.0),
            // the line plus the text it's under, so labels don't sit on the words
            Mark::Underline(from, to) => Rect::new(from.0, from.1.min(to.1) - 20.0, (to.0 - from.0).max(1.0), 26.0),
            Mark::Arrow(from, to) => Rect::new(from.0.min(to.0), from.1.min(to.1), (to.0 - from.0).abs().max(8.0), (to.1 - from.1).abs().max(8.0)),
            Mark::Cross(c, s) | Mark::Check(c, s) => Rect::new(c.0 - s / 2.0, c.1 - s / 2.0, *s, *s),
            Mark::Tap(p) => Rect::new(p.0 - 30.0, p.1 - 30.0, 60.0, 60.0),
            Mark::Note(p) => Rect::new(p.0 - 6.0, p.1 - 6.0, 240.0, 70.0),
            Mark::Path(points) => {
                let (x0, x1) = points.iter().fold((f64::MAX, f64::MIN), |(a, b), p| (a.min(p.0), b.max(p.0)));
                let (y0, y1) = points.iter().fold((f64::MAX, f64::MIN), |(a, b), p| (a.min(p.1), b.max(p.1)));
                if points.is_empty() { Rect::new(0.0, 0.0, 0.0, 0.0) } else { Rect::new(x0, y0, (x1 - x0).max(4.0), (y1 - y0).max(4.0)).inset(-4.0, -4.0) }
            }
        }
    }

    /// Marks that enclose an area; these are the ones that can pile up.
    pub fn encloses_area(&self) -> bool {
        matches!(self, Mark::Circle { .. } | Mark::Box(_) | Mark::Highlight(_))
    }

    /// The point the mark is about.
    pub fn target(&self) -> P {
        match self {
            Mark::Circle { c, .. } | Mark::Cross(c, _) | Mark::Check(c, _) => *c,
            Mark::Tap(p) | Mark::Note(p) => *p,
            Mark::Arrow(_, to) => *to,
            _ => self.bounds().mid(),
        }
    }

    fn is_line(&self) -> bool {
        matches!(self, Mark::Arrow(..) | Mark::Underline(..) | Mark::Path(_))
    }

    /// Spotlights and notes frame the steps rather than being one, so they get no number.
    pub fn is_step(&self) -> bool {
        !matches!(self, Mark::Spotlight(_) | Mark::Note(_))
    }
}

// ── layout (MarkLayout) ─────────────────────────────────────────────────────

pub const LABEL_HEIGHT: f64 = 28.0;

pub fn label_size(label: &str, numbered: bool) -> (f64, f64) {
    (label.chars().count() as f64 * 8.4 + 26.0 + if numbered { 26.0 } else { 0.0 }, LABEL_HEIGHT)
}

/// The rect a label pill centered at `c` takes.
pub fn label_rect(c: P, label: &str, numbered: bool) -> Rect {
    let (w, h) = label_size(label, numbered);
    Rect::new(c.0 - w / 2.0, c.1 - h / 2.0, w, h)
}

/// How much of the smaller rect the two share (0…1).
pub fn overlap(a: &Rect, b: &Rect) -> f64 {
    if a.w <= 0.0 || a.h <= 0.0 || b.w <= 0.0 || b.h <= 0.0 {
        return 0.0;
    }
    a.intersection_area(b) / (a.w * a.h).min(b.w * b.h)
}

/// A short arrow at `mark`'s target, coming in from the side with the most room.
pub fn pointer(mark: &Mark, label: &str, numbered: bool, occupied: &[Rect], screen: P) -> Mark {
    let b = mark.bounds();
    let (w, h) = label_size(label, numbered);
    let length = 86.0;
    let directions = [(-0.7, -0.7), (0.7, -0.7), (-0.7, 0.7), (0.7, 0.7), (-1.0, 0.0), (1.0, 0.0), (0.0, -1.0), (0.0, 1.0)];
    let on_screen = Rect::new(6.0, 6.0, screen.0 - 12.0, screen.1 - 12.0);
    let target = mark.target();
    let mut best: Option<(Mark, f64)> = None;
    for (dx, dy) in directions {
        // tip just outside the thing, toward the tail
        let tip = (target.0 + dx * (b.w / 2.0).min(24.0), target.1 + dy * (b.h / 2.0).min(18.0));
        let tail = (tip.0 + dx * length, tip.1 + dy * length);
        let label_rect = Rect::new(tail.0 - w / 2.0 + dx * (w / 2.0 + 4.0), tail.1 - h / 2.0 + dy * 16.0, w, h);
        if !on_screen.contains(tail) || !on_screen.contains_rect(&label_rect) {
            continue;
        }
        let arrow = Mark::Arrow(tail, tip);
        let cost: f64 = occupied.iter().map(|o| overlap(o, &label_rect) + overlap(o, &arrow.bounds()) * 0.5).sum();
        if cost == 0.0 {
            return arrow;
        }
        if best.as_ref().is_none_or(|(_, c)| cost < *c) {
            best = Some((arrow, cost));
        }
    }
    best.map_or_else(|| mark.clone(), |(m, _)| m)
}

/// Where the label pill goes: the first spot around the mark that's on screen and clear.
pub fn label_center(mark: &Mark, label: &str, numbered: bool, occupied: &[Rect], screen: P) -> P {
    let (w, h) = label_size(label, numbered);
    let b = mark.bounds();
    let gap = 8.0;
    let mut candidates = Vec::with_capacity(9);
    match mark {
        Mark::Arrow(from, to) => {
            // at the tail, pushed away from the arrow's direction
            let (dx, dy) = (from.0 - to.0, from.1 - to.1);
            let len = dx.hypot(dy).max(1.0);
            candidates.push((from.0 + dx / len * (w / 2.0 + 6.0), from.1 + dy / len * 20.0));
        }
        Mark::Underline(..) => candidates.push((b.mid().0, b.max_y() + h / 2.0 + gap)),
        Mark::Box(_) | Mark::Highlight(_) | Mark::Spotlight(_) => candidates.push((b.x + w / 2.0, b.y - h / 2.0 - gap)),
        _ => {}
    }
    let (mx, my) = b.mid();
    candidates.extend([
        (mx, b.y - h / 2.0 - gap),                    // above
        (mx, b.max_y() + h / 2.0 + gap),              // below
        (b.max_x() + w / 2.0 + gap, my),              // right
        (b.x - w / 2.0 - gap, my),                    // left
        (b.max_x() + w / 2.0 + gap, b.y - h / 2.0),   // above right
        (b.x - w / 2.0 - gap, b.y - h / 2.0),         // above left
        (mx, b.y - h * 1.5 - gap * 2.0),              // higher up
        (mx, b.max_y() + h * 1.5 + gap * 2.0),        // further down
    ]);
    // kept on screen
    let rect = |c: P| {
        let x = c.0.max(w / 2.0 + 8.0).min(screen.0 - w / 2.0 - 8.0);
        let y = c.1.max(h / 2.0 + 8.0).min(screen.1 - h / 2.0 - 8.0);
        Rect::new(x - w / 2.0, y - h / 2.0, w, h)
    };
    let mut best: Option<(Rect, f64)> = None;
    for c in &candidates {
        let r = rect(*c);
        let cost = occupied.iter().map(|o| overlap(o, &r)).sum::<f64>() + if r.intersects(&b) && !mark.is_line() { 0.6 } else { 0.0 };
        if cost == 0.0 {
            return r.mid();
        }
        if best.is_none_or(|(_, bc)| cost < bc) {
            best = Some((r, cost));
        }
    }
    best.map_or_else(|| rect(candidates[0]).mid(), |(r, _)| r.mid())
}

/// Rough size of the speech bubble for `text` at `width` (12.5 pt semibold, 9/6 pt padding).
pub fn bubble_size(text: &str, width: f64) -> P {
    let per_line = ((width - 18.0) / 7.1).max(1.0);
    let lines = (text.chars().count() as f64 / per_line).ceil().max(1.0);
    (width, lines * 16.0 + 12.0)
}

/// Where the speech bubble's top-left goes: beside the cursor (below right, below left, above right, above
/// left), on the first side that's on screen and doesn't cover a drawing or its label.
pub fn bubble_origin(cursor: P, size: P, occupied: &[Rect], screen: P) -> P {
    let candidates = [
        (cursor.0 + 10.0, cursor.1 + 24.0),
        (cursor.0 - size.0 + 4.0, cursor.1 + 24.0),
        (cursor.0 + 10.0, cursor.1 - size.1 - 12.0),
        (cursor.0 - size.0 + 4.0, cursor.1 - size.1 - 12.0),
    ];
    let clamped = |p: P| Rect::new(p.0.max(8.0).min(screen.0 - size.0 - 8.0), p.1.max(8.0).min(screen.1 - size.1 - 8.0), size.0, size.1);
    let mut best: Option<(Rect, f64)> = None;
    for c in candidates {
        let r = clamped(c);
        // clamping can slide it under the cursor itself; that counts against it too
        let cost = occupied.iter().map(|o| overlap(o, &r)).sum::<f64>() + if r.inset(-4.0, -4.0).contains(cursor) { 0.5 } else { 0.0 };
        if cost == 0.0 {
            return (r.x, r.y);
        }
        if best.is_none_or(|(_, bc)| cost < bc) {
            best = Some((r, cost));
        }
    }
    best.map_or_else(|| (clamped(candidates[0]).x, clamped(candidates[0]).y), |(r, _)| (r.x, r.y))
}

// ── shapes ──────────────────────────────────────────────────────────────────

/// A quadratic Bézier from `a` to `b`, sampled (without `a`).
fn quad(out: &mut Vec<P>, a: P, c: P, b: P, n: usize) {
    for i in 1..=n {
        let t = i as f64 / n as f64;
        let u = 1.0 - t;
        out.push((u * u * a.0 + 2.0 * u * t * c.0 + t * t * b.0, u * u * a.1 + 2.0 * u * t * c.1 + t * t * b.1));
    }
}

/// Hand-drawn wobbly ellipse that overshoots its start, like a quick pen loop (WobblyEllipse).
fn wobbly_ellipse(c: P, w: f64, h: f64) -> Vec<P> {
    (0..=90)
        .map(|i| {
            let t = f64::from(i) / 90.0;
            let angle = -PI * 0.85 + t * 2.12 * PI;
            let wobble = 1.0 + 0.045 * (t * 11.0).sin() + 0.03 * t;
            (c.0 + angle.cos() * w / 2.0 * wobble, c.1 + angle.sin() * h / 2.0 * wobble)
        })
        .collect()
}

/// A slightly hand-drawn rounded rectangle, starting at the top-left and overshooting a touch (WobblyRect).
fn wobbly_rect(r: &Rect) -> Vec<P> {
    let c = 14f64.min(r.w.min(r.h) / 3.0);
    let (x0, y0, x1, y1, mx, my) = (r.x, r.y, r.max_x(), r.max_y(), r.mid().0, r.mid().1);
    let mut p = vec![(x0 + c, y0 + 1.0)];
    let mut at = p[0];
    for (ctrl, to) in [
        ((mx, y0 - 2.0), (x1 - c, y0)),
        ((x1, y0), (x1, y0 + c)),
        ((x1 + 2.0, my), (x1 + 1.0, y1 - c)),
        ((x1, y1), (x1 - c, y1)),
        ((mx, y1 + 2.0), (x0 + c, y1 + 1.0)),
        ((x0, y1), (x0, y1 - c)),
        ((x0 - 2.0, my), (x0 - 1.0, y0 + c)),
        ((x0, y0), (x0 + c + 6.0, y0 - 1.0)),
    ] {
        quad(&mut p, at, ctrl, to, 12);
        at = to;
    }
    p
}

/// A smooth line through points (Catmull-Rom), open-ended (SmoothPath).
fn smooth_path(pts: &[P]) -> Vec<P> {
    if pts.len() <= 2 {
        return pts.to_vec();
    }
    let mut out = vec![pts[0]];
    let n = pts.len();
    for i in 0..n - 1 {
        let (p0, p1, p2, p3) = (pts[i.saturating_sub(1)], pts[i], pts[i + 1], pts[(i + 2).min(n - 1)]);
        let c1 = (p1.0 + (p2.0 - p0.0) / 6.0, p1.1 + (p2.1 - p0.1) / 6.0);
        let c2 = (p2.0 - (p3.0 - p1.0) / 6.0, p2.1 - (p3.1 - p1.1) / 6.0);
        for s in 1..=8 {
            let t = f64::from(s) / 8.0;
            let u = 1.0 - t;
            let b = |a: f64, b: f64, c: f64, d: f64| u * u * u * a + 3.0 * u * u * t * b + 3.0 * u * t * t * c + t * t * t * d;
            out.push((b(p1.0, c1.0, c2.0, p2.0), b(p1.1, c1.1, c2.1, p2.1)));
        }
    }
    out
}

/// A gently curved arrow with an open head (CurvedArrow): the shaft, then the two head strokes.
fn curved_arrow(from: P, to: P) -> Vec<Vec<P>> {
    let (dx, dy) = (to.0 - from.0, to.1 - from.1);
    let len = dx.hypot(dy).max(1.0);
    // bow the shaft sideways by ~12% of its length
    let bow = ((from.0 + to.0) / 2.0 - dy / len * len * 0.12, (from.1 + to.1) / 2.0 + dx / len * len * 0.12);
    let mut shaft = vec![from];
    quad(&mut shaft, from, bow, to, 30);
    // head along the curve's final direction
    let (ex, ey) = (to.0 - bow.0, to.1 - bow.1);
    let el = ex.hypot(ey).max(1.0);
    let (ux, uy) = (ex / el, ey / el);
    let head = 16f64.min(len * 0.3);
    let side = |s: f64| vec![to, (to.0 - ux * head - uy * head * 0.6 * s, to.1 - uy * head + ux * head * 0.6 * s)];
    vec![shaft, side(-1.0), side(1.0)]
}

/// The lines the pen draws for a mark, in drawing order (empty for marks that aren't stroked).
pub fn strokes(mark: &Mark) -> Vec<Vec<P>> {
    match mark {
        Mark::Circle { c, r } => vec![wobbly_ellipse(*c, r.0 * 2.0 + 16.0, r.1 * 2.0 + 16.0)],
        Mark::Box(rect) => vec![wobbly_rect(&rect.inset(-8.0, -8.0))],
        Mark::Underline(from, to) => {
            let length = (to.0 - from.0).max(1.0);
            let waves = ((length / 46.0) as usize).max(2);
            let mut p = vec![*from];
            let mut at = *from;
            for i in 1..=waves {
                let x0 = from.0 + length * (i - 1) as f64 / waves as f64;
                let x1 = from.0 + length * i as f64 / waves as f64;
                let y = from.1 + (to.1 - from.1) * i as f64 / waves as f64;
                let next = (x1, y);
                quad(&mut p, at, ((x0 + x1) / 2.0, y + if i % 2 == 0 { -2.5 } else { 2.5 }), next, 10);
                at = next;
            }
            vec![p]
        }
        Mark::Arrow(from, to) => curved_arrow(*from, *to),
        Mark::Cross(c, s) => {
            let h = s / 2.0;
            vec![vec![(c.0 - h, c.1 - h), (c.0 + h, c.1 + h)], vec![(c.0 + h, c.1 - h), (c.0 - h, c.1 + h)]]
        }
        Mark::Check(c, s) => {
            let h = s / 2.0;
            vec![vec![(c.0 - h, c.1), (c.0 - h * 0.25, c.1 + h * 0.7), (c.0 + h, c.1 - h * 0.8)]]
        }
        Mark::Path(points) => vec![smooth_path(points)],
        Mark::Highlight(_) | Mark::Tap(_) | Mark::Spotlight(_) | Mark::Note(_) => Vec::new(),
    }
}

pub fn stroke_width(mark: &Mark) -> f64 {
    match mark {
        Mark::Underline(..) | Mark::Path(_) => 3.5,
        Mark::Cross(..) | Mark::Check(..) => 4.5,
        _ => 3.0,
    }
}

/// Polylines as path commands, trimmed to `progress` (0…1) of their total length.
pub fn trimmed(lines: &[Vec<P>], progress: f64) -> String {
    let total: f64 = lines.iter().map(|l| l.windows(2).map(|w| (w[1].0 - w[0].0).hypot(w[1].1 - w[0].1)).sum::<f64>()).sum();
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

/// A rounded rectangle as path commands (clockwise; `ccw` for a hole).
pub fn rounded_rect(r: &Rect, radius: f64, ccw: bool) -> String {
    let k = radius.min(r.w / 2.0).min(r.h / 2.0).max(0.0);
    let (x0, y0, x1, y1) = (r.x, r.y, r.max_x(), r.max_y());
    if ccw {
        format!(
            "M{:.1} {y0:.1} L{:.1} {y0:.1} A{k:.1} {k:.1} 0 0 0 {x0:.1} {:.1} L{x0:.1} {:.1} A{k:.1} {k:.1} 0 0 0 {:.1} {y1:.1} L{:.1} {y1:.1} A{k:.1} {k:.1} 0 0 0 {x1:.1} {:.1} L{x1:.1} {:.1} A{k:.1} {k:.1} 0 0 0 {:.1} {y0:.1} Z",
            x1 - k, x0 + k, y0 + k, y1 - k, x0 + k, x1 - k, y1 - k, y0 + k, x1 - k
        )
    } else {
        format!(
            "M{:.1} {y0:.1} L{:.1} {y0:.1} A{k:.1} {k:.1} 0 0 1 {x1:.1} {:.1} L{x1:.1} {:.1} A{k:.1} {k:.1} 0 0 1 {:.1} {y1:.1} L{:.1} {y1:.1} A{k:.1} {k:.1} 0 0 1 {x0:.1} {:.1} L{x0:.1} {:.1} A{k:.1} {k:.1} 0 0 1 {:.1} {y0:.1} Z",
            x0 + k, x1 - k, y0 + k, y1 - k, x1 - k, x0 + k, y1 - k, y0 + k, x0 + k
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SCREEN: P = (1920.0, 1080.0);

    #[test]
    fn labels_avoid_what_is_there() {
        let circle = Mark::Circle { c: (500.0, 500.0), r: (60.0, 40.0) };
        let above = label_center(&circle, "photos", true, &[], SCREEN);
        assert!(above.1 < 500.0 - 40.0 - 8.0, "above the loop: {above:?}");
        // something already above: it goes elsewhere, and never onto it
        let taken = label_rect(above, "photos", true);
        let moved = label_center(&circle, "photos", true, &[taken], SCREEN);
        assert!(!label_rect(moved, "photos", true).intersects(&taken), "{moved:?}");
        // kept on screen at the top edge
        let top = label_center(&Mark::Circle { c: (40.0, 20.0), r: (20.0, 10.0) }, "a long label here", false, &[], SCREEN);
        assert!(top.0 - label_size("a long label here", false).0 / 2.0 >= 8.0 && top.1 >= 22.0, "{top:?}");
    }

    #[test]
    fn crowded_marks_become_arrows() {
        let earlier = Mark::Circle { c: (500.0, 500.0), r: (60.0, 40.0) };
        let next = Mark::Box(Rect::new(470.0, 480.0, 60.0, 40.0));
        assert!(overlap(&earlier.bounds(), &next.bounds()) > 0.25);
        let arrow = pointer(&next, "this", true, &[earlier.bounds()], SCREEN);
        let Mark::Arrow(_, tip) = arrow else { panic!("{arrow:?}") };
        assert!((tip.0 - 500.0).abs() < 40.0 && (tip.1 - 500.0).abs() < 40.0, "{tip:?}");
    }

    #[test]
    fn bubble_steps_off_drawings_and_the_edge() {
        let size = bubble_size("hello there, this is a bubble", 310.0);
        assert_eq!(bubble_origin((300.0, 300.0), size, &[], SCREEN), (310.0, 324.0));
        let below_right = Rect::new(310.0, 324.0, size.0, size.1);
        let o = bubble_origin((300.0, 300.0), size, &[below_right], SCREEN);
        assert!(!Rect::new(o.0, o.1, size.0, size.1).intersects(&below_right), "{o:?}");
        let edge = bubble_origin((1900.0, 1070.0), size, &[], SCREEN);
        assert!(edge.0 + size.0 <= 1912.0 && edge.1 + size.1 <= 1072.0, "{edge:?}");
    }

    #[test]
    fn shapes_trim_and_close() {
        for m in [
            Mark::Circle { c: (100.0, 100.0), r: (30.0, 20.0) },
            Mark::Box(Rect::new(10.0, 10.0, 100.0, 50.0)),
            Mark::Underline((10.0, 50.0), (200.0, 50.0)),
            Mark::Arrow((10.0, 10.0), (100.0, 100.0)),
            Mark::Cross((50.0, 50.0), 30.0),
            Mark::Check((50.0, 50.0), 30.0),
            Mark::Path(vec![(0.0, 0.0), (10.0, 20.0), (30.0, 25.0), (60.0, 5.0)]),
        ] {
            let lines = strokes(&m);
            assert!(trimmed(&lines, 0.0).is_empty(), "{m:?}");
            let half = trimmed(&lines, 0.5);
            let full = trimmed(&lines, 1.0);
            assert!(!half.is_empty() && full != half, "{m:?}");
        }
        assert!(rounded_rect(&Rect::new(0.0, 0.0, 40.0, 20.0), 6.0, false).ends_with('Z'));
    }
}
