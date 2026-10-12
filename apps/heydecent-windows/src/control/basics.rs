//! Built-in PC tools that need no clicking and no screenshot (MacBasics.swift): what this PC is, the user's
//! files, and converting PDFs and images. All local; converting only ever writes new files. PDFs go through
//! Windows.Data.Pdf (and Windows OCR for their text), images through WIC.

use super::{background, wic};
use serde_json::Value;
use std::collections::VecDeque;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

// MARK: Info

fn reg_string(key: &str, value: &str) -> Option<String> {
    use windows_sys::Win32::System::Registry::{HKEY_LOCAL_MACHINE, RRF_RT_REG_SZ, RegGetValueW};
    let (key, value) = (super::wide(key), super::wide(value));
    let mut buf = vec![0u16; 512];
    let mut size = (buf.len() * 2) as u32;
    let status =
        unsafe { RegGetValueW(HKEY_LOCAL_MACHINE, key.as_ptr(), value.as_ptr(), RRF_RT_REG_SZ, std::ptr::null_mut(), buf.as_mut_ptr().cast(), &mut size) };
    if status != 0 {
        return None;
    }
    let text = &buf[..(size as usize / 2).min(buf.len())];
    let end = text.iter().position(|&c| c == 0).unwrap_or(text.len());
    Some(String::from_utf16_lossy(&text[..end]).trim().to_owned()).filter(|s| !s.is_empty())
}

fn reg_dword(key: &str, value: &str) -> Option<u32> {
    use windows_sys::Win32::System::Registry::{HKEY_LOCAL_MACHINE, RRF_RT_REG_DWORD, RegGetValueW};
    let (key, value) = (super::wide(key), super::wide(value));
    let mut n = 0u32;
    let mut size = 4u32;
    let status = unsafe { RegGetValueW(HKEY_LOCAL_MACHINE, key.as_ptr(), value.as_ptr(), RRF_RT_REG_DWORD, std::ptr::null_mut(), (&raw mut n).cast(), &mut size) };
    (status == 0).then_some(n)
}

/// "512 GB", "1.5 MB" (`binary`: 1024s, for memory).
pub fn bytes(n: u64, binary: bool) -> String {
    let k = if binary { 1024.0 } else { 1000.0 };
    let mut value = n as f64;
    let mut unit = 0;
    const UNITS: [&str; 5] = ["bytes", "KB", "MB", "GB", "TB"];
    while value >= k && unit < UNITS.len() - 1 {
        value /= k;
        unit += 1;
    }
    if unit == 0 || value >= 10.0 { format!("{} {}", value.round(), UNITS[unit]) } else { format!("{value:.1} {}", UNITS[unit]) }
}

/// The Windows edition, version and build ("Windows 11 Pro 25H2 (build 26200.6899)").
fn windows_version() -> String {
    const KEY: &str = r"SOFTWARE\Microsoft\Windows NT\CurrentVersion";
    let build: u32 = reg_string(KEY, "CurrentBuild").and_then(|b| b.parse().ok()).unwrap_or(0);
    let mut name = reg_string(KEY, "ProductName").unwrap_or_else(|| "Windows".into());
    // Windows 11 still says "Windows 10" here.
    if build >= 22000 {
        name = name.replace("Windows 10", "Windows 11");
    }
    let display = reg_string(KEY, "DisplayVersion").map(|d| format!(" {d}")).unwrap_or_default();
    let ubr = reg_dword(KEY, "UBR").map(|u| format!(".{u}")).unwrap_or_default();
    format!("{name}{display} (build {build}{ubr})")
}

