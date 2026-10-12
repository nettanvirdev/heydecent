//! Types dictated text into whatever app has focus (port of `TextInserter`).
//!
//! Short text is typed as Unicode key events at the caret (Windows' stand-in for the Mac's
//! Accessibility "replace the selection"; UI Automation's ValuePattern can only replace a whole
//! field). Long or multi-line text goes through the clipboard + Ctrl+V, and the user's clipboard is
//! put back 0.4 s later unless something else wrote to it meanwhile. Never into a password field.
#![allow(unsafe_code)]

use std::time::{Duration, Instant};
use windows_sys::Win32::System::DataExchange as clip;
use windows_sys::Win32::System::Memory::{GMEM_MOVEABLE, GlobalAlloc, GlobalLock, GlobalSize, GlobalUnlock};
use windows_sys::Win32::UI::Input::KeyboardAndMouse::{
    GetAsyncKeyState, INPUT, INPUT_0, INPUT_KEYBOARD, KEYBDINPUT, KEYEVENTF_KEYUP, KEYEVENTF_UNICODE, SendInput, VK_CONTROL, VK_LWIN,
    VK_MENU, VK_RWIN, VK_SHIFT, VK_V,
};

/// From this many characters (or any line break) text is pasted instead of typed.
const PASTE_FROM: usize = 80;

/// Inserts `text` at the focused cursor. False if it couldn't (nothing focused accepts text, or it's
/// a password field). Blocks briefly; call off the UI thread.
pub fn insert(text: &str) -> bool {
    if text.is_empty() || focused_is_password() {
        return false;
    }
    wait_for_keys_up();
    if text.chars().count() >= PASTE_FROM || text.contains(['\n', '\r']) { paste(text) } else { type_text(text) }
}

/// Whether the focused element is a password field (UI Automation). Unknown counts as no.
fn focused_is_password() -> bool {
    use windows::Win32::System::Com::{CLSCTX_INPROC_SERVER, COINIT_MULTITHREADED, CoCreateInstance, CoInitializeEx};
    use windows::Win32::UI::Accessibility::{CUIAutomation, IUIAutomation};
    // SAFETY: COM is initialized for this thread (an already-initialized thread just reports so) before
    // the UI Automation object is created and queried.
    unsafe {
        let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
        let Ok(uia) = CoCreateInstance::<_, IUIAutomation>(&CUIAutomation, None, CLSCTX_INPROC_SERVER) else { return false };
        uia.GetFocusedElement().and_then(|e| e.CurrentIsPassword()).is_ok_and(|b| b.as_bool())
    }
}

/// Waits (a second at most) for the dictation keys to come all the way up, so a modifier still down
/// doesn't turn the typing into shortcuts.
fn wait_for_keys_up() {
    let until = Instant::now() + Duration::from_secs(1);
    // SAFETY: GetAsyncKeyState only reads key state.
    let down = || [VK_CONTROL, VK_LWIN, VK_RWIN, VK_MENU, VK_SHIFT].iter().any(|&k| unsafe { GetAsyncKeyState(i32::from(k)) } < 0);
    while down() && Instant::now() < until {
        std::thread::sleep(Duration::from_millis(15));
    }
}

fn key(vk: u16, scan: u16, flags: u32) -> INPUT {
    INPUT {
        r#type: INPUT_KEYBOARD,
        Anonymous: INPUT_0 { ki: KEYBDINPUT { wVk: vk, wScan: scan, dwFlags: flags, time: 0, dwExtraInfo: 0 } },
    }
}

fn send(inputs: &[INPUT]) -> bool {
    let size = i32::try_from(std::mem::size_of::<INPUT>()).unwrap_or(0);
    // SAFETY: a valid slice of fully initialized INPUT structs.
    let sent = unsafe { SendInput(u32::try_from(inputs.len()).unwrap_or(0), inputs.as_ptr(), size) };
    sent as usize == inputs.len()
}

/// Types `text` as Unicode key events, a few dozen characters at a time so slower apps keep up.
fn type_text(text: &str) -> bool {
    let units: Vec<u16> = text.encode_utf16().collect();
    for chunk in units.chunks(48) {
        let inputs: Vec<INPUT> =
            chunk.iter().flat_map(|&u| [key(0, u, KEYEVENTF_UNICODE), key(0, u, KEYEVENTF_UNICODE | KEYEVENTF_KEYUP)]).collect();
        if !send(&inputs) {
            return false;
        }
        std::thread::sleep(Duration::from_millis(8));
    }
    true
}

