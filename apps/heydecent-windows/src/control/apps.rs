//! Apps and windows: which app is in front, what's running (apps with a window) and installed (the Start
//! menu's apps folder: desktop and Store apps alike), finding one by name, bringing it forward or starting it.

use super::wide;
use std::ptr::null_mut;
use std::sync::Mutex;
use std::time::{Duration, Instant};
use windows_sys::Win32::Foundation::{CloseHandle, HWND, LPARAM};
use windows_sys::Win32::Graphics::Dwm::{DWMWA_CLOAKED, DwmGetWindowAttribute};
use windows_sys::Win32::Storage::FileSystem::{GetFileVersionInfoSizeW, GetFileVersionInfoW, VerQueryValueW};
use windows_sys::Win32::System::Threading::{
    AttachThreadInput, GetCurrentProcessId, GetCurrentThreadId, OpenProcess, PROCESS_NAME_WIN32, PROCESS_QUERY_LIMITED_INFORMATION,
    QueryFullProcessImageNameW,
};
use windows_sys::Win32::UI::Shell::ShellExecuteW;
use windows_sys::Win32::UI::WindowsAndMessaging::{
    BringWindowToTop, EnumWindows, GW_OWNER, GWL_EXSTYLE, GetForegroundWindow, GetWindow, GetWindowLongW, GetWindowTextLengthW,
    GetWindowTextW, GetWindowThreadProcessId, IsIconic, IsWindowVisible, SW_RESTORE, SW_SHOWNORMAL, SetForegroundWindow, ShowWindow,
    WS_EX_TOOLWINDOW,
};

fn title(hwnd: HWND) -> String {
    unsafe {
        let len = GetWindowTextLengthW(hwnd);
        if len <= 0 {
            return String::new();
        }
        let mut buf = vec![0u16; len as usize + 1];
        let n = GetWindowTextW(hwnd, buf.as_mut_ptr(), buf.len() as i32);
        String::from_utf16_lossy(&buf[..n.max(0) as usize])
    }
}

fn pid(hwnd: HWND) -> u32 {
    let mut pid = 0;
    unsafe { GetWindowThreadProcessId(hwnd, &mut pid) };
    pid
}

fn exe_path(pid: u32) -> Option<String> {
    unsafe {
        let process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
        if process.is_null() {
            return None;
        }
        let mut buf = vec![0u16; 1024];
        let mut len = buf.len() as u32;
        let ok = QueryFullProcessImageNameW(process, PROCESS_NAME_WIN32, buf.as_mut_ptr(), &mut len) != 0;
        CloseHandle(process);
        ok.then(|| String::from_utf16_lossy(&buf[..len as usize]))
    }
}

/// An executable's friendly name (its version info's FileDescription: msedge.exe → "Microsoft Edge"), or
/// its file name.
pub fn describe(exe: &str) -> String {
    let stem = std::path::Path::new(exe).file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
    file_description(exe).filter(|d| !d.is_empty()).unwrap_or(stem)
}

fn file_description(exe: &str) -> Option<String> {
    let path = wide(exe);
    unsafe {
        let size = GetFileVersionInfoSizeW(path.as_ptr(), null_mut());
        if size == 0 {
            return None;
        }
        let mut data = vec![0u8; size as usize];
        if GetFileVersionInfoW(path.as_ptr(), 0, size, data.as_mut_ptr().cast()) == 0 {
            return None;
        }
        let query = |key: &str| -> Option<(*const u16, u32)> {
            let mut ptr = null_mut();
            let mut len = 0u32;
            (VerQueryValueW(data.as_ptr().cast(), wide(key).as_ptr(), &mut ptr, &mut len) != 0 && !ptr.is_null()).then_some((ptr.cast(), len))
        };
        let mut languages = vec!["040904b0".to_owned()];
        if let Some((ptr, len)) = query("\\VarFileInfo\\Translation")
            && len >= 4
        {
            languages.insert(0, format!("{:04x}{:04x}", *ptr, *ptr.add(1)));
        }
        for language in languages {
            if let Some((ptr, len)) = query(&format!("\\StringFileInfo\\{language}\\FileDescription")) {
                let text = String::from_utf16_lossy(std::slice::from_raw_parts(ptr, len as usize));
                return Some(text.trim_end_matches('\0').trim().to_owned());
            }
        }
        None
    }
}

/// The app a window belongs to. Store apps run inside ApplicationFrameHost, so they go by the window title.
pub fn window_app_name(hwnd: HWND) -> Option<String> {
    let exe = exe_path(pid(hwnd))?;
    if exe.to_lowercase().ends_with("\\applicationframehost.exe") {
        let t = title(hwnd);
        return (!t.is_empty()).then_some(t);
    }
    Some(describe(&exe))
}