/// This PC's specs right now.
pub fn info() -> String {
    use windows_sys::Win32::Storage::FileSystem::{GetDiskFreeSpaceExW, GetDriveTypeW, GetLogicalDrives};
    use windows_sys::Win32::System::Power::{GetSystemPowerStatus, SYSTEM_POWER_STATUS};
    use windows_sys::Win32::System::SystemInformation::{GetTickCount64, GlobalMemoryStatusEx, MEMORYSTATUSEX};
    use windows_sys::Win32::System::Threading::{ALL_PROCESSOR_GROUPS, GetActiveProcessorCount};
    let mut lines = Vec::new();
    const BIOS: &str = r"HARDWARE\DESCRIPTION\System\BIOS";
    let model: Vec<String> = [reg_string(BIOS, "SystemManufacturer"), reg_string(BIOS, "SystemProductName")].into_iter().flatten().collect();
    if !model.is_empty() {
        lines.push(format!("Model: {}", model.join(" ")));
    }
    if let Some(cpu) = reg_string(r"HARDWARE\DESCRIPTION\System\CentralProcessor\0", "ProcessorNameString") {
        lines.push(format!("CPU: {cpu}"));
    }
    lines.push(format!("Logical processors: {}", unsafe { GetActiveProcessorCount(ALL_PROCESSOR_GROUPS) }));
    let mut memory: MEMORYSTATUSEX = unsafe { std::mem::zeroed() };
    memory.dwLength = size_of::<MEMORYSTATUSEX>() as u32;
    if unsafe { GlobalMemoryStatusEx(&mut memory) } != 0 {
        lines.push(format!("Memory (RAM): {} ({} free)", bytes(memory.ullTotalPhys, true), bytes(memory.ullAvailPhys, true)));
    }
    lines.push(format!("Windows: {}", windows_version()));
    let drives = unsafe { GetLogicalDrives() };
    let mut storage = Vec::new();
    for i in 0..26u8 {
        if drives & (1 << i) == 0 {
            continue;
        }
        let root = super::wide(&format!("{}:\\", (b'A' + i) as char));
        // DRIVE_FIXED
        if unsafe { GetDriveTypeW(root.as_ptr()) } != 3 {
            continue;
        }
        let (mut available, mut total, mut free) = (0u64, 0u64, 0u64);
        if unsafe { GetDiskFreeSpaceExW(root.as_ptr(), &mut available, &mut total, &mut free) } != 0 {
            storage.push(format!("{}: {} total, {} free", (b'A' + i) as char, bytes(total, false), bytes(available, false)));
        }
    }
    if !storage.is_empty() {
        lines.push(format!("Storage: {}", storage.join("; ")));
    }
    let mut power: SYSTEM_POWER_STATUS = unsafe { std::mem::zeroed() };
    if unsafe { GetSystemPowerStatus(&mut power) } != 0 && power.BatteryFlag != 128 && power.BatteryLifePercent <= 100 {
        let state = if power.BatteryFlag & 8 != 0 {
            ", charging"
        } else if power.ACLineStatus == 1 {
            ", plugged in"
        } else {
            ", on battery"
        };
        lines.push(format!("Battery: {}%{state}", power.BatteryLifePercent));
    }
    let displays = displays();
    if !displays.is_empty() {
        lines.push(format!("Displays: {}", displays.join(", ")));
    }
    let up = unsafe { GetTickCount64() } / 1000;
    lines.push(format!("Up for: {}d {}h {}m", up / 86400, up % 86400 / 3600, up % 3600 / 60));
    lines.join("\n")
}

fn displays() -> Vec<String> {
    use windows_sys::Win32::Foundation::{LPARAM, RECT};
    use windows_sys::Win32::Graphics::Gdi::{EnumDisplayMonitors, GetMonitorInfoW, HDC, HMONITOR, MONITORINFO};
    unsafe extern "system" fn each(monitor: HMONITOR, _: HDC, _: *mut RECT, list: LPARAM) -> i32 {
        let mut info: MONITORINFO = unsafe { std::mem::zeroed() };
        info.cbSize = size_of::<MONITORINFO>() as u32;
        if unsafe { GetMonitorInfoW(monitor, &mut info) } != 0 {
            let r = info.rcMonitor;
            let main = if info.dwFlags & 1 != 0 { " (main)" } else { "" };
            unsafe { (*(list as *mut Vec<String>)).push(format!("{}×{}{main}", r.right - r.left, r.bottom - r.top)) };
        }
        1
    }
    let mut out: Vec<String> = Vec::new();
    unsafe { EnumDisplayMonitors(std::ptr::null_mut(), std::ptr::null(), Some(each), (&raw mut out) as LPARAM) };
    out
}

// MARK: Files

fn home() -> PathBuf {
    std::env::var_os("USERPROFILE").map_or_else(|| PathBuf::from(r"C:\"), PathBuf::from)
}

/// Where Windows keeps one of the user's folders (Desktop and Documents may live in OneDrive).
fn known(name: &str) -> Option<PathBuf> {
    use windows::Win32::System::Com::CoTaskMemFree;
    use windows::Win32::UI::Shell::{
        FOLDERID_Desktop, FOLDERID_Documents, FOLDERID_Downloads, FOLDERID_Music, FOLDERID_Pictures, FOLDERID_Videos, KF_FLAG_DEFAULT,
        SHGetKnownFolderPath,
    };
    let id = match name.to_lowercase().as_str() {
        "desktop" => FOLDERID_Desktop,
        "documents" => FOLDERID_Documents,
        "downloads" => FOLDERID_Downloads,
        "pictures" => FOLDERID_Pictures,
        "music" => FOLDERID_Music,
        "videos" => FOLDERID_Videos,
        _ => return None,
    };
    unsafe {
        let p = SHGetKnownFolderPath(&id, KF_FLAG_DEFAULT, None).ok()?;
        let path = p.to_string().ok().map(PathBuf::from);
        CoTaskMemFree(Some(p.0 as *const _));
        path
    }
}

/// A path the brain gave: `~\…`, `~/…`, or just desktop, documents, downloads, home…
pub fn path(raw: &str) -> Option<PathBuf> {
    let p = raw.trim().trim_matches('"');
    if p.is_empty() {
        return None;
    }
    if p == "~" || p.eq_ignore_ascii_case("home") {
        return Some(home());
    }
    if let Some(folder) = known(p) {
        return Some(folder);
    }
    let path = match p.strip_prefix("~/").or_else(|| p.strip_prefix("~\\")) {
        Some(rest) => {
            let (first, tail) = rest.split_once(['/', '\\']).unwrap_or((rest, ""));
            known(first).unwrap_or_else(|| home().join(first)).join(tail)
        }
        None => home().join(p),
    };
    // Tidy separators and dots; an absolute path stays as it was.
    Some(path.components().collect())
}

/// `C:\Users\me\Downloads\x.pdf` → `~\Downloads\x.pdf`.
pub fn tilde(path: &Path) -> String {
    let home = home();
    match path.strip_prefix(&home) {
        Ok(rest) if rest.as_os_str().is_empty() => "~".into(),
        Ok(rest) => format!("~\\{}", rest.display()),
        Err(_) => path.display().to_string(),
    }
}

fn hidden(entry: &std::fs::DirEntry) -> bool {
    use std::os::windows::fs::MetadataExt;
    entry.file_name().to_string_lossy().starts_with('.') || entry.metadata().is_ok_and(|m| m.file_attributes() & 0x6 != 0)
}

fn str_arg<'a>(a: &'a Value, key: &str) -> &'a str {
    a[key].as_str().unwrap_or("")
}

