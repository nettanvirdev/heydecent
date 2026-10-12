//! Streamed model text → speakable sentences, drawing marks, memory notes and agent hand-offs, as early
//! as possible (ReplyParser.swift).

use regex_lite::Regex;
use std::sync::LazyLock;

/// What the brain wants to draw on screen, in screenshot pixels. `[[kind:numbers|label|color]]`:
///   point:X,Y,R  box:X1,Y1,X2,Y2  underline:X1,Y1,X2,Y2 (or X1,X2,Y)  arrow:X1,Y1,X2,Y2  highlight:X1,Y1,X2,Y2
///   cross:X,Y,R  check:X,Y,R  tap:X,Y  spotlight:X1,Y1,X2,Y2  note:X,Y|text  path:x1,y1,x2,y2,…
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Shape {
    Circle,
    Box,
    Underline,
    Arrow,
    Highlight,
    Cross,
    Check,
    Tap,
    Spotlight,
    Note,
    Path,
}

#[derive(Clone, Debug, PartialEq)]
pub struct PointTag {
    pub shape: Shape,
    /// Circle: center. Box: top-left. Underline: start. Arrow: tail.
    pub x: f64,
    pub y: f64,
    /// Circle only.
    pub radius: f64,
    /// Box: bottom-right. Underline: end. Arrow: tip. Circle: half width and height when fitted (0 = use radius).
    pub x2: f64,
    pub y2: f64,
    pub label: String,
    /// Path only: x,y pairs.
    pub points: Vec<f64>,
    /// Optional color name (red, green, yellow, blue, purple, orange, pink, white).
    pub color: Option<String>,
}

impl PointTag {
    pub fn new(shape: Shape, x: f64, y: f64, label: &str) -> Self {
        Self { shape, x, y, radius: 40.0, x2: 0.0, y2: 0.0, label: label.to_owned(), points: Vec::new(), color: None }
    }
}

/// One piece of a streamed reply, ready to show and speak.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ReplySegment {
    /// What the bubble shows (keeps kaomoji).
    pub display: String,
    /// What the voice says (no kaomoji, emoji or symbols). May be empty.
    pub spoken: String,
}

#[derive(Clone, Debug, PartialEq)]
pub enum ReplyEvent {
    Segment(ReplySegment),
    Point(PointTag),
    /// `[[remember:user|…]]`: a note for a memory file (user, decent or memory).
    Remember { file: String, note: String },
    /// `[[agent:short title|full task]]`: hand a task to a background agent.
    Delegate { title: String, task: String },
}

/// Reply format (set by the system prompt): plain spoken sentences with `[[…]]` tags. Text is cut at
/// sentence ends so the voice can start on the first sentence while the rest is still streaming; the first
/// cut may happen at a comma once there's enough text, to get audio going sooner.
#[derive(Default)]
pub struct ReplyParser {
    buffer: String,
    emitted_any: bool,
    raw: String,
}

pub const TAG_OPEN: &str = "[[";
pub const TAG_CLOSE: &str = "]]";
/// Give up waiting for a tag to close after this many characters.
pub const MAX_TAG_LENGTH: usize = 160;
/// Agent tags carry a whole task description.
pub const MAX_AGENT_TAG_LENGTH: usize = 6_000;

impl ReplyParser {
    /// Everything received so far, tags included (what the model "said").
    pub fn raw(&self) -> &str {
        &self.raw
    }

    pub fn feed(&mut self, text: &str) -> Vec<ReplyEvent> {
        self.raw.push_str(text);
        self.buffer.push_str(text);
        self.drain(false)
    }

    pub fn finish(&mut self) -> Vec<ReplyEvent> {
        self.drain(true)
    }