fn paste(text: &str) -> bool {
    let saved = snapshot();
    crate::platform::copy(text);
    // SAFETY: reads a counter.
    let ours = unsafe { clip::GetClipboardSequenceNumber() };
    let pasted = send(&[key(VK_CONTROL, 0, 0), key(VK_V, 0, 0), key(VK_V, 0, KEYEVENTF_KEYUP), key(VK_CONTROL, 0, KEYEVENTF_KEYUP)]);
    // give the app time to read the clipboard, then put the user's back (unless something else wrote to it)
    std::thread::spawn(move || {
        std::thread::sleep(Duration::from_millis(400));
        // SAFETY: reads a counter.
        if unsafe { clip::GetClipboardSequenceNumber() } == ours {
            restore(&saved);
        }
    });
    pasted
}

/// Formats that aren't plain memory (GDI handles, owner display, private GDI objects): not copied.
fn copyable(format: u32) -> bool {
    !matches!(format, 2 | 3 | 9 | 14 | 0x80 | 0x82 | 0x83 | 0x8E | 0x300..=0x3FF)
}

fn open_clipboard() -> bool {
    // another app may hold it for a moment
    for _ in 0..10 {
        // SAFETY: opening the clipboard without an owner window is allowed.
        if unsafe { clip::OpenClipboard(std::ptr::null_mut()) } != 0 {
            return true;
        }
        std::thread::sleep(Duration::from_millis(10));
    }
    false
}

/// Every memory-backed format on the clipboard, as bytes.
fn snapshot() -> Vec<(u32, Vec<u8>)> {
    let mut out = Vec::new();
    if !open_clipboard() {
        return out;
    }
    // SAFETY: the clipboard is open; each handle is locked only while its bytes are copied.
    unsafe {
        let mut format = clip::EnumClipboardFormats(0);
        while format != 0 {
            if copyable(format) {
                let handle = clip::GetClipboardData(format);
                if !handle.is_null() {
                    let size = GlobalSize(handle);
                    let data = GlobalLock(handle).cast::<u8>();
                    if !data.is_null() {
                        out.push((format, std::slice::from_raw_parts(data, size).to_vec()));
                        GlobalUnlock(handle);
                    }
                }
            }
            format = clip::EnumClipboardFormats(format);
        }
        clip::CloseClipboard();
    }
    out
}

fn restore(items: &[(u32, Vec<u8>)]) {
    if !open_clipboard() {
        return;
    }
    // SAFETY: the clipboard is open; each block is filled, unlocked, and handed to the system.
    unsafe {
        clip::EmptyClipboard();
        for (format, bytes) in items {
            let block = GlobalAlloc(GMEM_MOVEABLE, bytes.len().max(1));
            if block.is_null() {
                continue;
            }
            let dst = GlobalLock(block).cast::<u8>();
            if dst.is_null() {
                continue;
            }
            std::ptr::copy_nonoverlapping(bytes.as_ptr(), dst, bytes.len());
            GlobalUnlock(block);
            clip::SetClipboardData(*format, block);
        }
        clip::CloseClipboard();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn gdi_formats_are_skipped() {
        assert!(copyable(13)); // CF_UNICODETEXT
        assert!(copyable(8)); // CF_DIB
        assert!(copyable(0xC100)); // registered formats (HTML, RTF…)
        assert!(!copyable(2)); // CF_BITMAP
        assert!(!copyable(14)); // CF_ENHMETAFILE
        assert!(!copyable(0x350));
    }

    /// The real clipboard: `cargo test -- --ignored`. Leaves it as it found it.
    #[test]
    #[ignore = "uses the system clipboard"]
    fn clipboard_round_trips() {
        let before = snapshot();
        crate::platform::copy("heydecent clipboard test");
        let ours = snapshot();
        assert!(ours.iter().any(|(f, _)| *f == 13));
        restore(&before);
        assert_eq!(snapshot().iter().map(|(f, _)| *f).collect::<Vec<_>>(), before.iter().map(|(f, _)| *f).collect::<Vec<_>>());
    }
}