/// win__files: list a folder, find files by name, read a file's text, a file's info, or show it in File Explorer.
pub fn files(a: &Value) -> Result<String, String> {
    let action = str_arg(a, "action").to_lowercase();
    match if action.is_empty() { "list" } else { action.as_str() } {
        "find" => {
            let query = str_arg(a, "query").trim();
            if query.is_empty() {
                return Err("Say what to look for (query).".into());
            }
            let scope = path(str_arg(a, "path")).unwrap_or_else(home);
            let hits = find(query, &scope);
            if hits.is_empty() {
                return Ok(format!("Nothing named like \"{query}\" in {}.", tilde(&scope)));
            }
            let more = if hits.len() > 30 { " (first 30)" } else { "" };
            let lines: Vec<String> = hits.iter().take(30).map(|h| tilde(h)).collect();
            Ok(format!("{} found{more}:\n{}", hits.len(), lines.join("\n")))
        }
        "list" => {
            let Some(dir) = path(str_arg(a, "path")) else { return Err("Say which folder (path), e.g. ~\\Downloads.".into()) };
            let Ok(entries) = std::fs::read_dir(&dir) else { return Err(format!("Can't open {}.", tilde(&dir))) };
            let mut items: Vec<(String, bool, u64, std::time::SystemTime)> = entries
                .flatten()
                .filter(|e| !hidden(e))
                .filter_map(|e| {
                    let m = e.metadata().ok()?;
                    Some((e.file_name().to_string_lossy().into_owned(), m.is_dir(), m.len(), m.modified().unwrap_or(std::time::UNIX_EPOCH)))
                })
                .collect();
            items.sort_by_key(|i| std::cmp::Reverse(i.3));
            let lines: Vec<String> =
                items.iter().take(60).map(|(name, dir, size, _)| if *dir { format!("{name}\\") } else { format!("{name}  ({})", bytes(*size, false)) }).collect();
            let more = if items.len() > 60 { " (first 60)" } else { "" };
            Ok(format!("{} has {} items, newest first{more}:\n{}", tilde(&dir), items.len(), lines.join("\n")))
        }
        "read" => match path(str_arg(a, "path")).filter(|p| p.is_file()) {
            Some(p) => read_text(&p, 30_000),
            None => Err("That file doesn't exist.".into()),
        },
        "info" => {
            let p = path(str_arg(a, "path")).ok_or("That file doesn't exist.")?;
            let meta = std::fs::metadata(&p).map_err(|_| "That file doesn't exist.".to_owned())?;
            let name = p.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_else(|| p.display().to_string());
            let modified = meta.modified().map(|m| chrono::DateTime::<chrono::Local>::from(m).format("%b %-d, %Y, %-I:%M %p").to_string()).unwrap_or("?".into());
            let mut line = format!("{name}: {}", type_name(&p));
            if !meta.is_dir() {
                line += &format!(", {}", bytes(meta.len(), false));
            }
            line += &format!(", changed {modified}");
            if extension(&p) == "pdf"
                && let Some(n) = pdf::page_count(&p)
            {
                line += &format!(", {n} pages");
            }
            if let Some((_, w, h)) = wic::load(&p) {
                line += &format!(", {w}×{h} px");
            }
            Ok(line)
        }
        "reveal" => {
            use std::os::windows::process::CommandExt;
            let p = path(str_arg(a, "path")).filter(|p| p.exists()).ok_or("That file doesn't exist.")?;
            std::process::Command::new("explorer.exe").raw_arg(format!("/select,\"{}\"", p.display())).spawn().map_err(|e| e.to_string())?;
            Ok(format!("Showed {} in File Explorer.", p.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default()))
        }
        _ => Err("Unknown action. Use list, find, read, info or reveal.".into()),
    }
}