/// A window the user would call an app's window: visible, not a tool window, not owned, not cloaked, titled.
fn is_app_window(hwnd: HWND) -> bool {
    unsafe {
        if IsWindowVisible(hwnd) == 0 || !GetWindow(hwnd, GW_OWNER).is_null() || GetWindowLongW(hwnd, GWL_EXSTYLE) as u32 & WS_EX_TOOLWINDOW != 0 {
            return false;
        }
        let mut cloaked = 0u32;
        DwmGetWindowAttribute(hwnd, DWMWA_CLOAKED as u32, (&raw mut cloaked).cast(), 4);
        cloaked == 0 && GetWindowTextLengthW(hwnd) > 0
    }
}

/// Every app window except ours, front to back.
pub fn app_windows() -> Vec<HWND> {
    unsafe extern "system" fn each(hwnd: HWND, list: LPARAM) -> i32 {
        unsafe { (*(list as *mut Vec<HWND>)).push(hwnd) };
        1
    }
    let mut all: Vec<HWND> = Vec::new();
    unsafe { EnumWindows(Some(each), (&raw mut all) as LPARAM) };
    let me = unsafe { GetCurrentProcessId() };
    all.into_iter().filter(|&h| is_app_window(h) && pid(h) != me).collect()
}

/// The window the user is working in: the foreground one, or (when that's ours) the next app window.
pub fn front_window() -> Option<HWND> {
    let foreground = unsafe { GetForegroundWindow() };
    if !foreground.is_null() && pid(foreground) != unsafe { GetCurrentProcessId() } {
        return Some(foreground);
    }
    app_windows().into_iter().next()
}

// MARK: Installed apps

#[derive(Clone, Debug, PartialEq)]
pub struct Installed {
    pub name: String,
    /// Its id in the apps folder (an AppUserModelID or a path): `shell:AppsFolder\<id>` starts it.
    pub id: String,
}

static INSTALLED: Mutex<Option<(Instant, Vec<Installed>)>> = Mutex::new(None);

/// The Start menu's apps (read again after a minute).
pub fn installed() -> Vec<Installed> {
    let mut cache = INSTALLED.lock().unwrap();
    if let Some((at, list)) = cache.as_ref()
        && at.elapsed() < Duration::from_secs(60)
    {
        return list.clone();
    }
    let list = read_apps_folder().unwrap_or_default();
    *cache = Some((Instant::now(), list.clone()));
    list
}

fn read_apps_folder() -> windows::core::Result<Vec<Installed>> {
    use windows::Win32::System::Com::CoTaskMemFree;
    use windows::Win32::UI::Shell::{
        BHID_EnumItems, IEnumShellItems, IShellItem, SHCreateItemFromParsingName, SIGDN, SIGDN_NORMALDISPLAY, SIGDN_PARENTRELATIVEPARSING,
    };
    super::com();
    let text = |item: &IShellItem, kind: SIGDN| -> Option<String> {
        unsafe {
            let p = item.GetDisplayName(kind).ok()?;
            let s = p.to_string().ok();
            CoTaskMemFree(Some(p.0 as *const _));
            s
        }
    };
    let mut out = Vec::new();
    unsafe {
        let folder: IShellItem = SHCreateItemFromParsingName(windows::core::w!("shell:AppsFolder"), None)?;
        let items: IEnumShellItems = folder.BindToHandler(None, &BHID_EnumItems)?;
        loop {
            let mut item = [None];
            let mut fetched = 0;
            if items.Next(&mut item, Some(&mut fetched)).is_err() || fetched == 0 {
                break;
            }
            if let Some(item) = item[0].take()
                && let (Some(name), Some(id)) = (text(&item, SIGDN_NORMALDISPLAY), text(&item, SIGDN_PARENTRELATIVEPARSING))
            {
                out.push(Installed { name, id });
            }
        }
    }
    Ok(out)
}

/// Best name match: exact, then the start of a name, then anywhere in it.
fn best<'a, T>(items: &'a [T], wanted: &str, name: impl Fn(&T) -> &str) -> Option<&'a T> {
    let lower = |t: &T| name(t).to_lowercase();
    items
        .iter()
        .find(|t| lower(t) == wanted)
        .or_else(|| items.iter().find(|t| lower(t).starts_with(wanted)))
        .or_else(|| items.iter().find(|t| lower(t).contains(wanted)))
}

/// An app found by (roughly) its name.
pub enum Target {
    /// Running, with this window.
    Running(HWND, String),
    Installed(Installed),
}

pub fn wanted(name: &str) -> String {
    let n = name.trim().to_lowercase();
    n.strip_suffix(".exe").unwrap_or(&n).trim().to_owned()
}

/// An installed app by (roughly) its name.
pub fn find_installed(name: &str) -> Option<Installed> {
    let wanted = wanted(name);
    if wanted.is_empty() {
        return None;
    }
    best(&installed(), &wanted, |a| &a.name).cloned()
}

