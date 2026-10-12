//! Nudges the brain's marks onto what's really on screen (MarkSnapper.swift). Models guess pixels from a
//! downscaled screenshot and drift by a few to tens of pixels; the words (read on device with Windows OCR
//! right after capture) and the controls (UI Automation) are exact.

use super::{capture, uia};
use crate::brain::{PointTag, Shape, Shot};
use std::sync::{Arc, Mutex, OnceLock};

/// A rectangle (screenshot pixels or physical screen pixels, top-left origin).
#[derive(Clone, Copy, Debug, Default, PartialEq)]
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
    pub fn from_edges(left: f64, top: f64, right: f64, bottom: f64) -> Self {
        Self { x: left, y: top, w: right - left, h: bottom - top }
    }
    pub fn max_x(&self) -> f64 {
        self.x + self.w
    }
    pub fn max_y(&self) -> f64 {
        self.y + self.h
    }
    pub fn mid(&self) -> (f64, f64) {
        (self.x + self.w / 2.0, self.y + self.h / 2.0)
    }
    pub fn inset(&self, dx: f64, dy: f64) -> Self {
        Self { x: self.x + dx, y: self.y + dy, w: self.w - 2.0 * dx, h: self.h - 2.0 * dy }
    }
    pub fn contains(&self, (x, y): (f64, f64)) -> bool {
        x >= self.x && x <= self.max_x() && y >= self.y && y <= self.max_y()
    }
    pub fn union(&self, o: &Self) -> Self {
        Self::from_edges(self.x.min(o.x), self.y.min(o.y), self.max_x().max(o.max_x()), self.max_y().max(o.max_y()))
    }
    pub fn intersection(&self, o: &Self) -> Option<Self> {
        let r = Self::from_edges(self.x.max(o.x), self.y.max(o.y), self.max_x().min(o.max_x()), self.max_y().min(o.max_y()));
        (r.w > 0.0 && r.h > 0.0).then_some(r)
    }
}

/// A word on a screenshot, in its pixels.
#[derive(Clone, Debug, PartialEq)]
pub struct Word {
    pub text: String,
    pub rect: Rect,
    /// Index of the line the word belongs to.
    pub line: usize,
}

// MARK: Screen text

type Words = Arc<OnceLock<Vec<Word>>>;
/// The words of the last few shots, by their JPEG's address (newest last).
static TEXTS: Mutex<Vec<(usize, Words)>> = Mutex::new(Vec::new());

fn key(shot: &Shot) -> usize {
    Arc::as_ptr(&shot.jpeg) as usize
}

/// Reads the words of a capture (`bgra`, `width`×`height`) on a worker thread and files them under the
/// shot, in its `shot_width`×`shot_height` pixel space. Marks drawn before it's done just aren't snapped.
pub(crate) fn read_in_background(shot: &Shot, bgra: Vec<u8>, width: u32, height: u32) {
    let words: Words = Arc::default();
    {
        let mut texts = TEXTS.lock().unwrap();
        texts.push((key(shot), words.clone()));
        let excess = texts.len().saturating_sub(6);
        texts.drain(..excess);
    }
    let (sw, sh) = (shot.pixel_width, shot.pixel_height);
    std::thread::Builder::new()
        .name("ocr".into())
        .spawn(move || {
            words.set(ocr(&bgra, width, height, sw, sh).unwrap_or_default()).ok();
        })
        .ok();
}

/// The words on `shot`, if they've been read.
pub fn words(shot: &Shot) -> Option<Vec<Word>> {
    let k = key(shot);
    let texts = TEXTS.lock().unwrap();
    texts.iter().rev().find(|(p, _)| *p == k).and_then(|(_, w)| w.get().cloned())
}