/// Files whose name contains `query`, nearest first (a few seconds at most).
// ponytail: walks the folders instead of asking the Windows Search index; fine for a home folder.
fn find(query: &str, scope: &Path) -> Vec<PathBuf> {
    const SKIP: [&str; 8] = ["appdata", "node_modules", "$recycle.bin", "windows", "program files", "program files (x86)", "programdata", ".git"];
    let q = query.to_lowercase();
    let deadline = Instant::now() + Duration::from_secs(4);
    let mut queue = VecDeque::from([scope.to_path_buf()]);
    let mut hits = Vec::new();
    while let Some(dir) = queue.pop_front() {
        if Instant::now() > deadline || hits.len() >= 200 {
            break;
        }
        let Ok(entries) = std::fs::read_dir(&dir) else { continue };
        for e in entries.flatten() {
            if hidden(&e) {
                continue;
            }
            let name = e.file_name().to_string_lossy().to_lowercase();
            if name.contains(&q) {
                hits.push(e.path());
            }
            if e.file_type().is_ok_and(|t| t.is_dir()) && !SKIP.contains(&name.as_str()) {
                queue.push_back(e.path());
            }
        }
    }
    hits
}

fn extension(p: &Path) -> String {
    p.extension().map(|e| e.to_string_lossy().to_lowercase()).unwrap_or_default()
}

/// What Explorer calls this kind of file ("PDF Document").
fn type_name(p: &Path) -> String {
    use windows_sys::Win32::UI::Shell::{SHFILEINFOW, SHGFI_TYPENAME, SHGetFileInfoW};
    let wide = super::wide(&p.display().to_string());
    let mut info: SHFILEINFOW = unsafe { std::mem::zeroed() };
    let ok = unsafe { SHGetFileInfoW(wide.as_ptr(), 0, &mut info, size_of::<SHFILEINFOW>() as u32, SHGFI_TYPENAME) } != 0;
    let end = info.szTypeName.iter().position(|&c| c == 0).unwrap_or(0);
    if ok && end > 0 { String::from_utf16_lossy(&info.szTypeName[..end]) } else { format!("{} file", extension(p).to_uppercase()) }
}

/// Text from a file: plain text and code, PDFs (read with OCR), Word/OpenDocument/RTF/HTML documents.
pub fn read_text(p: &Path, limit: usize) -> Result<String, String> {
    let name = p.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    let text = match extension(p).as_str() {
        "pdf" => pdf::text(p, limit)?,
        "docx" => zipped_xml(p, "word/document.xml", "</w:p>").unwrap_or_default(),
        "odt" => zipped_xml(p, "content.xml", "</text:p>").unwrap_or_default(),
        "rtf" => rtf(p).unwrap_or_default(),
        "html" | "htm" => plain(p).map(|h| strip_tags(&h, "</p>")).unwrap_or_default(),
        _ => plain(p).unwrap_or_default(),
    };
    if text.trim().is_empty() {
        return Err(format!("Can't read text from {name} (not a text, PDF or document file)."));
    }
    let count = text.chars().count();
    let cut = crate::brain::prefix(&text, limit).to_owned();
    Ok(if count > limit { cut + "\n\n(Cut here: the file goes on.)" } else { cut })
}

/// A text file (UTF-8, UTF-16 or Latin-1); None for binary files.
fn plain(p: &Path) -> Option<String> {
    let data = std::fs::read(p).ok().filter(|d| d.len() < 20_000_000)?;
    if let Some(rest) = data.strip_prefix(&[0xFF, 0xFE]) {
        let units: Vec<u16> = rest.as_chunks::<2>().0.iter().map(|c| u16::from_le_bytes(*c)).collect();
        return Some(String::from_utf16_lossy(&units));
    }
    let data = data.strip_prefix(&[0xEF, 0xBB, 0xBF]).unwrap_or(&data);
    if let Ok(s) = std::str::from_utf8(data) {
        return Some(s.to_owned());
    }
    if data[..data.len().min(8192)].contains(&0) {
        return None;
    }
    Some(data.iter().map(|&b| b as char).collect())
}

fn ps_quote(p: &Path) -> String {
    format!("'{}'", p.display().to_string().replace('\'', "''"))
}

/// The text of an XML file inside a zip (a .docx or .odt), through .NET's zip reader.
fn zipped_xml(p: &Path, entry: &str, paragraph: &str) -> Option<String> {
    let script = format!(
        "Add-Type -AssemblyName System.IO.Compression.FileSystem; $z = [IO.Compression.ZipFile]::OpenRead({}); try {{ $r = New-Object IO.StreamReader($z.GetEntry('{entry}').Open()); $r.ReadToEnd() }} finally {{ $z.Dispose() }}",
        ps_quote(p)
    );
    let out = background::powershell(&script, Duration::from_secs(20));
    out.ok.then(|| strip_tags(&out.output.replace("<w:tab/>", "\t").replace("<w:br/>", "\n"), paragraph))
}

fn rtf(p: &Path) -> Option<String> {
    let script = format!(
        "Add-Type -AssemblyName System.Windows.Forms; $b = New-Object Windows.Forms.RichTextBox; $b.Rtf = [IO.File]::ReadAllText({}); $b.Text",
        ps_quote(p)
    );
    let out = background::powershell(&script, Duration::from_secs(20));
    out.ok.then_some(out.output)
}