/// A running app's window, or an installed app, by (roughly) its name.
pub fn find_app(name: &str) -> Option<Target> {
    let wanted = wanted(name);
    if wanted.is_empty() {
        return None;
    }
    let windows: Vec<(HWND, String, String)> = app_windows().into_iter().filter_map(|h| Some((h, window_app_name(h)?, title(h)))).collect();
    if let Some((h, app, _)) = windows.iter().find(|w| w.1.to_lowercase() == wanted) {
        return Some(Target::Running(*h, app.clone()));
    }
    let app = find_installed(&wanted)?;
    // Already open ("Downloads - File Explorer" for File Explorer): bring that window forward.
    let display = app.name.to_lowercase();
    if let Some((h, _, _)) = windows.iter().find(|w| w.1.to_lowercase() == display || w.2.to_lowercase().contains(&display)) {
        return Some(Target::Running(*h, app.name));
    }
    Some(Target::Installed(app))
}

/// Brings a window to the front (restoring it if minimized).
pub fn activate(hwnd: HWND) {
    unsafe {
        if IsIconic(hwnd) != 0 {
            ShowWindow(hwnd, SW_RESTORE);
        }
        // Windows only lets the foreground thread hand over the foreground: borrow its input for a moment.
        let foreground = GetForegroundWindow();
        let theirs = GetWindowThreadProcessId(foreground, null_mut());
        let mine = GetCurrentThreadId();
        let attached = theirs != 0 && theirs != mine && AttachThreadInput(mine, theirs, 1) != 0;
        SetForegroundWindow(hwnd);
        BringWindowToTop(hwnd);
        if attached {
            AttachThreadInput(mine, theirs, 0);
        }
    }
}

/// Opens a file, folder, link or `shell:` path the way double-clicking it would. False if it couldn't.
pub fn shell_open(target: &str) -> bool {
    let (verb, target) = (wide("open"), wide(target));
    unsafe { ShellExecuteW(null_mut(), verb.as_ptr(), target.as_ptr(), std::ptr::null(), std::ptr::null(), SW_SHOWNORMAL) as isize > 32 }
}

/// Starts an installed app.
pub fn launch(app: &Installed) -> bool {
    shell_open(&format!("shell:AppsFolder\\{}", app.id))
}

/// Whether the foreground window is the app called `name` (its app name or window title).
pub fn front_is(name: &str) -> bool {
    let wanted = wanted(name);
    let foreground = unsafe { GetForegroundWindow() };
    if foreground.is_null() {
        return false;
    }
    let app = window_app_name(foreground).unwrap_or_default().to_lowercase();
    app == wanted || app.contains(&wanted) || title(foreground).to_lowercase().contains(&wanted)
}

/// win__apps: running (and in front) or installed.
pub fn apps(which: &str, query: &str) -> String {
    let query = query.to_lowercase();
    let matches = |name: &str| query.is_empty() || name.to_lowercase().contains(&query);
    let mut parts = Vec::new();
    if which != "installed" {
        let mut running: Vec<String> = app_windows().into_iter().filter_map(window_app_name).filter(|n| matches(n)).collect();
        running.sort_by_key(|n| n.to_lowercase());
        running.dedup();
        let front = front_window().and_then(window_app_name).map(|f| format!(". In front: {f}.")).unwrap_or_default();
        parts.push(format!("Running ({}): {}{front}", running.len(), running.join(", ")));
    }
    if which != "running" {
        let mut names: Vec<String> = installed().into_iter().map(|a| a.name).filter(|n| matches(n)).collect();
        names.sort_by_key(|n| n.to_lowercase());
        names.dedup();
        let shown: Vec<&str> = names.iter().take(300).map(String::as_str).collect();
        parts.push(format!("Installed ({}): {}", names.len(), shown.join(", ")));
    }
    parts.join("\n")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finds_apps_by_name() {
        let explorer = find_installed("file explorer").expect("File Explorer");
        assert_eq!(explorer.name, "File Explorer");
        assert!(find_installed("file expl").is_some_and(|a| a.name == "File Explorer"), "by the start of the name");
        assert!(find_installed("notepad").is_some());
        assert!(find_installed("definitely-not-an-app-xyz").is_none() && find_installed("  ").is_none());
        assert_eq!(wanted(" Notepad.EXE "), "notepad");
        let windows = std::env::var("SystemRoot").unwrap_or_else(|_| r"C:\Windows".into());
        assert_eq!(describe(&format!(r"{windows}\explorer.exe")), "Windows Explorer");
        assert_eq!(describe(r"C:\nope\Some App.exe"), "Some App");
        let listing = apps("installed", "explorer");
        assert!(listing.starts_with("Installed (") && listing.contains("File Explorer"), "{listing}");
        assert!(apps("running", "").starts_with("Running ("));
    }
}
