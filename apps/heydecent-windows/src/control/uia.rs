//! UI Automation, the Mac's Accessibility here: the front window's controls with the ids the brain sees,
//! the control at a point, the focused one, and pressing a control without moving the pointer.
#![allow(non_upper_case_globals)] // matching on the SDK's UIA_*ControlTypeId constants

use super::snap::Rect;
use super::{apps, capture};
use crate::brain::Shot;
use std::collections::HashMap;
use std::time::Duration;
use windows::Win32::Foundation::{HWND, POINT};
use windows::Win32::System::Com::{CLSCTX_INPROC_SERVER, CoCreateInstance};
use windows::Win32::System::Variant::VARIANT;
use windows::Win32::UI::Accessibility::*;
use windows::core::Interface;

thread_local! {
    static UIA: Option<IUIAutomation> = {
        super::com();
        let uia: Option<IUIAutomation> = unsafe { CoCreateInstance(&CUIAutomation8, None, CLSCTX_INPROC_SERVER) }.ok();
        // A hung app can't stall a step for long.
        if let Some(u2) = uia.as_ref().and_then(|u| u.cast::<IUIAutomation2>().ok()) {
            unsafe {
                u2.SetConnectionTimeout(1000).ok();
                u2.SetTransactionTimeout(1500).ok();
            }
        }
        uia
    };
}

fn with<T>(f: impl FnOnce(&IUIAutomation) -> Option<T>) -> Option<T> {
    UIA.with(|u| u.as_ref().and_then(f))
}

fn own_pid() -> i32 {
    std::process::id() as i32
}

/// A control in another app.
#[derive(Clone)]
pub struct Element(IUIAutomationElement);

// SAFETY: UI Automation's client objects are free-threaded, and every thread that touches them joins the
// multithreaded apartment first (`super::com`).
unsafe impl Send for Element {}
unsafe impl Sync for Element {}

impl Element {
    pub fn control_type(&self) -> UIA_CONTROLTYPE_ID {
        unsafe { self.0.CurrentControlType() }.unwrap_or_default()
    }

    /// What it's called: its name, else its help text.
    pub fn name(&self) -> String {
        let name = unsafe { self.0.CurrentName() }.map(|s| s.to_string()).unwrap_or_default();
        let name = name.trim();
        if !name.is_empty() {
            return name.to_owned();
        }
        unsafe { self.0.CurrentHelpText() }.map(|s| s.to_string().trim().to_owned()).unwrap_or_default()
    }

    pub fn is_password(&self) -> bool {
        unsafe { self.0.CurrentIsPassword() }.is_ok_and(|b| b.as_bool())
    }

    pub fn kind(&self) -> &'static str {
        kind(self.control_type(), self.is_password())
    }

    pub fn set_focus(&self) -> bool {
        unsafe { self.0.SetFocus() }.is_ok()
    }

    /// A field whose Enter probably sends something to someone (a message, a reply, a comment).
    pub fn is_message_field(&self) -> bool {
        let n = self.name().to_lowercase();
        !n.contains("search") && ["message", "reply", "comment", "chat", "tweet", "post", "write", "compose", "send"].iter().any(|w| n.contains(w))
    }
}

/// The controls listed for the brain (the Mac's buttons, checkboxes, links, tabs, fields, rows…).
const LISTED: [UIA_CONTROLTYPE_ID; 14] = [
    UIA_ButtonControlTypeId,
    UIA_CheckBoxControlTypeId,
    UIA_RadioButtonControlTypeId,
    UIA_ComboBoxControlTypeId,
    UIA_MenuItemControlTypeId,
    UIA_HyperlinkControlTypeId,
    UIA_TabItemControlTypeId,
    UIA_EditControlTypeId,
    UIA_SliderControlTypeId,
    UIA_ListItemControlTypeId,
    UIA_DataItemControlTypeId,
    UIA_TreeItemControlTypeId,
    UIA_SpinnerControlTypeId,
    UIA_SplitButtonControlTypeId,
];