/// Markup → text: a line break after each `paragraph` end tag, scripts and styles dropped, entities decoded.
pub fn strip_tags(markup: &str, paragraph: &str) -> String {
    // ASCII lowercase keeps byte offsets lined up with `markup`.
    let lower = markup.to_ascii_lowercase();
    let mut out = String::with_capacity(markup.len() / 2);
    let mut i = 0;
    while i < markup.len() {
        let rest = &lower[i..];
        if rest.starts_with('<') {
            for block in ["script", "style"] {
                if rest.starts_with(&format!("<{block}")) {
                    let close = format!("</{block}>");
                    i += rest.find(&close).map_or(rest.len(), |n| n + close.len());
                    break;
                }
            }
            let rest = &lower[i.min(lower.len())..];
            if !rest.starts_with('<') {
                continue;
            }
            let end = rest.find('>').map_or(rest.len(), |n| n + 1);
            let tag = &rest[..end];
            if tag == paragraph || tag.starts_with("<br") || tag == "</div>" || tag == "</li>" || tag.starts_with("</h") {
                out.push('\n');
            }
            i += end;
        } else {
            let next = rest.find('<').unwrap_or(rest.len());
            out.push_str(&markup[i..i + next]);
            i += next;
        }
    }
    out.replace("&nbsp;", " ").replace("&lt;", "<").replace("&gt;", ">").replace("&quot;", "\"").replace("&apos;", "'").replace("&#39;", "'").replace("&amp;", "&")
}

// MARK: Converting (always to new files)

/// A file name that doesn't exist yet ("name.pdf", then "name 2.pdf"…): nothing is ever overwritten.
pub fn unique(folder: &Path, name: &str, ext: &str) -> PathBuf {
    let mut p = folder.join(format!("{name}.{ext}"));
    let mut n = 2;
    while p.exists() {
        p = folder.join(format!("{name} {n}.{ext}"));
        n += 1;
    }
    p
}

/// win__convert.
pub fn convert(a: &Value) -> Result<String, String> {
    let action = str_arg(a, "action").to_lowercase();
    let raw: Vec<&str> = match a["inputs"].as_array() {
        Some(list) => list.iter().filter_map(Value::as_str).collect(),
        None => a["input"].as_str().into_iter().collect(),
    };
    let inputs: Vec<PathBuf> = raw.into_iter().filter_map(path).collect();
    let Some(first) = inputs.first() else { return Err("Give the input file(s) (inputs).".into()) };
    if let Some(missing) = inputs.iter().find(|p| !p.is_file()) {
        return Err(format!("{} doesn't exist.", missing.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default()));
    }
    let folder = first.parent().map(Path::to_path_buf).unwrap_or_else(home);
    let base = first.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
    let named = |fallback: String| a["name"].as_str().map(str::trim).filter(|n| !n.is_empty()).map(str::to_owned).unwrap_or(fallback);
    match action.as_str() {
        "pdf_to_text" => {
            let text = read_text(first, 5_000_000)?;
            let out = unique(&folder, &base, "txt");
            std::fs::write(&out, text).map_err(|e| e.to_string())?;
            Ok(format!("Saved the text as {}.", tilde(&out)))
        }
        "merge_pdfs" => {
            if inputs.len() < 2 {
                return Err("Give two or more PDFs to merge.".into());
            }
            let mut pages = Vec::new();
            for p in &inputs {
                let name = p.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
                pages.extend(pdf::pages_as_jpeg(p).ok_or(format!("{name} isn't a PDF."))?);
            }
            let out = unique(&folder, &named(format!("{base} merged")), "pdf");
            pdf::write(&pages, &out).map_err(|_| "Couldn't save the merged PDF.".to_owned())?;
            Ok(format!(
                "Merged {} PDFs ({} pages) into {}. Its pages are pictures of the originals, so their text can't be selected.",
                inputs.len(),
                pages.len(),
                tilde(&out)
            ))
        }
        "images_to_pdf" => {
            let mut pages = Vec::new();
            for p in &inputs {
                let name = p.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
                let not_image = || format!("{name} isn't an image.");
                let (image, w, h) = wic::load(p).ok_or_else(not_image)?;
                let jpeg = wic::to_jpeg(&image, 0.9).ok_or_else(not_image)?;
                pages.push(pdf::Page { jpeg, width: w, height: h, points: (f64::from(w), f64::from(h)) });
            }
            let out = unique(&folder, &named(base.clone()), "pdf");
            pdf::write(&pages, &out).map_err(|_| "Couldn't save the PDF.".to_owned())?;
            Ok(format!("Made a {}-page PDF: {}.", pages.len(), tilde(&out)))
        }
        "pdf_to_images" => {
            let saved = pdf::save_page_images(first, &folder, &base).ok_or(format!("{base} isn't a PDF."))?;
            if saved.is_empty() {
                return Err("Couldn't save the pages.".into());
            }
            let shown: Vec<&str> = saved.iter().take(5).map(String::as_str).collect();
            let more = if saved.len() > 5 { "…" } else { "" };
            Ok(format!("Saved {} page images in {}: {}{more}.", saved.len(), tilde(&folder), shown.join(", ")))
        }
        "resize_image" | "convert_image" => {
            let format = a["format"].as_str().map(str::to_lowercase).unwrap_or_else(|| extension(first));
            let Some(container) = wic::container(&format) else { return Err("Formats: png, jpg, heic, tiff, gif, bmp.".into()) };
            let ext = if format == "jpeg" { "jpg" } else { format.as_str() };
            let width = super::number(&a["width"]);
            if action == "resize_image" && !width.is_some_and(|w| w >= 1.0) {
                return Err("Give the new width in pixels.".into());
            }
            let mut done = Vec::new();
            for p in &inputs {
                let name = p.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
                let (mut image, w, h) = wic::load(p).ok_or(format!("{name} isn't an image."))?;
                let mut stem = p.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
                if action == "resize_image"
                    && let Some(new_w) = width
                {
                    let new_w = new_w.round() as u32;
                    let new_h = ((f64::from(new_w) * f64::from(h) / f64::from(w.max(1))).round() as u32).max(1);
                    image = wic::resized(&image, new_w, new_h).ok_or("Couldn't resize it.")?;
                    stem += &format!(" {new_w}w");
                }
                let out = unique(p.parent().unwrap_or(&folder), &stem, ext);
                let quality = matches!(ext, "jpg" | "heic" | "heif").then_some(0.9);
                if wic::save(&image, &out, &container, quality) {
                    done.push(out.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default());
                }
            }
            if done.is_empty() {
                return Err("Couldn't save the images.".into());
            }
            Ok(format!("Saved {} next to the originals.", done.join(", ")))
        }
        _ => Err("Unknown action. Use pdf_to_text, merge_pdfs, images_to_pdf, pdf_to_images, resize_image or convert_image.".into()),
    }
}