/// Windows OCR over a BGRA image, reported in a `out_w`×`out_h` space. Shrunk to 1920 px first: full 4K
/// takes much longer for the same text.
pub(crate) fn ocr(bgra: &[u8], width: u32, height: u32, out_w: u32, out_h: u32) -> Option<Vec<Word>> {
    use windows::Graphics::Imaging::{BitmapAlphaMode, BitmapPixelFormat, SoftwareBitmap};
    use windows::Media::Ocr::OcrEngine;
    use windows::Storage::Streams::DataWriter;
    super::com();
    let long = width.max(height);
    let (pixels, w, h);
    let shrunk;
    if long > 1920 {
        let k = 1920.0 / f64::from(long);
        (w, h) = (((f64::from(width) * k) as u32).max(1), ((f64::from(height) * k) as u32).max(1));
        shrunk = capture::resize(bgra, width, height, w, h)?;
        pixels = shrunk.as_slice();
    } else {
        (pixels, w, h) = (bgra, width, height);
    }
    let engine = OcrEngine::TryCreateFromUserProfileLanguages().ok()?;
    let writer = DataWriter::new().ok()?;
    writer.WriteBytes(pixels).ok()?;
    let buffer = writer.DetachBuffer().ok()?;
    let bitmap = SoftwareBitmap::CreateCopyWithAlphaFromBuffer(&buffer, BitmapPixelFormat::Bgra8, w as i32, h as i32, BitmapAlphaMode::Ignore).ok()?;
    let result = engine.RecognizeAsync(&bitmap).ok()?.join().ok()?;
    let (kx, ky) = (f64::from(out_w) / f64::from(w), f64::from(out_h) / f64::from(h));
    let mut out = Vec::new();
    let lines = result.Lines().ok()?;
    for i in 0..lines.Size().unwrap_or(0) {
        let Ok(words) = lines.GetAt(i).and_then(|l| l.Words()) else { continue };
        for j in 0..words.Size().unwrap_or(0) {
            let Ok(word) = words.GetAt(j) else { continue };
            let (Ok(text), Ok(r)) = (word.Text(), word.BoundingRect()) else { continue };
            let rect = Rect::new(f64::from(r.X) * kx, f64::from(r.Y) * ky, f64::from(r.Width) * kx, f64::from(r.Height) * ky);
            out.push(Word { text: text.to_string(), rect, line: i as usize });
        }
    }
    Some(out)
}

// MARK: Snapping

/// How far (as a share of the screenshot width) a mark may move to reach its thing.
const REACH: f64 = 0.1;

/// Words in a label that say nothing about where to look.
const GENERIC: [&str; 26] = [
    "the", "this", "that", "here", "there", "icon", "button", "click", "tap", "open", "your", "and", "with", "for", "you", "it's", "its",
    "menu", "box", "area", "one", "these", "those", "type", "press", "hit",
];

fn norm(s: &str) -> String {
    s.to_lowercase().chars().filter(|c| c.is_alphanumeric()).collect()
}

/// The label's words worth looking for on screen.
pub fn keywords(label: &str) -> Vec<String> {
    label
        .to_lowercase()
        .split(|c: char| !c.is_alphanumeric() && c != '\'')
        .map(norm)
        .filter(|w| w.chars().count() >= 2 && !GENERIC.contains(&w.as_str()))
        .collect()
}

/// Where on screen the label's words are written, nearest `near` first (within reach). A run of words that
/// spells the whole label beats a single matching word.
pub fn find_label(label: &str, near: (f64, f64), words: &[Word], width: f64) -> Option<Rect> {
    let keys = keywords(label);
    if keys.is_empty() {
        return None;
    }
    let max_distance = width * REACH;
    let mut best: Option<(Rect, f64)> = None;
    let mut consider = |rect: Rect, strength: f64| {
        let (mx, my) = rect.mid();
        // Inside the rect counts as on top of it.
        let distance = if rect.inset(-4.0, -4.0).contains(near) { 0.0 } else { (mx - near.0).hypot(my - near.1) };
        if distance > max_distance {
            return;
        }
        let score = distance / strength;
        if best.is_none_or(|b| score < b.1) {
            best = Some((rect, score));
        }
    };
    let normalized: Vec<String> = words.iter().map(|w| norm(&w.text)).collect();
    for i in 0..words.len() {
        if normalized[i].is_empty() {
            continue;
        }
        // The whole label as consecutive words on one line ("new session").
        if keys.len() > 1 {
            let (mut j, mut k) = (i, 0);
            let mut rect: Option<Rect> = None;
            while j < words.len()
                && k < keys.len()
                && words[j].line == words[i].line
                && (normalized[j] == keys[k] || (normalized[j].starts_with(&keys[k]) && keys[k].chars().count() >= 4))
            {
                rect = Some(rect.map_or(words[j].rect, |r| r.union(&words[j].rect)));
                j += 1;
                k += 1;
            }
            if k == keys.len()
                && let Some(rect) = rect
            {
                consider(rect, 3.0);
            }
        }
        // One word matches one of the label's words ("export", "Export…").
        let word = &normalized[i];
        let n = word.chars().count();
        if keys.iter().any(|k| k == word || (k.chars().count() >= 4 && word.starts_with(k.as_str()) && n <= k.chars().count() + 3)) {
            consider(words[i].rect, if keys.len() == 1 { 2.0 } else { 1.0 });
        }
    }
    best.map(|b| b.0)
}

