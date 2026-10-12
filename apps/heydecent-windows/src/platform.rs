//! What Slint can't do itself, done with Win32 (09-windows-port-guide.md § 2–7): click-through,
//! focus, staying on top, hiding from captures, full-screen detection, the keyboard hook, the taskbar
//! button, the clipboard, Start with Windows, opening Settings pages, and one copy at a time.
#![allow(unsafe_code)]

use std::sync::OnceLock;
use windows_sys::Win32::Foundation::{HWND, LPARAM, LRESULT, POINT, RECT, WPARAM};
use windows_sys::Win32::Graphics::Gdi::{GetMonitorInfoW, MONITOR_DEFAULTTOPRIMARY, MONITORINFO, MonitorFromPoint, MonitorFromWindow};
use windows_sys::Win32::UI::WindowsAndMessaging as wm;

pub type Hwnd = HWND;

/// The native handle behind a Slint window (once it exists).
pub fn hwnd(window: &slint::Window) -> Option<HWND> {
    use slint::winit_030::WinitWindowAccessor;
    use slint::winit_030::winit::raw_window_handle::{HasWindowHandle, RawWindowHandle};
    window
        .with_winit_window(|w| match w.window_handle().ok()?.as_raw() {
            RawWindowHandle::Win32(h) => Some(h.hwnd.get() as HWND),
            _ => None,
        })
        .flatten()
}

fn ex_style(hwnd: HWND) -> u32 {
    // SAFETY: reading a window long of a live window.
    unsafe { wm::GetWindowLongPtrW(hwnd, wm::GWL_EXSTYLE) as u32 }
}

fn set_ex_style(hwnd: HWND, add: u32, remove: u32) {
    let old = ex_style(hwnd);
    let new = (old | add) & !remove;
    if new != old {
        // SAFETY: writing the extended style of a live window; the frame is refreshed after.
        unsafe {
            wm::SetWindowLongPtrW(hwnd, wm::GWL_EXSTYLE, new as isize);
            wm::SetWindowPos(hwnd, std::ptr::null_mut(), 0, 0, 0, 0,
                wm::SWP_NOMOVE | wm::SWP_NOSIZE | wm::SWP_NOZORDER | wm::SWP_NOACTIVATE | wm::SWP_FRAMECHANGED);
        }
    }
}

/// A tool window (no taskbar button, no Alt-Tab) that never takes focus when clicked, layered so clicks
/// can pass through it. Layered windows draw nothing until told how opaque they are: fully, the pixels
/// themselves say what's see-through.
pub fn make_overlay(hwnd: HWND) {
    set_ex_style(hwnd, wm::WS_EX_TOOLWINDOW | wm::WS_EX_NOACTIVATE | wm::WS_EX_LAYERED, wm::WS_EX_APPWINDOW);
    // SAFETY: a live layered window; only sets its constant opacity.
    unsafe { wm::SetLayeredWindowAttributes(hwnd, 0, 255, wm::LWA_ALPHA) };
}

/// Whether `make_overlay` is (still) in effect.
pub fn is_overlay(hwnd: HWND) -> bool {
    ex_style(hwnd) & wm::WS_EX_LAYERED != 0
}

/// Lets clicks fall through to whatever is underneath (`true`) or takes them (`false`).
pub fn set_click_through(hwnd: HWND, through: bool) {
    if through {
        set_ex_style(hwnd, wm::WS_EX_TRANSPARENT, 0);
    } else {
        set_ex_style(hwnd, 0, wm::WS_EX_TRANSPARENT);
    }
}

/// Whether clicking the window may make it the active one (Home and text mode need the keyboard).
pub fn set_activatable(hwnd: HWND, activatable: bool) {
    if activatable {
        set_ex_style(hwnd, 0, wm::WS_EX_NOACTIVATE);
    } else {
        set_ex_style(hwnd, wm::WS_EX_NOACTIVATE, 0);
    }
}