/// PDFs: Windows.Data.Pdf renders pages; a small writer makes new PDFs of JPEG pages.
pub mod pdf {
    use std::io::Write;
    use std::path::Path;
    use windows::Data::Pdf::{PdfDocument, PdfPageRenderOptions};
    use windows::Graphics::Imaging::{BitmapAlphaMode, BitmapDecoder, BitmapEncoder, BitmapPixelFormat};
    use windows::Media::Ocr::OcrEngine;
    use windows::Storage::StorageFile;
    use windows::Storage::Streams::{DataReader, InMemoryRandomAccessStream};
    use windows::core::{GUID, HSTRING};

    /// One page of a new PDF: a JPEG drawn over the whole page.
    pub struct Page {
        pub jpeg: Vec<u8>,
        pub width: u32,
        pub height: u32,
        /// The page's size in points.
        pub points: (f64, f64),
    }

    fn open(p: &Path) -> Option<PdfDocument> {
        super::super::com();
        let full = std::path::absolute(p).ok()?;
        let file = StorageFile::GetFileFromPathAsync(&HSTRING::from(full.as_os_str())).ok()?.join().ok()?;
        PdfDocument::LoadFromFileAsync(&file).ok()?.join().ok()
    }

    pub fn page_count(p: &Path) -> Option<u32> {
        open(p)?.PageCount().ok()
    }

    /// Renders page `i` at `k` pixels per point with the given encoder: the stream, its pixel size and the
    /// page's size in points.
    fn render(doc: &PdfDocument, i: u32, k: f64, encoder: GUID) -> Option<(InMemoryRandomAccessStream, u32, u32, (f64, f64))> {
        let page = doc.GetPage(i).ok()?;
        let size = page.Size().ok()?;
        // Size is in DIPs (1/96 inch); PDF points are 1/72.
        let points = (f64::from(size.Width) * 0.75, f64::from(size.Height) * 0.75);
        let (w, h) = (((points.0 * k).round() as u32).max(1), ((points.1 * k).round() as u32).max(1));
        let options = PdfPageRenderOptions::new().ok()?;
        options.SetDestinationWidth(w).ok()?;
        options.SetDestinationHeight(h).ok()?;
        options.SetBitmapEncoderId(encoder).ok()?;
        let stream = InMemoryRandomAccessStream::new().ok()?;
        page.RenderWithOptionsToStreamAsync(&stream, &options).ok()?.join().ok()?;
        Some((stream, w, h, points))
    }

    fn bytes(stream: &InMemoryRandomAccessStream) -> Option<Vec<u8>> {
        let size = stream.Size().ok()? as u32;
        let reader = DataReader::CreateDataReader(&stream.GetInputStreamAt(0).ok()?).ok()?;
        reader.LoadAsync(size).ok()?.join().ok()?;
        let mut buf = vec![0u8; size as usize];
        reader.ReadBytes(&mut buf).ok()?;
        Some(buf)
    }

