//! The pointer and the keyboard, through SendInput: clicks and drags (the pointer goes back where it was),
//! the wheel, shortcuts, Unicode typing, and the media and volume keys. Points are physical screen pixels.

use std::thread::sleep;
use std::time::Duration;
use windows_sys::Win32::Foundation::POINT;
use windows_sys::Win32::UI::Input::KeyboardAndMouse::*;
use windows_sys::Win32::UI::WindowsAndMessaging::{
    GetCursorPos, GetSystemMetrics, SM_CXVIRTUALSCREEN, SM_CYVIRTUALSCREEN, SM_XVIRTUALSCREEN, SM_YVIRTUALSCREEN, SetCursorPos, WHEEL_DELTA,
};

fn ms(n: u64) {
    sleep(Duration::from_millis(n));
}

fn send(inputs: &[INPUT]) {
    unsafe { SendInput(inputs.len() as u32, inputs.as_ptr(), size_of::<INPUT>() as i32) };
}

fn mouse(dx: i32, dy: i32, data: i32, flags: MOUSE_EVENT_FLAGS) -> INPUT {
    INPUT {
        r#type: INPUT_MOUSE,
        Anonymous: INPUT_0 { mi: MOUSEINPUT { dx, dy, mouseData: data as _, dwFlags: flags, time: 0, dwExtraInfo: 0 } },
    }
}