/// The words a text mark (highlight, underline) is over, as one tight rect; None when it covers no words.
pub fn text_under(rect: Rect, words: &[Word]) -> Option<Rect> {
    let area = rect.inset(-6.0, -6.0);
    let mut union: Option<Rect> = None;
    for word in words {
        let b = word.rect;
        let Some(overlap) = b.intersection(&area) else { continue };
        if b.w <= 0.0 || b.h <= 0.0 {
            continue;
        }
        // Mostly inside, and its middle line is inside (so a neighbouring line doesn't count).
        let mid_y = b.mid().1;
        if overlap.w * overlap.h >= 0.5 * b.w * b.h && area.y <= mid_y && mid_y <= area.max_y() {
            union = Some(union.map_or(b, |u| u.union(&b)));
        }
    }
    union
}

/// The tag with its coordinates moved onto the real thing, in screenshot pixels. `button` hit-tests the
/// real UI at a screenshot point (None = no small control there).
pub fn snap_with(tag: &PointTag, words: &[Word], width: f64, button: impl Fn((f64, f64)) -> Option<Rect>) -> PointTag {
    let mut t = tag.clone();
    match tag.shape {
        Shape::Tap | Shape::Circle | Shape::Check | Shape::Cross => {
            let at = (tag.x, tag.y);
            // The label's words written nearby (and the button they're on, if any) beat the guess; without
            // words (an icon), a real control under or right next to the guess.
            let target = match find_label(&tag.label, at, words, width) {
                Some(text) => button(text.mid()).or(Some(text)),
                None => button(at),
            };
            let Some(target) = target else { return t };
            (t.x, t.y) = target.mid();
            if tag.shape == Shape::Circle {
                // Its exact half-size: drawn as an oval that hugs it, not spilling onto the rows around it.
                t.x2 = target.w / 2.0;
                t.y2 = target.h / 2.0;
                t.radius = t.x2.max(t.y2);
            }
        }
        Shape::Highlight => {
            let rect = Rect::from_edges(tag.x, tag.y, tag.x2, tag.y2);
            let Some(target) = text_under(rect, words).or_else(|| find_label(&tag.label, rect.mid(), words, width)) else { return t };
            let r = target.inset(-3.0, -2.0);
            (t.x, t.y, t.x2, t.y2) = (r.x, r.y, r.max_x(), r.max_y());
        }
        Shape::Underline => {
            // A box around the text, or (older form) y is the text's bottom: the line just above it.
            let rect = if tag.y2 > tag.y + 2.0 {
                Rect::from_edges(tag.x, tag.y, tag.x2, tag.y2)
            } else {
                Rect::new(tag.x, tag.y - 16.0, tag.x2 - tag.x, 18.0)
            };
            let Some(target) = text_under(rect, words).or_else(|| find_label(&tag.label, rect.mid(), words, width)) else { return t };
            (t.x, t.x2, t.y, t.y2) = (target.x, target.max_x(), target.y, target.max_y());
        }
        Shape::Arrow => {
            // The tip lands on what it points at, when its label is written there.
            let Some(target) = find_label(&tag.label, (tag.x2, tag.y2), words, width) else { return t };
            // Stop just short of the words, on the side the arrow comes from.
            let (mx, my) = target.mid();
            let (dx, dy) = (mx - tag.x, my - tag.y);
            let len = dx.hypot(dy).max(1.0);
            let back = (len * 0.3).min(target.w.max(target.h) / 2.0 + 6.0);
            t.x2 = mx - dx / len * back;
            t.y2 = my - dy / len * back;
        }
        // Areas and free shapes are the brain's call.
        Shape::Box | Shape::Spotlight | Shape::Note | Shape::Path => {}
    }
    t
}