/// Brings the window to the foreground with the keyboard, even when another app has it (a hotkey from
/// the hook isn't "our" input, so Windows would refuse a plain SetForegroundWindow).
pub fn take_focus(hwnd: HWND) {
    use windows_sys::Win32::System::Threading::{AttachThreadInput, GetCurrentThreadId};
    // SAFETY: plain Win32 calls on live windows; the thread input is detached again right after.
    unsafe {
        let fg = wm::GetForegroundWindow();
        let fg_thread = wm::GetWindowThreadProcessId(fg, std::ptr::null_mut());
        let me = GetCurrentThreadId();
        let attached = fg_thread != 0 && fg_thread != me && AttachThreadInput(fg_thread, me, 1) != 0;
        wm::BringWindowToTop(hwnd);
        wm::SetForegroundWindow(hwnd);
        windows_sys::Win32::UI::Input::KeyboardAndMouse::SetFocus(hwnd);
        if attached {
            AttachThreadInput(fg_thread, me, 0);
        }
    }
}

/// Re-asserts always-on-top (the taskbar and other topmost apps compete for it).
pub fn keep_on_top(hwnd: HWND) {
    // SAFETY: z-order change of a live window, without moving or activating it.
    unsafe {
        wm::SetWindowPos(hwnd, wm::HWND_TOPMOST, 0, 0, 0, 0, wm::SWP_NOMOVE | wm::SWP_NOSIZE | wm::SWP_NOACTIVATE);
    }
}

/// "Show in screen recordings": off keeps the window out of every capture (Windows 10 2004+).
pub fn set_capturable(hwnd: HWND, capturable: bool) {
    let affinity = if capturable { wm::WDA_NONE } else { wm::WDA_EXCLUDEFROMCAPTURE };
    // SAFETY: a live top-level window of this process.
    unsafe { wm::SetWindowDisplayAffinity(hwnd, affinity) };
}

/// The primary display's refresh rate in Hz (60 when Windows won't say).
pub fn refresh_rate() -> u32 {
    use windows_sys::Win32::Graphics::Gdi::{DEVMODEW, ENUM_CURRENT_SETTINGS, EnumDisplaySettingsW};
    // SAFETY: DEVMODEW is plain data; dmSize tells Windows how much of it to fill.
    let mut mode: DEVMODEW = unsafe { std::mem::zeroed() };
    mode.dmSize = size_of::<DEVMODEW>() as u16;
    // SAFETY: fills the DEVMODEW above for the primary display.
    let ok = unsafe { EnumDisplaySettingsW(std::ptr::null(), ENUM_CURRENT_SETTINGS, &raw mut mode) } != 0;
    if ok && mode.dmDisplayFrequency > 1 { mode.dmDisplayFrequency.clamp(30, 360) } else { 60 }
}

/// 1 ms timer resolution for this process, so the frame timer fires on time instead of on
/// Windows' default 15.6 ms ticks (which made the frames uneven).
pub fn precise_timers() {
    // SAFETY: a process-wide setting with no pointers involved; Windows undoes it on exit.
    unsafe { windows_sys::Win32::Media::timeBeginPeriod(1) };
}

/// Where the pointer is, in physical pixels.
pub fn cursor() -> (i32, i32) {
    let mut p = POINT { x: 0, y: 0 };
    // SAFETY: writes into the POINT that lives here.
    unsafe { wm::GetCursorPos(&raw mut p) };
    (p.x, p.y)
}