fn key(vk: VIRTUAL_KEY, scan: u16, flags: KEYBD_EVENT_FLAGS) -> INPUT {
    INPUT { r#type: INPUT_KEYBOARD, Anonymous: INPUT_0 { ki: KEYBDINPUT { wVk: vk, wScan: scan, dwFlags: flags, time: 0, dwExtraInfo: 0 } } }
}

fn pointer() -> (i32, i32) {
    let mut p = POINT { x: 0, y: 0 };
    unsafe { GetCursorPos(&mut p) };
    (p.x, p.y)
}

/// Moves the pointer (absolute coordinates are 0…65535 across the whole virtual desktop).
fn move_to((x, y): (i32, i32), extra: MOUSE_EVENT_FLAGS) -> INPUT {
    let (left, top, w, h) = unsafe {
        (
            GetSystemMetrics(SM_XVIRTUALSCREEN),
            GetSystemMetrics(SM_YVIRTUALSCREEN),
            GetSystemMetrics(SM_CXVIRTUALSCREEN).max(2),
            GetSystemMetrics(SM_CYVIRTUALSCREEN).max(2),
        )
    };
    let nx = ((x - left) as i64 * 65535 / (w - 1) as i64) as i32;
    let ny = ((y - top) as i64 * 65535 / (h - 1) as i64) as i32;
    mouse(nx, ny, 0, MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK | extra)
}

/// A real click; the pointer goes back where it was.
pub fn click(at: (i32, i32), right: bool, count: u32) {
    let saved = pointer();
    let (down, up) = if right { (MOUSEEVENTF_RIGHTDOWN, MOUSEEVENTF_RIGHTUP) } else { (MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP) };
    send(&[move_to(at, 0)]);
    ms(30);
    for _ in 0..count.max(1) {
        send(&[mouse(0, 0, 0, down)]);
        ms(15);
        send(&[mouse(0, 0, 0, up)]);
        ms(40);
    }
    ms(30);
    unsafe { SetCursorPos(saved.0, saved.1) };
}

/// Press at one point, glide to another, let go; the pointer goes back where it was.
pub fn drag(from: (i32, i32), to: (i32, i32)) {
    let saved = pointer();
    send(&[move_to(from, 0)]);
    ms(40);
    send(&[mouse(0, 0, 0, MOUSEEVENTF_LEFTDOWN)]);
    // Hold a moment so the app treats it as a drag, then move in small steps (apps miss one big jump).
    ms(120);
    let (ax, ay, bx, by) = (f64::from(from.0), f64::from(from.1), f64::from(to.0), f64::from(to.1));
    let steps = (((bx - ax).hypot(by - ay) / 12.0) as u32).max(12);
    for i in 1..=steps {
        let t = f64::from(i) / f64::from(steps);
        let eased = if t < 0.5 { 2.0 * t * t } else { 1.0 - (-2.0 * t + 2.0).powi(2) / 2.0 };
        send(&[move_to(((ax + (bx - ax) * eased) as i32, (ay + (by - ay) * eased) as i32), 0)]);
        ms(12);
    }
    ms(120);
    send(&[mouse(0, 0, 0, MOUSEEVENTF_LEFTUP)]);
    ms(60);
    unsafe { SetCursorPos(saved.0, saved.1) };
}

/// Scrolls `notches` wheel clicks (about three lines each) at a point, or wherever the pointer is.
pub fn scroll(direction: &str, notches: u32, at: Option<(i32, i32)>) {
    let saved = pointer();
    if let Some(p) = at {
        unsafe { SetCursorPos(p.0, p.1) };
        ms(30);
    }
    let total = (notches * WHEEL_DELTA) as i32;
    let (delta, flags) = match direction {
        "up" => (total, MOUSEEVENTF_WHEEL),
        "left" => (-total, MOUSEEVENTF_HWHEEL),
        "right" => (total, MOUSEEVENTF_HWHEEL),
        _ => (-total, MOUSEEVENTF_WHEEL),
    };
    // A few smaller ticks scroll more smoothly (and more reliably) than one big one.
    for i in 0..3 {
        let part = delta / 3 + if i == 2 { delta % 3 } else { 0 };
        send(&[mouse(0, 0, part, flags)]);
        ms(20);
    }
    if at.is_some() {
        ms(30);
        unsafe { SetCursorPos(saved.0, saved.1) };
    }
}

/// A key and its modifiers, from "ctrl+shift+t".
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct KeyCombo {
    pub vk: VIRTUAL_KEY,
    pub ctrl: bool,
    pub alt: bool,
    pub shift: bool,
    pub win: bool,
}

impl KeyCombo {
    pub fn parse(spec: &str) -> Option<Self> {
        let spec = spec.to_lowercase().replace(' ', "");
        // "ctrl++" is ctrl and the plus key.
        let (mods, last) = match spec.strip_suffix("++") {
            Some(m) => (m, "+"),
            None => spec.rsplit_once('+').map_or(("", spec.as_str()), |(m, k)| (m, k)),
        };
        let mut c = Self { vk: 0, ctrl: false, alt: false, shift: false, win: false };
        for m in mods.split('+').filter(|m| !m.is_empty()) {
            match m {
                // The brain may slip into Mac words: the Mac's command key is Ctrl here.
                "ctrl" | "control" | "cmd" | "command" | "⌘" | "⌃" => c.ctrl = true,
                "alt" | "opt" | "option" | "⌥" => c.alt = true,
                "shift" | "⇧" => c.shift = true,
                "win" | "windows" | "super" | "meta" => c.win = true,
                _ => return None,
            }
        }
        let (vk, shifted) = vk_for(last)?;
        c.vk = vk;
        c.shift |= shifted;
        Some(c)
    }

    /// Shortcuts that usually send, delete for good, quit or lock.
    pub fn is_risky(&self) -> bool {
        (self.ctrl && self.vk == VK_RETURN)
            || (self.shift && self.vk == VK_DELETE)
            || (self.alt && self.vk == VK_F4)
            || (self.ctrl && self.vk == u16::from(b'Q'))
            || (self.win && self.vk == u16::from(b'L'))
    }
}

/// A key name's virtual key, and whether it needs Shift on this keyboard layout ("?" does on US).
fn vk_for(name: &str) -> Option<(VIRTUAL_KEY, bool)> {
    let named = match name {
        "return" | "enter" => VK_RETURN,
        "tab" => VK_TAB,
        "space" => VK_SPACE,
        "esc" | "escape" => VK_ESCAPE,
        "backspace" => VK_BACK,
        "delete" | "del" | "forwarddelete" => VK_DELETE,
        "insert" | "ins" => VK_INSERT,
        "up" => VK_UP,
        "down" => VK_DOWN,
        "left" => VK_LEFT,
        "right" => VK_RIGHT,
        "home" => VK_HOME,
        "end" => VK_END,
        "pageup" | "pgup" => VK_PRIOR,
        "pagedown" | "pgdn" => VK_NEXT,
        "printscreen" | "prtsc" => VK_SNAPSHOT,
        "menu" | "apps" | "contextmenu" => VK_APPS,
        _ => 0,
    };
    if named != 0 {
        return Some((named, false));
    }
    if let Some(n) = name.strip_prefix('f').and_then(|n| n.parse::<u16>().ok())
        && (1..=24).contains(&n)
    {
        return Some((VK_F1 + n - 1, false));
    }
    let mut chars = name.chars();
    let (Some(ch), None) = (chars.next(), chars.next()) else { return None };
    if ch.is_ascii_alphanumeric() {
        return Some((u16::from(ch.to_ascii_uppercase() as u8), false));
    }
    // Punctuation by this keyboard layout.
    let scan = unsafe { VkKeyScanW(ch as u16) };
    if scan == -1 {
        return None;
    }
    let shift = (scan as u16 >> 8) & 1 != 0;
    Some((scan as u16 & 0xFF, shift))
}

fn extended(vk: VIRTUAL_KEY) -> bool {
    matches!(
        vk,
        VK_UP | VK_DOWN | VK_LEFT | VK_RIGHT | VK_HOME | VK_END | VK_PRIOR | VK_NEXT | VK_INSERT | VK_DELETE | VK_APPS | VK_SNAPSHOT
            | VK_RWIN | VK_LWIN | VK_RCONTROL | VK_RMENU | VK_DIVIDE | VK_NUMLOCK
            | VK_MEDIA_PLAY_PAUSE | VK_MEDIA_NEXT_TRACK | VK_MEDIA_PREV_TRACK | VK_VOLUME_UP | VK_VOLUME_DOWN | VK_VOLUME_MUTE
    )
}

fn key_event(vk: VIRTUAL_KEY, up: bool) -> INPUT {
    let scan = unsafe { MapVirtualKeyW(u32::from(vk), MAPVK_VK_TO_VSC) } as u16;
    let mut flags = if up { KEYEVENTF_KEYUP } else { 0 };
    if extended(vk) {
        flags |= KEYEVENTF_EXTENDEDKEY;
    }
    key(vk, scan, flags)
}

/// Presses a shortcut once.
pub fn press(c: KeyCombo) {
    let mods: Vec<VIRTUAL_KEY> =
        [(c.ctrl, VK_CONTROL), (c.alt, VK_MENU), (c.shift, VK_SHIFT), (c.win, VK_LWIN)].into_iter().filter(|m| m.0).map(|m| m.1).collect();
    let mut inputs: Vec<INPUT> = mods.iter().map(|&m| key_event(m, false)).collect();
    inputs.push(key_event(c.vk, false));
    inputs.push(key_event(c.vk, true));
    inputs.extend(mods.iter().rev().map(|&m| key_event(m, true)));
    send(&inputs);
}

/// One media or volume key, as if pressed on the keyboard (it controls whatever is playing).
pub fn media_key(vk: VIRTUAL_KEY) {
    send(&[key_event(vk, false), key_event(vk, true)]);
}

/// Types text as Unicode keystrokes (the clipboard is left alone). Enter and Tab go as real keys.
pub fn type_text(text: &str) {
    let mut batch: Vec<INPUT> = Vec::new();
    let flush = |batch: &mut Vec<INPUT>| {
        if !batch.is_empty() {
            send(batch);
            batch.clear();
            ms(12);
        }
    };
    for ch in text.chars() {
        match ch {
            '\r' => continue,
            '\n' | '\t' => {
                let vk = if ch == '\n' { VK_RETURN } else { VK_TAB };
                batch.push(key_event(vk, false));
                batch.push(key_event(vk, true));
            }
            _ => {
                let mut units = [0u16; 2];
                for &unit in ch.encode_utf16(&mut units).iter() {
                    batch.push(key(0, unit, KEYEVENTF_UNICODE));
                    batch.push(key(0, unit, KEYEVENTF_UNICODE | KEYEVENTF_KEYUP));
                }
            }
        }
        // 12 characters at a time, like the Mac.
        if batch.len() >= 24 {
            flush(&mut batch);
        }
    }
    flush(&mut batch);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shortcuts() {
        let new_tab = KeyCombo::parse("ctrl+shift+t").unwrap();
        assert!(new_tab.ctrl && new_tab.shift && !new_tab.alt && new_tab.vk == u16::from(b'T'));
        assert!(["esc", "Down", "f5", "ctrl+,", "alt+left", "win+d", "ctrl+Page Down", "f12"].iter().all(|k| KeyCombo::parse(k).is_some()));
        assert_eq!(KeyCombo::parse("cmd+n"), KeyCombo::parse("ctrl+n"), "Mac words work");
        assert!(KeyCombo::parse("ctrl+banana").is_none() && KeyCombo::parse("hyper+n").is_none() && KeyCombo::parse("").is_none());
        assert!(KeyCombo::parse("ctrl++").is_some_and(|c| c.ctrl && c.vk != 0));
        let risky = ["ctrl+enter", "shift+delete", "alt+f4", "ctrl+q", "win+l"];
        assert!(risky.iter().all(|k| KeyCombo::parse(k).unwrap().is_risky()), "send, delete for good, quit, lock");
        let everyday = ["ctrl+n", "ctrl+l", "enter", "ctrl+w", "delete", "alt+tab"];
        assert!(everyday.iter().all(|k| !KeyCombo::parse(k).unwrap().is_risky()));
    }
}