    fn drain(&mut self, last: bool) -> Vec<ReplyEvent> {
        let mut events = Vec::new();
        loop {
            // Pull out complete tags first.
            if let Some(open) = self.buffer.find(TAG_OPEN) {
                let after = open + TAG_OPEN.len();
                if let Some(close) = self.buffer[after..].find(TAG_CLOSE).map(|i| after + i) {
                    let before = self.buffer[..open].to_owned();
                    let body = self.buffer[after..close].to_owned();
                    // Text before the tag is emitted as usual (it may hold whole sentences).
                    events.extend(self.cut_sentences(&before, true).0);
                    if let Some((file, note)) = parse_remember(&body) {
                        events.push(ReplyEvent::Remember { file, note });
                    } else if let Some((title, task)) = parse_agent(&body) {
                        events.push(ReplyEvent::Delegate { title, task });
                    } else if let Some(tag) = parse_tag(&body) {
                        events.push(ReplyEvent::Point(tag));
                    }
                    self.buffer.drain(..close + TAG_CLOSE.len());
                    continue;
                }
                let head: String = self.buffer[after..].trim_start().chars().take(6).collect();
                let limit = if head.to_lowercase() == "agent:" { MAX_AGENT_TAG_LENGTH } else { MAX_TAG_LENGTH };
                if self.buffer[open..].chars().count() > limit || last {
                    // Not a tag after all: treat the brackets as text.
                    self.buffer.replace_range(open..after, "[\u{200B}[");
                    continue;
                }
                // Wait for the tag to finish; sentences before it can still go.
                let before = self.buffer[..open].to_owned();
                let (out, rest) = self.cut_sentences(&before, false);
                events.extend(out);
                self.buffer = rest + &self.buffer[open..];
                return events;
            }
            let buffer = std::mem::take(&mut self.buffer);
            let (out, rest) = self.cut_sentences(&buffer, last);
            events.extend(out);
            self.buffer = rest;
            return events;
        }
    }

    /// Emits complete sentences from `text`; returns events and the unfinished remainder.
    fn cut_sentences(&mut self, text: &str, last: bool) -> (Vec<ReplyEvent>, String) {
        let mut events = Vec::new();
        let mut rest = text;
        while let Some(end) = sentence_end(rest, !self.emitted_any) {
            let piece = &rest[..end];
            rest = &rest[end..];
            events.extend(self.make_segment(piece));
        }
        if last {
            events.extend(self.make_segment(rest));
            return (events, String::new());
        }
        (events, rest.to_owned())
    }

    fn make_segment(&mut self, piece: &str) -> Option<ReplyEvent> {
        let display = clean(piece);
        if display.is_empty() {
            return None;
        }
        self.emitted_any = true;
        let spoken = speakable(&display);
        Some(ReplyEvent::Segment(ReplySegment { display, spoken }))
    }
}

/// Byte index just past the end of the first complete sentence, or None.
pub fn sentence_end(text: &str, eager: bool) -> Option<usize> {
    let chars: Vec<(usize, char)> = text.char_indices().collect();
    let at = |k: usize| chars.get(k).map_or(text.len(), |c| c.0);
    for (k, &(_, c)) in chars.iter().enumerate() {
        let count = k + 1;
        let next = at(k + 1);
        if c == '\n' {
            return Some(next);
        }
        if ".!?…".contains(c) {
            // Swallow closing quotes/brackets and repeated punctuation.
            let mut j = k + 1;
            while j < chars.len() && ".!?…\"')”’".contains(chars[j].1) {
                j += 1;
            }
            // Avoid cutting "e.g. " or decimals like "1.5 "; require a little length.
            if j < chars.len() && chars[j].1.is_whitespace() && count >= 2 && (count >= 8 || c != '.') {
                return Some(at(j));
            }
        }
        // A kaomoji followed by a space ends a thought too: "hey! (ˆ▽ˆ) so…"
        if c == ')'
            && chars.get(k + 1).is_some_and(|n| n.1.is_whitespace())
            && count >= 12
            && let Some(open) = chars[..k].iter().rposition(|x| x.1 == '(')
            && is_kaomoji(&chars[open..=k].iter().map(|x| x.1).collect::<Vec<_>>())
        {
            return Some(next);
        }
        // First segment: start speaking at a comma once there's a decent chunk.
        if eager && c == ',' && count >= 24 && chars.get(k + 1).is_some_and(|n| n.1.is_whitespace()) {
            return Some(next);
        }
    }
    None
}

/// Swift's `.whitespaces` trim (not newlines).
fn trim_sp(s: &str) -> &str {
    s.trim_matches(|c: char| c.is_whitespace() && c != '\n' && c != '\r')
}

/// Swift's `split(separator:maxSplits: 1)`, which skips empty pieces.
fn split_once_nonempty(s: &str) -> Vec<&str> {
    let s = s.trim_start_matches('|');
    if s.is_empty() {
        return Vec::new();
    }
    match s.find('|') {
        Some(i) if i + 1 < s.len() => vec![&s[..i], &s[i + 1..]],
        Some(i) => vec![&s[..i]],
        None => vec![s],
    }
}