    /// Every page as a JPEG at twice its size in points (for merging).
    pub fn pages_as_jpeg(p: &Path) -> Option<Vec<Page>> {
        let doc = open(p)?;
        let encoder = BitmapEncoder::JpegEncoderId().ok()?;
        (0..doc.PageCount().ok()?)
            .map(|i| {
                let (stream, width, height, points) = render(&doc, i, 2.0, encoder)?;
                Some(Page { jpeg: bytes(&stream)?, width, height, points })
            })
            .collect()
    }

    /// The first 50 pages as PNGs ("name page 1.png"…) in `folder`; the saved file names.
    pub fn save_page_images(p: &Path, folder: &Path, base: &str) -> Option<Vec<String>> {
        let doc = open(p)?;
        let encoder = BitmapEncoder::PngEncoderId().ok()?;
        let mut saved = Vec::new();
        for i in 0..doc.PageCount().ok()?.min(50) {
            let Some(png) = render(&doc, i, 2.0, encoder).and_then(|r| bytes(&r.0)) else { continue };
            let out = super::unique(folder, &format!("{base} page {}", i + 1), "png");
            if std::fs::write(&out, png).is_ok() {
                saved.push(out.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default());
            }
        }
        Some(saved)
    }

    /// A PDF's text, read with Windows OCR page by page (Windows has no PDF text API), until `limit` chars.
    pub fn text(p: &Path, limit: usize) -> Result<String, String> {
        let name = p.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
        let doc = open(p).ok_or(format!("{name} isn't a PDF."))?;
        let engine = OcrEngine::TryCreateFromUserProfileLanguages()
            .map_err(|_| "Windows can't read text from PDFs here: no OCR language is installed (Settings → Time & language → Language).".to_owned())?;
        let encoder = BitmapEncoder::PngEncoderId().map_err(|e| e.to_string())?;
        let count = doc.PageCount().unwrap_or(0);
        let mut pages: Vec<String> = Vec::new();
        let mut total = 0;
        for i in 0..count {
            if total > limit {
                pages.push(format!("(Read {i} of {count} pages.)"));
                break;
            }
            let read = || -> Option<String> {
                let (stream, ..) = render(&doc, i, 2.0, encoder)?;
                stream.Seek(0).ok()?;
                let decoder = BitmapDecoder::CreateAsync(&stream).ok()?.join().ok()?;
                let bitmap = decoder.GetSoftwareBitmapConvertedAsync(BitmapPixelFormat::Bgra8, BitmapAlphaMode::Premultiplied).ok()?.join().ok()?;
                let result = engine.RecognizeAsync(&bitmap).ok()?.join().ok()?;
                let lines = result.Lines().ok()?;
                Some((0..lines.Size().unwrap_or(0)).filter_map(|j| lines.GetAt(j).and_then(|l| l.Text()).ok()).map(|t| t.to_string()).collect::<Vec<_>>().join("\n"))
            };
            let page = read().unwrap_or_default();
            total += page.len();
            pages.push(page);
        }
        Ok(pages.join("\n\n"))
    }