/// What the brain calls a control.
fn kind(t: UIA_CONTROLTYPE_ID, password: bool) -> &'static str {
    match t {
        UIA_ButtonControlTypeId => "button",
        UIA_CheckBoxControlTypeId => "checkbox",
        UIA_RadioButtonControlTypeId => "option",
        UIA_ComboBoxControlTypeId => "combo box",
        UIA_MenuItemControlTypeId => "menu item",
        UIA_HyperlinkControlTypeId => "link",
        UIA_TabItemControlTypeId => "tab",
        UIA_EditControlTypeId if password => "password field",
        UIA_EditControlTypeId => "text field",
        UIA_DocumentControlTypeId => "text area",
        UIA_SliderControlTypeId => "slider",
        UIA_ListItemControlTypeId | UIA_TreeItemControlTypeId => "row",
        UIA_DataItemControlTypeId => "cell",
        UIA_SpinnerControlTypeId => "stepper",
        UIA_SplitButtonControlTypeId => "menu button",
        UIA_TextControlTypeId => "text",
        UIA_ImageControlTypeId => "image",
        UIA_WindowControlTypeId => "window",
        _ => "control",
    }
}

fn is_row(t: UIA_CONTROLTYPE_ID) -> bool {
    matches!(t, UIA_ListItemControlTypeId | UIA_DataItemControlTypeId | UIA_TreeItemControlTypeId)
}

fn rect(r: windows::Win32::Foundation::RECT) -> Rect {
    Rect::from_edges(f64::from(r.left), f64::from(r.top), f64::from(r.right), f64::from(r.bottom))
}

/// One control found in a window, physical pixels.
struct Found {
    element: Element,
    control_type: UIA_CONTROLTYPE_ID,
    name: String,
    rect: Rect,
    password: bool,
}

/// The window's on-screen controls of the listed kinds, in one cross-process call.
fn find(u: &IUIAutomation, hwnd: HWND) -> Option<Vec<Found>> {
    unsafe {
        let root = u.ElementFromHandle(hwnd).ok()?;
        let cache = u.CreateCacheRequest().ok()?;
        for p in [UIA_ControlTypePropertyId, UIA_NamePropertyId, UIA_BoundingRectanglePropertyId, UIA_IsPasswordPropertyId, UIA_HelpTextPropertyId] {
            cache.AddProperty(p).ok()?;
        }
        let of = |t: UIA_CONTROLTYPE_ID| u.CreatePropertyCondition(UIA_ControlTypePropertyId, &VARIANT::from(t.0));
        let mut types = of(LISTED[0]).ok()?;
        for t in &LISTED[1..] {
            types = u.CreateOrCondition(&types, &of(*t).ok()?).ok()?;
        }
        let shown = u.CreatePropertyCondition(UIA_IsOffscreenPropertyId, &VARIANT::from(false)).ok()?;
        let condition = u.CreateAndCondition(&types, &shown).ok()?;
        let all = root.FindAllBuildCache(TreeScope_Descendants, &condition, &cache).ok()?;
        let mut out = Vec::new();
        for i in 0..all.Length().unwrap_or(0).min(3000) {
            let Ok(e) = all.GetElement(i) else { continue };
            let Ok(r) = e.CachedBoundingRectangle() else { continue };
            let mut name = e.CachedName().map(|s| s.to_string()).unwrap_or_default().trim().to_owned();
            if name.is_empty() {
                name = e.CachedHelpText().map(|s| s.to_string()).unwrap_or_default().trim().to_owned();
            }
            out.push(Found {
                control_type: e.CachedControlType().unwrap_or_default(),
                password: e.CachedIsPassword().is_ok_and(|b| b.as_bool()),
                rect: rect(r),
                name,
                element: Element(e),
            });
        }
        Some(out)
    }
}