/// Whether a mouse button is down right now, anywhere.
pub fn mouse_down() -> bool {
    use windows_sys::Win32::UI::Input::KeyboardAndMouse::{GetAsyncKeyState, VK_LBUTTON, VK_RBUTTON};
    // SAFETY: reads the input state.
    unsafe { (GetAsyncKeyState(i32::from(VK_LBUTTON)) as u16 & 0x8000 != 0) || (GetAsyncKeyState(i32::from(VK_RBUTTON)) as u16 & 0x8000 != 0) }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Monitor {
    pub rect: (i32, i32, i32, i32), // physical: left, top, right, bottom
    pub work: (i32, i32, i32, i32),
}

/// The primary monitor and its work area (without the taskbar), in physical pixels.
pub fn primary_monitor() -> Monitor {
    let mut info = MONITORINFO { cbSize: size_of::<MONITORINFO>() as u32, ..unsafe { std::mem::zeroed() } };
    // SAFETY: MonitorFromPoint always returns a monitor with this flag; info is ours and sized.
    unsafe {
        let m = MonitorFromPoint(POINT { x: 0, y: 0 }, MONITOR_DEFAULTTOPRIMARY);
        GetMonitorInfoW(m, &raw mut info);
    }
    let r = |r: RECT| (r.left, r.top, r.right, r.bottom);
    Monitor { rect: r(info.rcMonitor), work: r(info.rcWork) }
}

/// A full-screen app, game or presentation is in front (so HeyDecent should step aside).
pub fn fullscreen_app_in_front(ours: &[HWND]) -> bool {
    use windows_sys::Win32::UI::Shell::{QUNS_BUSY, QUNS_PRESENTATION_MODE, QUNS_RUNNING_D3D_FULL_SCREEN, SHQueryUserNotificationState};
    let mut state = 0;
    // SAFETY: writes the state into `state`.
    if unsafe { SHQueryUserNotificationState(&raw mut state) } == 0
        && matches!(state, QUNS_BUSY | QUNS_RUNNING_D3D_FULL_SCREEN | QUNS_PRESENTATION_MODE)
    {
        return true;
    }
    // SAFETY: plain queries about the foreground window.
    unsafe {
        let fg = wm::GetForegroundWindow();
        if fg.is_null() || ours.contains(&fg) {
            return false;
        }
        let mut class = [0u16; 64];
        let n = wm::GetClassNameW(fg, class.as_mut_ptr(), 64);
        let class = String::from_utf16_lossy(&class[..n.max(0) as usize]);
        if matches!(class.as_str(), "Progman" | "WorkerW" | "Shell_TrayWnd") {
            return false;
        }
        let mut r = RECT { left: 0, top: 0, right: 0, bottom: 0 };
        wm::GetWindowRect(fg, &raw mut r);
        let mut info = MONITORINFO { cbSize: size_of::<MONITORINFO>() as u32, ..std::mem::zeroed() };
        GetMonitorInfoW(MonitorFromWindow(fg, MONITOR_DEFAULTTOPRIMARY), &raw mut info);
        let m = info.rcMonitor;
        let style = wm::GetWindowLongPtrW(fg, wm::GWL_STYLE) as u32;
        r.left <= m.left && r.top <= m.top && r.right >= m.right && r.bottom >= m.bottom && style & wm::WS_CAPTION != wm::WS_CAPTION
    }
}

fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain(Some(0)).collect()
}

/// Opens a URL, a file or a Settings page (`ms-settings:…`).
pub fn open(target: &str) {
    let (verb, target) = (wide("open"), wide(target));
    // SAFETY: NUL-terminated strings that outlive the call.
    unsafe {
        windows_sys::Win32::UI::Shell::ShellExecuteW(std::ptr::null_mut(), verb.as_ptr(), target.as_ptr(), std::ptr::null(), std::ptr::null(), wm::SW_SHOWNORMAL);
    }
}