    /// Writes a new PDF whose pages are the given JPEGs.
    pub fn write(pages: &[Page], out: &Path) -> std::io::Result<()> {
        let mut pdf: Vec<u8> = b"%PDF-1.4\n%\xE2\xE3\xCF\xD3\n".to_vec();
        let mut offsets: Vec<usize> = Vec::new();
        let mut object = |pdf: &mut Vec<u8>, body: &[u8]| {
            offsets.push(pdf.len());
            pdf.extend_from_slice(format!("{} 0 obj\n", offsets.len()).as_bytes());
            pdf.extend_from_slice(body);
            pdf.extend_from_slice(b"\nendobj\n");
        };
        object(&mut pdf, b"<< /Type /Catalog /Pages 2 0 R >>");
        let kids: Vec<String> = (0..pages.len()).map(|i| format!("{} 0 R", 3 + 3 * i)).collect();
        object(&mut pdf, format!("<< /Type /Pages /Kids [{}] /Count {} >>", kids.join(" "), pages.len()).as_bytes());
        for (i, page) in pages.iter().enumerate() {
            let (pw, ph) = page.points;
            let page_dict = format!(
                "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {pw:.2} {ph:.2}] /Resources << /XObject << /Im0 {} 0 R >> >> /Contents {} 0 R >>",
                4 + 3 * i,
                5 + 3 * i
            );
            object(&mut pdf, page_dict.as_bytes());
            let mut image = format!(
                "<< /Type /XObject /Subtype /Image /Width {} /Height {} /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length {} >>\nstream\n",
                page.width,
                page.height,
                page.jpeg.len()
            )
            .into_bytes();
            image.extend_from_slice(&page.jpeg);
            image.extend_from_slice(b"\nendstream");
            object(&mut pdf, &image);
            let draw = format!("q {pw:.2} 0 0 {ph:.2} 0 0 cm /Im0 Do Q");
            object(&mut pdf, format!("<< /Length {} >>\nstream\n{draw}\nendstream", draw.len()).as_bytes());
        }
        let start = pdf.len();
        let mut xref = format!("xref\n0 {}\n0000000000 65535 f \n", offsets.len() + 1);
        for o in &offsets {
            xref += &format!("{o:010} 00000 n \n");
        }
        xref += &format!("trailer\n<< /Size {} /Root 1 0 R >>\nstartxref\n{start}\n%%EOF\n", offsets.len() + 1);
        pdf.extend_from_slice(xref.as_bytes());
        // Written to a new file only (create_new): never over an existing one.
        std::fs::OpenOptions::new().write(true).create_new(true).open(out)?.write_all(&pdf)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn info_and_paths() {
        let info = info();
        assert!(info.contains("Memory (RAM):") && info.contains("Windows: Windows") && info.contains("Storage: C:"), "{info}");
        assert_eq!(bytes(512, false), "512 bytes");
        assert_eq!(bytes(1_500_000, false), "1.5 MB");
        assert_eq!(bytes(34_359_738_368, true), "32 GB");
        assert_eq!(path("downloads"), known("downloads"));
        assert_eq!(path("~"), Some(home()));
        assert_eq!(path("~/Documents/a.txt"), known("documents").map(|d| d.join("a.txt")));
        assert_eq!(path(r"C:\x\..\y\z.pdf"), Some(PathBuf::from(r"C:\x\..\y\z.pdf")));
        assert_eq!(tilde(&home().join("Downloads").join("x.pdf")), "~\\Downloads\\x.pdf");
        assert_eq!(strip_tags("<p>a &amp; b</p><script>x()</script><p>c<br>d</p>", "</p>"), "a & b\nc\nd\n");
    }

    #[test]
    fn files_and_converting() {
        let dir = std::env::temp_dir().join(format!("heydecent-pc-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let p = |name: &str| dir.join(name).display().to_string();
        // a small blue image, and a text image to read back with OCR
        let blue: Vec<u8> = [255u8, 120, 40, 255].repeat(40 * 20);
        assert!(wic::save(&wic::from_bgra(&blue, 40, 20).unwrap(), &dir.join("dot.png"), &wic::container("png").unwrap(), None));
        std::fs::write(dir.join("note.txt"), "hello from a text file").unwrap();

        let list = files(&json!({"action": "list", "path": dir.display().to_string()})).unwrap();
        assert!(list.contains("note.txt") && list.contains("dot.png"), "{list}");
        assert_eq!(files(&json!({"action": "read", "path": p("note.txt")})).unwrap(), "hello from a text file");
        let found = files(&json!({"action": "find", "query": "NOTE", "path": dir.display().to_string()})).unwrap();
        assert!(found.starts_with("1 found") && found.contains("note.txt"), "{found}");
        let about = files(&json!({"action": "info", "path": p("dot.png")})).unwrap();
        assert!(about.starts_with("dot.png: ") && about.contains("40×20 px"), "{about}");

        let made = convert(&json!({"action": "images_to_pdf", "inputs": [p("dot.png"), p("dot.png")]})).unwrap();
        assert_eq!(pdf::page_count(&dir.join("dot.pdf")), Some(2), "{made}");
        convert(&json!({"action": "images_to_pdf", "inputs": [p("dot.png")]})).unwrap();
        assert!(dir.join("dot 2.pdf").exists() && pdf::page_count(&dir.join("dot.pdf")) == Some(2), "never overwrites");
        let merged = convert(&json!({"action": "merge_pdfs", "inputs": [p("dot.pdf"), p("dot 2.pdf")], "name": "all"})).unwrap();
        assert_eq!(pdf::page_count(&dir.join("all.pdf")), Some(3), "{merged}");
        let pages = convert(&json!({"action": "pdf_to_images", "inputs": [p("dot.pdf")]})).unwrap();
        assert!(dir.join("dot page 2.png").exists(), "{pages}");
        let resized = convert(&json!({"action": "resize_image", "inputs": [p("dot.png")], "width": 20, "format": "jpg"})).unwrap();
        assert_eq!(wic::load(&dir.join("dot 20w.jpg")).map(|i| (i.1, i.2)), Some((20, 10)), "{resized}");
        assert!(convert(&json!({"action": "convert_image", "inputs": [p("dot.png")], "format": "gif"})).is_ok() && dir.join("dot.gif").exists());
        assert!(convert(&json!({"action": "merge_pdfs", "inputs": [r"C:\nope\a.pdf", r"C:\nope\b.pdf"]})).is_err());

        // a PDF's text, through OCR
        let (w, h, text) = crate::control::capture::tests::text_image("Quarterly report");
        assert!(wic::save(&wic::from_bgra(&text, w, h).unwrap(), &dir.join("scan.png"), &wic::container("png").unwrap(), None));
        convert(&json!({"action": "images_to_pdf", "inputs": [p("scan.png")]})).unwrap();
        let read = files(&json!({"action": "read", "path": p("scan.pdf")})).unwrap();
        assert!(read.to_lowercase().contains("quarterly"), "{read}");
        std::fs::remove_dir_all(&dir).ok();
    }
}