/// The front window's controls (buttons, links, fields, rows…) with ids and screenshot positions, as the
/// brain's text, and the controls by id. `scale` is the overlay's DPI scale.
pub fn list_controls(shot: &Shot, scale: f64) -> (String, HashMap<u32, (Element, Rect)>) {
    let mut elements = HashMap::new();
    let Some(hwnd) = apps::front_window() else { return ("No app in front.".into(), elements) };
    let app = apps::window_app_name(hwnd).unwrap_or_else(|| "the app".into());
    let found = with(|u| find(u, HWND(hwnd))).unwrap_or_default();
    let mut window = windows_sys::Win32::Foundation::RECT { left: 0, top: 0, right: 0, bottom: 0 };
    unsafe { windows_sys::Win32::UI::WindowsAndMessaging::GetWindowRect(hwnd, &mut window) };
    let window = Rect::from_edges(f64::from(window.left), f64::from(window.top), f64::from(window.right), f64::from(window.bottom));
    let screen = Rect::new(0.0, 0.0, f64::from(shot.pixel_width), f64::from(shot.pixel_height));
    let min = 4.0 * scale;
    let mut kept: Vec<&Found> = found
        .iter()
        .filter(|f| f.rect.w >= min && f.rect.h >= min && f.rect.h < 400.0 * scale && f.rect.intersection(&window).is_some())
        // Unnamed rows and cells say nothing.
        .filter(|f| !(f.name.is_empty() && is_row(f.control_type)))
        .collect();
    // A named button or link is enough; what's inside it is just its label.
    let containers: Vec<Rect> = kept.iter().filter(|f| !f.name.is_empty() && !is_row(f.control_type)).map(|f| f.rect).collect();
    kept.retain(|f| !containers.iter().any(|c| *c != f.rect && c.contains((f.rect.x, f.rect.y)) && c.contains((f.rect.max_x(), f.rect.max_y()))));
    let mut listed: Vec<(&Found, Rect)> = kept.into_iter().map(|f| (f, capture::to_shot(shot, f.rect))).filter(|(_, px)| px.intersection(&screen).is_some()).collect();
    // Reading order: top to bottom (in bands), left to right.
    listed.sort_by(|a, b| ((a.1.y / 8.0).floor(), a.1.x).partial_cmp(&((b.1.y / 8.0).floor(), b.1.x)).unwrap_or(std::cmp::Ordering::Equal));
    let mut lines = Vec::new();
    for (index, (f, px)) in listed.into_iter().take(90).enumerate() {
        let id = index as u32 + 1;
        elements.insert(id, (f.element.clone(), f.rect));
        let label = if f.name.is_empty() { String::new() } else { format!(" \"{}\"", crate::brain::prefix(&f.name, 60)) };
        let (x, y) = px.mid();
        lines.push(format!("[{id}] {}{label} at {},{}", kind(f.control_type, f.password), x as i64, y as i64));
    }
    let mut text = format!("Front app: {app}.");
    if lines.is_empty() {
        text += " It doesn't list its controls; click by x,y and the thing's visible text.";
    } else {
        text += " Controls in its window (id, kind, name, center in screenshot px):\n";
        text += &lines.join("\n");
    }
    if let Some(focused) = focused() {
        let name = focused.name();
        let label = if name.is_empty() { String::new() } else { format!(" \"{}\"", crate::brain::prefix(&name, 40)) };
        text += &format!("\nTyping goes to: {}{label}.", focused.kind());
    }
    (text, elements)
}

/// The control at a physical screen point, unless it's one of ours.
pub fn element_at((x, y): (i32, i32)) -> Option<Element> {
    with(|u| {
        let e = unsafe { u.ElementFromPoint(POINT { x, y }) }.ok()?;
        (unsafe { e.CurrentProcessId() }.ok()? != own_pid()).then_some(Element(e))
    })
}

/// The control that has the keyboard focus.
pub fn focused() -> Option<Element> {
    with(|u| unsafe { u.GetFocusedElement() }.ok().map(Element))
}

/// The kinds of control a mark may snap onto.
const SNAPPABLE: [UIA_CONTROLTYPE_ID; 13] = [
    UIA_ButtonControlTypeId,
    UIA_CheckBoxControlTypeId,
    UIA_RadioButtonControlTypeId,
    UIA_ComboBoxControlTypeId,
    UIA_SplitButtonControlTypeId,
    UIA_MenuItemControlTypeId,
    UIA_HyperlinkControlTypeId,
    UIA_TabItemControlTypeId,
    UIA_ImageControlTypeId,
    UIA_EditControlTypeId,
    UIA_SliderControlTypeId,
    UIA_SpinnerControlTypeId,
    UIA_ListItemControlTypeId,
];