fn strip_prefix_ci<'a>(s: &'a str, prefix: &str) -> Option<&'a str> {
    s.get(..prefix.len()).filter(|p| p.eq_ignore_ascii_case(prefix)).map(|_| &s[prefix.len()..])
}

/// `remember:user|note` → ("user", "note"); without a known file name the note goes to "memory".
pub fn parse_remember(body: &str) -> Option<(String, String)> {
    let rest = strip_prefix_ci(trim_sp(body), "remember:")?;
    let parts: Vec<&str> = split_once_nonempty(rest).into_iter().map(trim_sp).collect();
    if parts.len() == 2 && ["user", "decent", "memory"].contains(&parts[0].to_lowercase().as_str()) {
        return (!parts[1].is_empty()).then(|| (parts[0].to_lowercase(), super::prefix(parts[1], 300).to_owned()));
    }
    let note = trim_sp(rest);
    (!note.is_empty()).then(|| ("memory".to_owned(), super::prefix(note, 300).to_owned()))
}

/// `agent:title|task` → (title, task). Without a `|`, the whole thing is the task and its start the title.
pub fn parse_agent(body: &str) -> Option<(String, String)> {
    let rest = strip_prefix_ci(body.trim(), "agent:")?;
    let parts: Vec<&str> = split_once_nonempty(rest).into_iter().map(str::trim).collect();
    let first = *parts.first().filter(|f| !f.is_empty())?;
    if parts.len() == 2 && !parts[1].is_empty() {
        return Some((super::prefix(first, 80).to_owned(), parts[1].to_owned()));
    }
    let words = first.split(' ').filter(|w| !w.is_empty()).take(6).collect::<Vec<_>>().join(" ");
    Some((super::prefix(&words, 80).to_owned(), first.to_owned()))
}

pub const COLORS: [&str; 8] = ["red", "green", "yellow", "blue", "purple", "orange", "white", "pink"];

pub fn parse_tag(body: &str) -> Option<PointTag> {
    let trimmed = trim_sp(body);
    let (kind, rest) = trimmed.split_once(':')?;
    let kind = trim_sp(&kind.to_lowercase()).to_owned();
    let parts: Vec<&str> = rest.split('|').map(trim_sp).collect();
    let n: Vec<f64> = parts[0].split(',').filter(|s| !s.is_empty()).filter_map(|s| trim_sp(s).parse().ok()).collect();
    let mut label = parts.get(1).copied().unwrap_or("").to_owned();
    let mut color = parts.get(2).map(|c| c.to_lowercase());
    // "|red" with no label: the color slid into the label slot.
    if parts.len() == 2 && COLORS.contains(&label.to_lowercase().as_str()) {
        color = Some(label.to_lowercase());
        label.clear();
    }
    if color.as_deref().is_some_and(|c| !COLORS.contains(&c)) {
        color = None;
    }
    let label = super::prefix(&label, if kind == "note" { 90 } else { 40 }).to_owned();
    let ordered = |a: f64, b: f64| (a.min(b), a.max(b));
    let mut tag = match kind.as_str() {
        "point" | "circle" if n.len() >= 2 => {
            let mut t = PointTag::new(Shape::Circle, n[0], n[1], &label);
            t.radius = 8f64.max(if n.len() >= 3 { n[2] } else { 40.0 });
            t
        }
        "box" | "rect" | "highlight" | "spotlight" if n.len() >= 4 => {
            let ((x1, x2), (y1, y2)) = (ordered(n[0], n[2]), ordered(n[1], n[3]));
            let shape = match kind.as_str() {
                "highlight" => Shape::Highlight,
                "spotlight" => Shape::Spotlight,
                _ => Shape::Box,
            };
            PointTag { x2, y2, ..PointTag::new(shape, x1, y1, &label) }
        }
        "underline" if n.len() >= 4 => {
            // The text's box: drawn along its bottom.
            let ((x1, x2), (y1, y2)) = (ordered(n[0], n[2]), ordered(n[1], n[3]));
            PointTag { x2, y2, ..PointTag::new(Shape::Underline, x1, y1, &label) }
        }
        "underline" if n.len() >= 3 => {
            // Older form X1,X2,Y with Y the baseline.
            let (x1, x2) = ordered(n[0], n[1]);
            PointTag { x2, y2: n[2], ..PointTag::new(Shape::Underline, x1, n[2], &label) }
        }
        "arrow" if n.len() >= 4 => PointTag { x2: n[2], y2: n[3], ..PointTag::new(Shape::Arrow, n[0], n[1], &label) },
        "cross" | "check" if n.len() >= 2 => {
            let shape = if kind == "cross" { Shape::Cross } else { Shape::Check };
            PointTag { radius: 8f64.max(if n.len() >= 3 { n[2] } else { 18.0 }), ..PointTag::new(shape, n[0], n[1], &label) }
        }
        "tap" | "click" if n.len() >= 2 => PointTag::new(Shape::Tap, n[0], n[1], &label),
        "note" if n.len() >= 2 && !label.is_empty() => PointTag::new(Shape::Note, n[0], n[1], &label),
        "path" | "line" if n.len() >= 4 => {
            let points: Vec<f64> = n.iter().copied().take(40.min(n.len() / 2 * 2)).collect();
            PointTag { points: points.clone(), ..PointTag::new(Shape::Path, points[0], points[1], &label) }
        }
        _ => return None,
    };
    tag.color = color;
    Some(tag)
}