/// Puts text on the clipboard.
pub fn copy(text: &str) {
    use windows_sys::Win32::System::DataExchange::{CloseClipboard, EmptyClipboard, OpenClipboard, SetClipboardData};
    use windows_sys::Win32::System::Memory::{GMEM_MOVEABLE, GlobalAlloc, GlobalLock, GlobalUnlock};
    const CF_UNICODETEXT: u32 = 13;
    let data = wide(text);
    // SAFETY: the clipboard is opened, filled with a moveable global block the system then owns, closed.
    unsafe {
        if OpenClipboard(std::ptr::null_mut()) == 0 {
            return;
        }
        EmptyClipboard();
        let bytes = data.len() * 2;
        let block = GlobalAlloc(GMEM_MOVEABLE, bytes);
        if !block.is_null() {
            let dst = GlobalLock(block).cast::<u16>();
            if !dst.is_null() {
                std::ptr::copy_nonoverlapping(data.as_ptr(), dst, data.len());
                GlobalUnlock(block);
                SetClipboardData(CF_UNICODETEXT, block);
            }
        }
        CloseClipboard();
    }
}

const RUN_KEY: &str = r"Software\Microsoft\Windows\CurrentVersion\Run";

/// Starts HeyDecent quietly when the user signs in (HKCU\…\Run), or stops doing so.
pub fn set_start_with_windows(on: bool) {
    use windows_sys::Win32::System::Registry::{HKEY_CURRENT_USER, REG_SZ, RegDeleteKeyValueW, RegSetKeyValueW};
    let (key, name) = (wide(RUN_KEY), wide("HeyDecent"));
    // SAFETY: NUL-terminated strings that outlive the calls; the value is a REG_SZ with its NUL.
    unsafe {
        if on {
            let Ok(exe) = std::env::current_exe() else { return };
            let value = wide(&format!("\"{}\" --at-login", exe.display()));
            RegSetKeyValueW(HKEY_CURRENT_USER, key.as_ptr(), name.as_ptr(), REG_SZ, value.as_ptr().cast(), (value.len() * 2) as u32);
        } else {
            RegDeleteKeyValueW(HKEY_CURRENT_USER, key.as_ptr(), name.as_ptr());
        }
    }
}

/// Whether HeyDecent starts when the user signs in.
pub fn starts_with_windows() -> bool {
    use windows_sys::Win32::System::Registry::{HKEY_CURRENT_USER, RRF_RT_REG_SZ, RegGetValueW};
    let (key, name) = (wide(RUN_KEY), wide("HeyDecent"));
    // SAFETY: NUL-terminated strings; no buffer, only whether the value exists.
    unsafe { RegGetValueW(HKEY_CURRENT_USER, key.as_ptr(), name.as_ptr(), RRF_RT_REG_SZ, std::ptr::null_mut(), std::ptr::null_mut(), std::ptr::null_mut()) == 0 }
}

/// Shows a file or folder selected in File Explorer.
pub fn reveal(path: &std::path::Path) {
    std::process::Command::new("explorer").arg(format!("/select,{}", path.display())).spawn().ok();
}

// ── keyboard hook ────────────────────────────────────────────────────────────

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Key {
    Ctrl,
    Alt,
    Shift,
    Win,
    /// Stops Decent while it acts on the PC.
    Esc,
    Other,
}

static KEYS: OnceLock<Box<dyn Fn(Key, bool) + Send + Sync>> = OnceLock::new();