/// The small control nearest a physical screen point (ControlFinder): checks the point and a few spots around
/// it, since guesses are often a little off. Its rect in physical pixels.
pub fn control_near((x, y): (i32, i32), scale: f64) -> Option<Rect> {
    with(|u| {
        let walker = unsafe { u.ControlViewWalker() }.ok()?;
        let at = (f64::from(x), f64::from(y));
        let offsets = [(0.0, 0.0), (10.0, 0.0), (-10.0, 0.0), (0.0, 8.0), (0.0, -8.0)];
        let mut best: Option<(Rect, f64)> = None;
        for (dx, dy) in offsets {
            let probe = POINT { x: x + (dx * scale) as i32, y: y + (dy * scale) as i32 };
            let Ok(e) = (unsafe { u.ElementFromPoint(probe) }) else { continue };
            if unsafe { e.CurrentProcessId() }.is_ok_and(|p| p == own_pid()) {
                continue;
            }
            let Some(r) = small_control(&walker, e, scale) else { continue };
            let (mx, my) = r.mid();
            let d = if r.contains(at) { 0.0 } else { (mx - at.0).hypot(my - at.1) };
            if best.is_none_or(|b| d < b.1) {
                best = Some((r, d));
            }
            if d == 0.0 {
                break;
            }
        }
        best.filter(|b| b.1 <= 24.0 * scale).map(|b| b.0)
    })
}

/// The element, or its nearest parent, when it's a control of button size.
fn small_control(walker: &IUIAutomationTreeWalker, start: IUIAutomationElement, scale: f64) -> Option<Rect> {
    let mut e = start;
    for _ in 0..3 {
        let t = unsafe { e.CurrentControlType() }.ok()?;
        if SNAPPABLE.contains(&t)
            && let Ok(r) = unsafe { e.CurrentBoundingRectangle() }
        {
            let r = rect(r);
            if r.w >= 8.0 * scale && r.h >= 8.0 * scale && r.w <= 220.0 * scale && r.h <= 72.0 * scale {
                // Images only count when they're small (an icon).
                if t == UIA_ImageControlTypeId && (r.w > 64.0 * scale || r.h > 64.0 * scale) {
                    return None;
                }
                return Some(r);
            }
        }
        e = unsafe { walker.GetParentElement(&e) }.ok()?;
    }
    None
}

/// Presses a control through UI Automation when it lets us: exact, and the pointer doesn't move. False when
/// it can't be pressed that way (rows, fields and text get a real click instead).
pub fn press(e: &Element) -> bool {
    let t = e.control_type();
    if is_row(t) || matches!(t, UIA_EditControlTypeId | UIA_TextControlTypeId | UIA_DocumentControlTypeId) {
        return false;
    }
    // Invoking a classic button that opens a dialog only returns when the dialog closes: don't wait for that.
    let e = e.clone();
    let (tx, rx) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        super::com();
        tx.send(press_now(&e, t)).ok();
    });
    rx.recv_timeout(Duration::from_millis(1500)).unwrap_or(true)
}

fn press_now(e: &Element, t: UIA_CONTROLTYPE_ID) -> bool {
    unsafe {
        if let Ok(p) = e.0.GetCurrentPatternAs::<IUIAutomationInvokePattern>(UIA_InvokePatternId) {
            return p.Invoke().is_ok();
        }
        if t == UIA_CheckBoxControlTypeId
            && let Ok(p) = e.0.GetCurrentPatternAs::<IUIAutomationTogglePattern>(UIA_TogglePatternId)
        {
            return p.Toggle().is_ok();
        }
        if matches!(t, UIA_TabItemControlTypeId | UIA_RadioButtonControlTypeId)
            && let Ok(p) = e.0.GetCurrentPatternAs::<IUIAutomationSelectionItemPattern>(UIA_SelectionItemPatternId)
        {
            return p.Select().is_ok();
        }
    }
    false
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_kinds() {
        assert_eq!(kind(UIA_EditControlTypeId, true), "password field");
        assert_eq!(kind(UIA_HyperlinkControlTypeId, false), "link");
        assert!(is_row(UIA_TreeItemControlTypeId) && !is_row(UIA_ButtonControlTypeId));
    }

    /// Reads the real front window's controls (nothing is clicked): run with --ignored.
    #[test]
    #[ignore]
    fn lists_the_front_window() {
        let shot = capture::shot(1.0, &[]).unwrap();
        let t = std::time::Instant::now();
        let (text, elements) = list_controls(&shot, 1.0);
        eprintln!("listed {} controls in {} ms", elements.len(), t.elapsed().as_millis());
        assert!(text.starts_with("Front app: "));
    }
}