static DID_PAIR: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?s)<did>.*?</did>").unwrap());
static DID_OPEN: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"<did>[^<]*").unwrap());
static LIST_MARK: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?m)^\s*(#+|[-*•]|\d+\.)\s+").unwrap());

/// Removes `<did>…</did>` notes (and stray halves of them, since replies are cut into sentences).
pub fn strip_action_notes(s: &str) -> String {
    if !s.contains("did>") {
        return s.to_owned();
    }
    let t = DID_PAIR.replace_all(s, "");
    let t = DID_OPEN.replace_all(&t, "");
    t.replace("</did>", "").trim().to_owned()
}

fn collapse_whitespace(s: &str) -> String {
    s.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// Collapses whitespace and strips markdown the bubble can't render.
pub fn clean(s: &str) -> String {
    let t = strip_action_notes(s).replace("**", "").replace("__", "").replace('`', "");
    collapse_whitespace(&LIST_MARK.replace_all(&t, ""))
}

/// Text for the voice: drops kaomoji, emoji and stray symbols.
pub fn speakable(s: &str) -> String {
    let chars: Vec<char> = s.chars().collect();
    let mut out = String::with_capacity(s.len());
    let mut i = 0;
    // Kaomoji: a short parenthesized run with no letters/digits, optionally followed by a letter like "v",
    // then a space, the end or punctuation.
    let boundary = |k: usize| k >= chars.len() || chars[k].is_whitespace() || ".,!?".contains(chars[k]);
    while i < chars.len() {
        if chars[i] == '(' {
            let run = chars[i + 1..].iter().take_while(|c| !c.is_ascii_alphanumeric() && **c != '(' && **c != ')').count();
            let close = i + 1 + run;
            if (1..=14).contains(&run) && chars.get(close) == Some(&')') {
                let after = close + 1;
                if chars.get(after).is_some_and(char::is_ascii_alphabetic) && boundary(after + 1) {
                    i = after + 1;
                    continue;
                }
                if boundary(after) {
                    i = after;
                    continue;
                }
            }
        }
        let c = chars[i];
        if !is_emoji(c) {
            out.push(if "~^*_=<>|\\".contains(c) { ' ' } else { c });
        }
        i += 1;
    }
    collapse_whitespace(&out)
}

/// Emoji the voice shouldn't read (Swift: `isEmojiPresentation || isEmoji && value > 0x2000`).
// ponytail: a hand range table, not the full Unicode emoji data; update if new emoji get read out.
fn is_emoji(c: char) -> bool {
    let v = c as u32;
    matches!(v,
        0x203C | 0x2049 | 0x2122 | 0x2139 | 0x2194..=0x2199 | 0x21A9..=0x21AA | 0x231A..=0x231B | 0x2328 | 0x23CF
        | 0x23E9..=0x23F3 | 0x23F8..=0x23FA | 0x24C2 | 0x25AA..=0x25AB | 0x25B6 | 0x25C0 | 0x25FB..=0x25FE
        | 0x2600..=0x2604 | 0x260E | 0x2611 | 0x2614..=0x2615 | 0x2618 | 0x261D | 0x2620 | 0x2622..=0x2623 | 0x2626
        | 0x262A | 0x262E..=0x262F | 0x2638..=0x263A | 0x2640 | 0x2642 | 0x2648..=0x2653 | 0x265F..=0x2660 | 0x2663
        | 0x2665..=0x2666 | 0x2668 | 0x267B | 0x267E..=0x267F | 0x2692..=0x2697 | 0x2699 | 0x269B..=0x269C
        | 0x26A0..=0x26A1 | 0x26A7 | 0x26AA..=0x26AB | 0x26B0..=0x26B1 | 0x26BD..=0x26BE | 0x26C4..=0x26C5 | 0x26C8
        | 0x26CE..=0x26CF | 0x26D1 | 0x26D3..=0x26D4 | 0x26E9..=0x26EA | 0x26F0..=0x26F5 | 0x26F7..=0x26FA | 0x26FD
        | 0x2702 | 0x2705 | 0x2708..=0x270D | 0x270F | 0x2712 | 0x2714 | 0x2716 | 0x271D | 0x2721 | 0x2728
        | 0x2733..=0x2734 | 0x2744 | 0x2747 | 0x274C | 0x274E | 0x2753..=0x2755 | 0x2757 | 0x2763..=0x2764
        | 0x2795..=0x2797 | 0x27A1 | 0x27B0 | 0x27BF | 0x2934..=0x2935 | 0x2B05..=0x2B07 | 0x2B1B..=0x2B1C | 0x2B50
        | 0x2B55 | 0x3030 | 0x303D | 0x3297 | 0x3299 | 0x1F000..=0x1FAFF)
}

pub fn is_kaomoji(s: &[char]) -> bool {
    if s.len() < 2 {
        return false;
    }
    let inner = &s[1..s.len() - 1];
    !inner.is_empty() && inner.len() <= 14 && !inner.iter().any(|c| c.is_ascii_alphabetic() || c.is_numeric())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn all(text: &str) -> (Vec<ReplyEvent>, ReplyParser) {
        let mut p = ReplyParser::default();
        let mut events = p.feed(text);
        events.extend(p.finish());
        (events, p)
    }

    fn by_char(text: &str) -> Vec<ReplyEvent> {
        let mut p = ReplyParser::default();
        let mut events: Vec<ReplyEvent> = text.chars().flat_map(|c| p.feed(&c.to_string())).collect();
        events.extend(p.finish());
        events
    }

    fn segments(events: &[ReplyEvent]) -> Vec<ReplySegment> {
        events.iter().filter_map(|e| if let ReplyEvent::Segment(s) = e { Some(s.clone()) } else { None }).collect()
    }

    #[test]
    fn streaming_and_tags() {
        // Streaming in tiny pieces gives the same result as one piece.
        let reply = "found it! [[point:412,88,30|export button]] it's right up in the toolbar. click it and pick pdf (ˆ▽ˆ)";
        let (a, parser) = all(reply);
        assert_eq!(a, by_char(reply), "chunking doesn't change output");
        let points: Vec<_> = a.iter().filter_map(|e| if let ReplyEvent::Point(p) = e { Some(p.clone()) } else { None }).collect();
        assert_eq!(points, vec![PointTag { radius: 30.0, ..PointTag::new(Shape::Circle, 412.0, 88.0, "export button") }]);
        let segs = segments(&a);
        assert!(!segs.iter().any(|s| s.display.contains("[[") || s.display.contains("point:")));
        assert!(segs.len() >= 3, "{segs:?}");
        let last = segs.last().unwrap();
        assert!(last.display.contains("(ˆ▽ˆ)") && !last.spoken.contains('ˆ'), "{last:?}");
        assert_eq!(parser.raw(), reply);

        let (steps, _) = all("open file [[point:80,12,20|file]] then export [[box:60,200,180,230|export]] done.");
        let shapes: Vec<Shape> = steps.iter().filter_map(|e| if let ReplyEvent::Point(p) = e { Some(p.shape) } else { None }).collect();
        assert_eq!(shapes, vec![Shape::Circle, Shape::Box], "several tags in order");
    }

    #[test]
    fn shapes() {
        assert_eq!(parse_tag("box:300,200,100,50|settings panel"), Some(PointTag { x2: 300.0, y2: 200.0, ..PointTag::new(Shape::Box, 100.0, 50.0, "settings panel") }));
        assert_eq!(parse_tag("underline:40,220,96|this line"), Some(PointTag { x2: 220.0, y2: 96.0, ..PointTag::new(Shape::Underline, 40.0, 96.0, "this line") }));
        assert_eq!(parse_tag("arrow:10,20,300,400|drag here"), Some(PointTag { x2: 300.0, y2: 400.0, ..PointTag::new(Shape::Arrow, 10.0, 20.0, "drag here") }));
        assert_eq!(parse_tag("circle:5,6,7|x").unwrap().shape, Shape::Circle);
        assert_eq!(parse_tag("sparkle:1,2|x"), None);
        assert_eq!(parse_tag("box:1,2,30,40|careful|red").unwrap().color.as_deref(), Some("red"));
        let tap = parse_tag("tap:5,6|green").unwrap();
        assert!(tap.label.is_empty() && tap.color.as_deref() == Some("green"));
        assert_eq!(parse_tag("point:1,2,3|x|chartreuse").unwrap().color, None);
        assert_eq!(parse_tag("highlight:1,2,30,40|x").unwrap().shape, Shape::Highlight);
        assert_eq!(parse_tag("spotlight:1,2,30,40|x").unwrap().shape, Shape::Spotlight);
        assert_eq!(parse_tag("check:1,2,9|ok").unwrap().shape, Shape::Check);
        assert_eq!(parse_tag("cross:1,2|no").unwrap().shape, Shape::Cross);
        assert_eq!(parse_tag("tap:1,2").unwrap().shape, Shape::Tap);
        assert_eq!(parse_tag("note:10,20|save first, then quit").unwrap().label, "save first, then quit");
        assert_eq!(parse_tag("note:10,20"), None);
        assert_eq!(parse_tag("path:1,2,3,4,5,6,7|route").unwrap().points, vec![1.0, 2.0, 3.0, 4.0, 5.0, 6.0]);
        assert_eq!(parse_tag("box:1,2,3|x"), None);
        let legacy = parse_tag("underline:40,220,96|x").unwrap();
        assert!(legacy.y == 96.0 && legacy.y2 == 96.0 && legacy.x2 == 220.0);
        for example in ["highlight:120,400,520,430|the error", "underline:140,366,460,382|path", "spotlight:0,60,420,900|inbox", "note:1100,60|green means all synced"] {
            assert!(parse_tag(example).is_some(), "{example}");
        }
    }

    #[test]
    fn memory_and_agents() {
        let (mem, _) = all("nice to meet you, tanvir! [[remember:user|Name is Tanvir; builds HeyDecent]] what's up?");
        assert!(mem.contains(&ReplyEvent::Remember { file: "user".into(), note: "Name is Tanvir; builds HeyDecent".into() }));
        assert!(!segments(&mem).iter().any(|s| s.display.contains("remember")));
        assert_eq!(parse_remember("remember:launch is friday").unwrap().0, "memory");

        // Agent hand-off: a long task survives streaming, isn't spoken, and parses the same in pieces.
        let task = "Compare the three most popular Windows taskbar apps (Start11, TranslucentTB, RoundedTB): price, features, \
                    Windows versions supported, and what reviewers on Reddit and Neowin say about each. The user cares most \
                    about battery use and multi-monitor support. Give a short recommendation at the end.";
        let handoff = format!("on it, i'll have an agent dig into that. [[agent:Taskbar apps compared|{task}]] it'll report back soon.");
        let (h, _) = all(&handoff);
        assert!(h.contains(&ReplyEvent::Delegate { title: "Taskbar apps compared".into(), task: task.into() }), "{h:?}");
        assert!(task.chars().count() > MAX_TAG_LENGTH);
        assert_eq!(h, by_char(&handoff));
        let text = segments(&h).iter().map(|s| s.display.clone()).collect::<Vec<_>>().join(" ");
        assert!(!text.contains("agent:") && !text.contains("Start11") && text.contains("report back"), "{text}");
        assert_eq!(parse_agent("agent:find the best standing desk under $400").unwrap().0, "find the best standing desk under");
        assert_eq!(parse_agent("agent: "), None);
    }

    #[test]
    fn cutting_and_cleaning() {
        // First words go out before the sentence ends when it's long.
        let mut c = ReplyParser::default();
        assert_eq!(c.feed("so the thing you're looking at is the task manager window, which shows").len(), 1);
        // Unclosed brackets become text eventually.
        let (d, _) = all("use [[ brackets like this for arrays. ok?");
        assert!(segments(&d).iter().any(|s| s.display.contains("brackets")));
        assert_eq!(clean("**bold** and `code`\n- item"), "bold and code item");
        assert_eq!(speakable("hold the keys (^_^)v"), "hold the keys");
        assert_eq!(sentence_end("it costs 1.5 dollars today", false), None);
        assert_eq!(strip_action_notes("done <did>opened Edge · clicked play</did> ok"), "done  ok");
    }
}