/// A brain mark snapped onto the real words and controls of `shot` (the host calls this before drawing).
/// Blocking (a few UI Automation hit tests); call it off the UI thread. `scale` is the overlay's DPI scale.
pub fn snap(tag: &PointTag, shot: &Shot, scale: f64) -> PointTag {
    let words = words(shot).unwrap_or_default();
    snap_with(tag, &words, f64::from(shot.pixel_width), |p| {
        uia::control_near(capture::to_screen(shot, p), scale).map(|r| capture::to_shot(shot, r))
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn word(text: &str, x: f64, y: f64, line: usize) -> Word {
        Word { text: text.into(), rect: Rect::new(x, y, 8.0 * text.chars().count() as f64, 14.0), line }
    }

    #[test]
    fn labels_and_marks_snap_onto_words() {
        assert_eq!(keywords("the Export button"), ["export"]);
        let words = vec![word("File", 10.0, 10.0, 0), word("New", 300.0, 200.0, 1), word("session", 336.0, 200.0, 1), word("Export…", 600.0, 400.0, 2)];
        // the whole label on one line beats a single word
        let r = find_label("new session", (320.0, 190.0), &words, 1280.0).unwrap();
        assert!(r.x == 300.0 && r.max_x() == 336.0 + 56.0, "{r:?}");
        assert_eq!(find_label("export", (590.0, 395.0), &words, 1280.0).unwrap().x, 600.0);
        // out of reach (10% of the width)
        assert!(find_label("export", (100.0, 100.0), &words, 1280.0).is_none());
        // a tap lands on the words, a circle hugs them
        let tap = snap_with(&PointTag::new(Shape::Tap, 590.0, 410.0, "export"), &words, 1280.0, |_| None);
        assert_eq!((tap.x, tap.y), (628.0, 407.0));
        let circle = snap_with(&PointTag::new(Shape::Circle, 590.0, 410.0, "export"), &words, 1280.0, |_| None);
        assert!(circle.x2 == 28.0 && circle.y2 == 7.0 && circle.radius == 28.0);
        // a button under the words wins; with no words, the control under the guess
        let button = Rect::new(590.0, 395.0, 80.0, 30.0);
        let on = snap_with(&PointTag::new(Shape::Tap, 590.0, 410.0, "export"), &words, 1280.0, |_| Some(button));
        assert_eq!((on.x, on.y), (630.0, 410.0));
        let icon = snap_with(&PointTag::new(Shape::Tap, 900.0, 900.0, "gear"), &words, 1280.0, |_| Some(button));
        assert_eq!((icon.x, icon.y), (630.0, 410.0));
        // highlights tighten onto the text under them; areas stay as they are
        let mut hl = PointTag::new(Shape::Highlight, 295.0, 195.0, "");
        (hl.x2, hl.y2) = (400.0, 216.0);
        let hl = snap_with(&hl, &words, 1280.0, |_| None);
        assert_eq!((hl.x, hl.y, hl.x2, hl.y2), (297.0, 198.0, 395.0, 216.0));
        let mut b = PointTag::new(Shape::Box, 1.0, 2.0, "export");
        (b.x2, b.y2) = (3.0, 4.0);
        assert_eq!(snap_with(&b, &words, 1280.0, |_| Some(button)), b);
    }

    #[test]
    fn reads_text_with_windows_ocr() {
        let (w, h, bgra) = capture::tests::text_image("Export settings");
        let words = ocr(&bgra, w, h, w / 2, h / 2).expect("an OCR language");
        let texts: Vec<&str> = words.iter().map(|w| w.text.as_str()).collect();
        assert!(texts.iter().any(|t| t.eq_ignore_ascii_case("export")), "{texts:?}");
        let export = words.iter().find(|w| w.text.eq_ignore_ascii_case("export")).unwrap();
        // drawn at (20, 20) in the full image: half that in the reported space
        assert!((export.rect.x - 10.0).abs() < 6.0 && export.rect.y < 20.0, "{export:?}");
    }
}