/// Taps an unassigned key (0xE8) so releasing Win after a Ctrl + Win chord doesn't open the Start menu
/// (the trick PowerToys and AutoHotkey use).
pub fn mask_start_menu() {
    use windows_sys::Win32::UI::Input::KeyboardAndMouse::{INPUT, INPUT_0, INPUT_KEYBOARD, KEYBDINPUT, KEYEVENTF_KEYUP, SendInput};
    let key = |flags| INPUT { r#type: INPUT_KEYBOARD, Anonymous: INPUT_0 { ki: KEYBDINPUT { wVk: 0xE8, wScan: 0, dwFlags: flags, time: 0, dwExtraInfo: 0 } } };
    let inputs = [key(0), key(KEYEVENTF_KEYUP)];
    // SAFETY: two plain keyboard inputs, sized as SendInput expects.
    unsafe { SendInput(inputs.len() as u32, inputs.as_ptr(), std::mem::size_of::<INPUT>() as i32) };
}

/// While HeyDecent presses keys itself (PC control), those presses aren't the user's.
pub static IGNORE_INJECTED: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

unsafe extern "system" fn keyboard_proc(code: i32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    if code >= 0 && let Some(send) = KEYS.get() {
        // SAFETY: for WH_KEYBOARD_LL, lparam points at a KBDLLHOOKSTRUCT for the duration of the call.
        let info = unsafe { &*(lparam as *const wm::KBDLLHOOKSTRUCT) };
        let down = matches!(wparam as u32, wm::WM_KEYDOWN | wm::WM_SYSKEYDOWN);
        let key = match info.vkCode {
            0x11 | 0xA2 | 0xA3 => Key::Ctrl,
            0x12 | 0xA4 => Key::Alt,
            0xA5 => Key::Other, // Right Alt is AltGr on many layouts: never part of the chord
            0x10 | 0xA0 | 0xA1 => Key::Shift,
            0x5B | 0x5C => Key::Win,
            0x1B => Key::Esc,
            _ => Key::Other,
        };
        let injected = info.flags & wm::LLKHF_INJECTED != 0;
        if !(injected && IGNORE_INJECTED.load(std::sync::atomic::Ordering::Relaxed)) {
            send(key, down);
        }
    }
    // never swallow a key
    // SAFETY: passes the event on unchanged.
    unsafe { wm::CallNextHookEx(std::ptr::null_mut(), code, wparam, lparam) }
}

/// Watches every key press system-wide on a thread of its own (no permission needed on Windows).
/// `on_key` runs on that thread: keep it tiny and hand off to the UI thread.
pub fn hook_keyboard(on_key: impl Fn(Key, bool) + Send + Sync + 'static) {
    if KEYS.set(Box::new(on_key)).is_err() {
        return;
    }
    std::thread::spawn(|| {
        // SAFETY: a low-level hook needs a message loop on its thread, which follows.
        unsafe {
            let module = windows_sys::Win32::System::LibraryLoader::GetModuleHandleW(std::ptr::null());
            if wm::SetWindowsHookExW(wm::WH_KEYBOARD_LL, Some(keyboard_proc), module, 0).is_null() {
                eprintln!("heydecent: no keyboard hook, shortcuts won't work");
                return;
            }
            let mut msg = std::mem::zeroed::<wm::MSG>();
            while wm::GetMessageW(&raw mut msg, std::ptr::null_mut(), 0, 0) > 0 {
                wm::TranslateMessage(&raw const msg);
                wm::DispatchMessageW(&raw const msg);
            }
        }
    });
}

// ── taskbar button ("Show in taskbar") ───────────────────────────────────────

static TASKBAR: OnceLock<Box<dyn Fn(bool) + Send + Sync>> = OnceLock::new();
static mut STUB: HWND = std::ptr::null_mut();

unsafe extern "system" fn stub_proc(hwnd: HWND, msg: u32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    const SC_RESTORE: usize = 0xF120;
    match msg {
        // a click on the taskbar button restores the (minimised) stub: open Home instead
        wm::WM_SYSCOMMAND if wparam & 0xFFF0 == SC_RESTORE => {
            if let Some(f) = TASKBAR.get() {
                f(false);
            }
            0
        }
        wm::WM_CLOSE => {
            if let Some(f) = TASKBAR.get() {
                f(true);
            }
            0
        }
        // SAFETY: default handling for everything else.
        _ => unsafe { wm::DefWindowProcW(hwnd, msg, wparam, lparam) },
    }
}

/// Makes the taskbar button: a minimised, off-screen window whose button opens Home (`on(false)`) or,
/// from its Close menu item, quits (`on(true)`). Call once, on the UI thread.
pub fn create_taskbar_button(on: impl Fn(bool) + Send + Sync + 'static) {
    if TASKBAR.set(Box::new(on)).is_err() {
        return;
    }
    let class = wide("HeyDecentTaskbar");
    let title = wide("HeyDecent");
    // SAFETY: registers a class whose strings outlive the calls and creates one window on this thread
    // (the UI thread's message loop dispatches its messages).
    unsafe {
        let module = windows_sys::Win32::System::LibraryLoader::GetModuleHandleW(std::ptr::null());
        let icon = wm::LoadIconW(module, 1 as _);
        let wc = wm::WNDCLASSW {
            lpfnWndProc: Some(stub_proc),
            hInstance: module,
            hIcon: icon,
            lpszClassName: class.as_ptr(),
            ..std::mem::zeroed()
        };
        wm::RegisterClassW(&raw const wc);
        let hwnd = wm::CreateWindowExW(wm::WS_EX_APPWINDOW, class.as_ptr(), title.as_ptr(), wm::WS_OVERLAPPEDWINDOW,
            -32000, -32000, 1, 1, std::ptr::null_mut(), std::ptr::null_mut(), module, std::ptr::null());
        if !icon.is_null() {
            wm::SendMessageW(hwnd, wm::WM_SETICON, wm::ICON_BIG as usize, icon as isize);
            wm::SendMessageW(hwnd, wm::WM_SETICON, wm::ICON_SMALL as usize, icon as isize);
        }
        STUB = hwnd;
    }
}

pub fn show_taskbar_button(show: bool) {
    // SAFETY: STUB is only written once, on the UI thread, before this is called.
    unsafe {
        let hwnd = STUB;
        if !hwnd.is_null() {
            wm::ShowWindow(hwnd, if show { wm::SW_SHOWMINNOACTIVE } else { wm::SW_HIDE });
        }
    }
}

// ── one copy at a time ───────────────────────────────────────────────────────

/// Whether this is the only HeyDecent running (held until the process ends).
pub fn claim_single_instance() -> bool {
    use windows_sys::Win32::Foundation::{ERROR_ALREADY_EXISTS, GetLastError};
    use windows_sys::Win32::System::Threading::CreateMutexW;
    let name = wide("Local\\HeyDecent.SingleInstance");
    // SAFETY: the mutex handle is kept open on purpose until the process exits.
    unsafe {
        let m = CreateMutexW(std::ptr::null(), 0, name.as_ptr());
        m.is_null() || GetLastError() != ERROR_ALREADY_EXISTS
    }
}

const WAKE: &str = "Local\\HeyDecent.Wake";

/// Asks the running copy to open Home.
pub fn wake_running_copy() {
    use windows_sys::Win32::Foundation::CloseHandle;
    use windows_sys::Win32::System::Threading::{CreateEventW, SetEvent};
    let name = wide(WAKE);
    // SAFETY: an event handle opened, set and closed.
    unsafe {
        wm::AllowSetForegroundWindow(wm::ASFW_ANY);
        let e = CreateEventW(std::ptr::null(), 0, 0, name.as_ptr());
        if !e.is_null() {
            SetEvent(e);
            CloseHandle(e);
        }
    }
}

/// Calls `woken` (on a background thread) each time another launch asks.
pub fn on_wake(woken: impl Fn() + Send + 'static) {
    use windows_sys::Win32::Foundation::WAIT_OBJECT_0;
    use windows_sys::Win32::System::Threading::{CreateEventW, INFINITE, WaitForSingleObject};
    std::thread::spawn(move || {
        let name = wide(WAKE);
        // SAFETY: an auto-reset event this thread keeps open for good.
        let e = unsafe { CreateEventW(std::ptr::null(), 0, 0, name.as_ptr()) };
        if e.is_null() {
            return;
        }
        // SAFETY: waits on a live handle.
        while unsafe { WaitForSingleObject(e, INFINITE) } == WAIT_OBJECT_0 {
            woken();
        }
    });
}
