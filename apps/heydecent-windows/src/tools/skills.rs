//! Skills: a folder with a SKILL.md (a name and a one-line description at the top, then instructions),
//! plus any reference files. Like Claude's Agent Skills: the brain sees every skill's name and
//! description, and reads the full SKILL.md (and its files) only when a request calls for it.
//!
//! Imported skills live in `%APPDATA%\HeyDecent\skills`; the folders the user added and the skills they
//! switched off are saved in `%APPDATA%\HeyDecent\tools\skills.json`.

use super::mcp::lock;
use super::server::{new_id, one_line};
use super::{AgentTool, ToolCallResult, app_dir, win};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::HashMap;
use std::path::{Component, Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

/// Marks the skill tool among the tools.
pub const SKILLS_SERVER_ID: &str = "736B696C-6C00-4000-8000-000000000001";

#[derive(Clone, Debug, PartialEq)]
pub struct Skill {
    pub name: String,
    pub description: String,
    pub folder: PathBuf,
    /// Imported into HeyDecent's own skills folder (vs. living in a folder the user added).
    pub imported: bool,
    pub enabled: bool,
}

impl Skill {
    /// The folder's path.
    pub fn id(&self) -> String {
        self.folder.to_string_lossy().into_owned()
    }

    fn skill_file(&self) -> PathBuf {
        self.folder.join("SKILL.md")
    }
}

#[derive(Default, Serialize, Deserialize)]
struct Config {
    #[serde(default)]
    folders: Vec<PathBuf>,
    /// Skill IDs (folder paths) switched off.
    #[serde(default)]
    disabled: Vec<String>,
}

/// The user's skills. Cheap to clone; every clone is the same library.
#[derive(Clone)]
pub struct SkillLibrary(Arc<Inner>);

struct Inner {
    imported_dir: PathBuf,
    config_file: PathBuf,
    state: Mutex<(Vec<Skill>, Config)>,
}

impl SkillLibrary {
    /// The app's library: `%APPDATA%\HeyDecent\skills` and `tools\skills.json`.
    pub fn app() -> Self {
        let dir = app_dir();
        Self::new(dir.join("skills"), dir.join("tools").join("skills.json"))
    }

    pub fn new(imported_dir: PathBuf, config_file: PathBuf) -> Self {
        let config = std::fs::read(&config_file).ok().and_then(|d| serde_json::from_slice(&d).ok()).unwrap_or_default();
        let library = Self(Arc::new(Inner { imported_dir, config_file, state: Mutex::new((Vec::new(), config)) }));
        library.reload();
        library
    }

    pub fn skills(&self) -> Vec<Skill> {
        lock(&self.0.state).0.clone()
    }

    pub fn enabled_skills(&self) -> Vec<Skill> {
        lock(&self.0.state).0.iter().filter(|s| s.enabled).cloned().collect()
    }

    /// Folders the user added; every skill inside them (and the folder itself, if it is one) is listed.
    pub fn folders(&self) -> Vec<PathBuf> {
        lock(&self.0.state).1.folders.clone()
    }

    /// A folder people commonly keep skills in, offered as a one-click add when it exists.
    pub fn suggested_folder() -> Option<PathBuf> {
        let dir = PathBuf::from(std::env::var_os("USERPROFILE")?).join(".claude").join("skills");
        dir.is_dir().then_some(dir)
    }

    // MARK: Finding skills

    pub fn reload(&self) {
        std::fs::create_dir_all(&self.0.imported_dir).ok();
        let mut state = lock(&self.0.state);
        let (skills, config) = &mut *state;
        let mut found: Vec<Skill> = Vec::new();
        let groups = std::iter::once((self.0.imported_dir.clone(), true)).chain(config.folders.iter().map(|f| (f.clone(), false)));
        for (folder, imported) in groups {
            for mut skill in scan(&folder, imported) {
                if !found.iter().any(|s| s.id() == skill.id()) {
                    skill.enabled = !config.disabled.contains(&skill.id());
                    found.push(skill);
                }
            }
        }
        found.sort_by_key(|s| s.name.to_lowercase());
        *skills = found;
    }

    // MARK: Adding and removing

    pub fn add_folder(&self, folder: &Path) -> Result<(), String> {
        if scan(folder, false).is_empty() {
            return Err(format!("No skills in {}: a skill is a folder with a SKILL.md file inside.", file_name(folder)));
        }
        {
            let mut state = lock(&self.0.state);
            if !state.1.folders.iter().any(|f| f == folder) {
                state.1.folders.push(folder.to_owned());
                self.save(&state.1);
            }
        }
        self.reload();
        Ok(())
    }

    pub fn remove_folder(&self, folder: &Path) {
        {
            let mut state = lock(&self.0.state);
            state.1.folders.retain(|f| f != folder);
            self.save(&state.1);
        }
        self.reload();
    }

    /// Unzips a .zip or .skill into HeyDecent's skills folder (blocking; a same-named skill already there
    /// goes to the Recycle Bin).
    pub fn import_archive(&self, zip: &Path) -> Result<(), String> {
        let temp = std::env::temp_dir().join(format!("HeyDecent-skill-{}", new_id()));
        let result = self.import_into(zip, &temp);
        std::fs::remove_dir_all(&temp).ok();
        self.reload();
        result
    }

    fn import_into(&self, zip: &Path, temp: &Path) -> Result<(), String> {
        let zip_name = file_name(zip);
        std::fs::create_dir_all(temp).map_err(|e| format!("Couldn't unzip {zip_name}: {e}"))?;
        unzip(zip, temp).map_err(|e| format!("Couldn't unzip {zip_name}: {e}"))?;
        // Skip the __MACOSX folder zips made on a Mac carry.
        std::fs::remove_dir_all(temp.join("__MACOSX")).ok();
        let found = scan(temp, true);
        if found.is_empty() {
            return Err(format!("{zip_name} has no SKILL.md inside, so it isn't a skill."));
        }
        std::fs::create_dir_all(&self.0.imported_dir).ok();
        for skill in found {
            let safe: String = skill.name.to_lowercase().chars().map(|c| if c.is_alphanumeric() || c == '-' { c } else { '-' }).collect();
            let mut target = self.0.imported_dir.join(if safe.is_empty() { new_id() } else { safe });
            if target.exists() {
                // Same skill again: the new one replaces it (the old one goes to the Recycle Bin).
                win::recycle(&target);
                if target.exists() {
                    target = PathBuf::from(format!("{}-{}", target.display(), &new_id()[..4]));
                }
            }
            copy_dir(&skill.folder, &target).map_err(|e| format!("Couldn't save {}: {e}", skill.name))?;
        }
        Ok(())
    }

    /// Imported skills go to the Recycle Bin; ones in an added folder are just switched off (their files
    /// are the user's).
    pub fn remove(&self, skill: &Skill) {
        if skill.imported {
            win::recycle(&skill.folder);
            self.reload();
        } else {
            self.set_enabled(skill, false);
        }
    }

    pub fn set_enabled(&self, skill: &Skill, on: bool) {
        {
            let mut state = lock(&self.0.state);
            let id = skill.id();
            state.1.disabled.retain(|d| *d != id);
            if !on {
                state.1.disabled.push(id);
            }
            self.save(&state.1);
        }
        self.reload();
    }

    fn save(&self, config: &Config) {
        if let Some(dir) = self.0.config_file.parent() {
            std::fs::create_dir_all(dir).ok();
        }
        if let Ok(json) = serde_json::to_vec_pretty(config) {
            write_atomic(&self.0.config_file, &json).ok();
        }
    }

    // MARK: For the brain

    /// The skills list for the instructions; empty when there are none.
    pub fn prompt_block(&self) -> String {
        let list: Vec<String> = self
            .enabled_skills()
            .iter()
            .take(50)
            .map(|s| format!("- {}: {}", s.name, s.description.chars().take(240).collect::<String>()))
            .collect();
        if list.is_empty() {
            return String::new();
        }
        "Skills:\n\
         - The user added skills: instructions for doing certain tasks well. When a request matches a skill's \
         description, read it first with skill__read (by name, no words before it) and follow it; it may point to \
         more files to read with skill__read too. Its scripts can't be run: do what it describes with your own tools.\n\
         Available skills:\n"
            .to_owned()
            + &list.join("\n")
    }

    pub fn tools(&self) -> Vec<AgentTool> {
        let enabled = self.enabled_skills();
        if enabled.is_empty() {
            return Vec::new();
        }
        let names: Vec<&str> = enabled.iter().take(30).map(|s| s.name.as_str()).collect();
        vec![AgentTool {
            server_id: SKILLS_SERVER_ID.into(),
            server_name: "Skills".into(),
            name: "read".into(),
            qualified_name: "skill__read".into(),
            description: format!("Read a skill's instructions (SKILL.md) or one of its files. Skills: {}", names.join(", ")),
            input_schema: json!({
                "type": "object",
                "properties": {
                    "name": { "type": "string", "description": "The skill's name, from the skills list." },
                    "file": { "type": "string", "description": "A file inside the skill to read instead of SKILL.md (a path it mentions)." },
                },
                "required": ["name"],
            }),
            read_only: true,
        }]
    }

    pub fn read(&self, input: &Value) -> ToolCallResult {
        read(input, &self.enabled_skills())
    }
}

// MARK: Scanning

/// The folder itself if it's a skill, else every skill one or two levels inside it.
pub fn scan(folder: &Path, imported: bool) -> Vec<Skill> {
    if let Some(skill) = load(folder, imported) {
        return vec![skill];
    }
    let mut out = Vec::new();
    for child in subfolders(folder) {
        match load(&child, imported) {
            Some(skill) => out.push(skill),
            // One more level (a "skills" folder grouping them).
            None => out.extend(subfolders(&child).iter().filter_map(|g| load(g, imported))),
        }
    }
    out
}

/// Visible subfolders.
fn subfolders(folder: &Path) -> Vec<PathBuf> {
    let Ok(entries) = std::fs::read_dir(folder) else { return Vec::new() };
    let mut out: Vec<PathBuf> = entries.flatten().filter(|e| !hidden(e)).map(|e| e.path()).filter(|p| p.is_dir()).collect();
    out.sort();
    out
}

fn hidden(entry: &std::fs::DirEntry) -> bool {
    use std::os::windows::fs::MetadataExt;
    const FILE_ATTRIBUTE_HIDDEN: u32 = 2;
    entry.file_name().to_string_lossy().starts_with('.') || entry.metadata().is_ok_and(|m| m.file_attributes() & FILE_ATTRIBUTE_HIDDEN != 0)
}

pub fn load(folder: &Path, imported: bool) -> Option<Skill> {
    let text = std::fs::read_to_string(folder.join("SKILL.md")).ok()?;
    let meta = front_matter(&text);
    let name = meta.get("name").filter(|n| !n.is_empty()).cloned().unwrap_or_else(|| file_name(folder));
    let description = meta.get("description").cloned().unwrap_or_else(|| first_paragraph(&text));
    Some(Skill { name, description, folder: folder.to_owned(), imported, enabled: true })
}

/// The `---` block at the top of SKILL.md: `key: value` lines, quoted values, and folded (`>`/`|`)
/// values. Keys are lowercased.
pub fn front_matter(text: &str) -> HashMap<String, String> {
    let mut out = HashMap::new();
    let mut lines = text.lines();
    if lines.next().map(str::trim) != Some("---") {
        return out;
    }
    let mut key: Option<String> = None;
    let mut folded: Vec<&str> = Vec::new();
    let finish = |out: &mut HashMap<String, String>, key: &Option<String>, folded: &mut Vec<&str>| {
        if let Some(k) = key
            && !folded.is_empty()
        {
            out.insert(k.clone(), folded.join(" "));
        }
        folded.clear();
    };
    for line in lines {
        if line.trim() == "---" {
            break;
        }
        match line.split_once(':') {
            Some((k, v)) if !line.starts_with([' ', '\t']) => {
                finish(&mut out, &key, &mut folded);
                let k = k.trim().to_lowercase();
                let mut v = v.trim();
                if [">", "|", ">-", "|-"].contains(&v) {
                    key = Some(k);
                    continue;
                }
                if v.chars().count() >= 2 && ((v.starts_with('"') && v.ends_with('"')) || (v.starts_with('\'') && v.ends_with('\''))) {
                    v = &v[1..v.len() - 1];
                }
                out.insert(k, v.to_owned());
                key = None;
            }
            _ if key.is_some() => folded.push(line.trim()),
            _ => {}
        }
    }
    finish(&mut out, &key, &mut folded);
    out
}

fn first_paragraph(text: &str) -> String {
    let body: Vec<&str> = text.lines().filter(|l| !l.starts_with('#') && !l.starts_with("---")).collect();
    body.join(" ").trim().chars().take(200).collect()
}

// MARK: Reading

/// Reads a skill's SKILL.md (with its file list) or one of its files, never anything outside it.
pub fn read(input: &Value, enabled: &[Skill]) -> ToolCallResult {
    let wanted = input["name"].as_str().unwrap_or_default().to_lowercase();
    let skill = enabled
        .iter()
        .find(|s| s.name.to_lowercase() == wanted)
        .or_else(|| enabled.iter().find(|s| !wanted.is_empty() && s.name.to_lowercase().contains(&wanted)));
    let Some(skill) = skill else {
        let names: Vec<&str> = enabled.iter().map(|s| s.name.as_str()).collect();
        return ToolCallResult::error(format!("There's no skill called {wanted}. Skills: {}.", names.join(", ")));
    };
    let relative = input["file"].as_str().unwrap_or_default().trim();
    let file = if relative.is_empty() { skill.skill_file() } else { skill.folder.join(relative) };
    // Only files inside the skill's folder (symlinks followed).
    let root = std::fs::canonicalize(&skill.folder).unwrap_or_else(|_| normalize(&skill.folder));
    let resolved = std::fs::canonicalize(&file).unwrap_or_else(|_| normalize(&root.join(relative)));
    if !(resolved != root && resolved.starts_with(&root)) && file != skill.skill_file() {
        return ToolCallResult::error(format!("Only files inside the {} skill can be read.", skill.name));
    }
    let Ok(data) = std::fs::read(&file) else {
        return ToolCallResult::error(format!("{} has no file {relative}.", skill.name));
    };
    let Ok(text) = String::from_utf8(data) else {
        return ToolCallResult::error(format!("{relative} isn't a text file."));
    };
    let mut out: String = text.chars().take(40_000).collect();
    if out.len() < text.len() {
        out.push_str("\n\n(Cut here: the file goes on.)");
    }
    if relative.is_empty() {
        let files: Vec<String> = files(&skill.folder).into_iter().filter(|f| f != "SKILL.md").collect();
        if !files.is_empty() {
            out.push_str("\n\nFiles in this skill (read them with skill__read file):\n");
            out.push_str(&files.join("\n"));
        }
    }
    ToolCallResult::ok(out)
}

/// `.` and `..` worked out without touching the disk.
fn normalize(path: &Path) -> PathBuf {
    let mut out = PathBuf::new();
    for part in path.components() {
        match part {
            Component::CurDir => {}
            Component::ParentDir => {
                out.pop();
            }
            other => out.push(other),
        }
    }
    out
}

/// The skill's files (at most 80), relative, with `/`.
fn files(folder: &Path) -> Vec<String> {
    let mut out = Vec::new();
    let mut stack = vec![folder.to_owned()];
    while let Some(dir) = stack.pop() {
        let Ok(entries) = std::fs::read_dir(&dir) else { continue };
        for entry in entries.flatten().filter(|e| !hidden(e)) {
            let path = entry.path();
            if path.is_dir() {
                stack.push(path);
            } else if out.len() < 80
                && let Ok(rel) = path.strip_prefix(folder)
            {
                out.push(rel.to_string_lossy().replace('\\', "/"));
            }
        }
    }
    out.sort();
    out
}

// MARK: Files

fn file_name(path: &Path) -> String {
    path.file_name().map_or_else(|| path.display().to_string(), |n| n.to_string_lossy().into_owned())
}

/// Extracts a zip with Windows' own `tar.exe` (bsdtar), at most 60 s, no window.
fn unzip(zip: &Path, into: &Path) -> Result<(), String> {
    use std::os::windows::process::CommandExt;
    const CREATE_NO_WINDOW: u32 = 0x0800_0000;
    let system = std::env::var_os("SystemRoot").map_or_else(|| PathBuf::from(r"C:\Windows"), PathBuf::from);
    let mut child = std::process::Command::new(system.join("System32").join("tar.exe"))
        .arg("-xf")
        .arg(zip)
        .arg("-C")
        .arg(into)
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::piped())
        .creation_flags(CREATE_NO_WINDOW)
        .spawn()
        .map_err(|e| e.to_string())?;
    let deadline = Instant::now() + Duration::from_secs(60);
    let status = loop {
        if let Some(status) = child.try_wait().map_err(|e| e.to_string())? {
            break status;
        }
        if Instant::now() > deadline {
            child.kill().ok();
            return Err("it took too long.".into());
        }
        std::thread::sleep(Duration::from_millis(20));
    };
    if status.success() {
        return Ok(());
    }
    let mut said = String::new();
    if let Some(mut stderr) = child.stderr.take() {
        std::io::Read::read_to_string(&mut stderr, &mut said).ok();
    }
    let said = one_line(&said, 300);
    Err(if said.is_empty() { format!("tar exited with {status}.") } else { said })
}

fn copy_dir(from: &Path, to: &Path) -> std::io::Result<()> {
    std::fs::create_dir_all(to)?;
    for entry in std::fs::read_dir(from)? {
        let entry = entry?;
        let target = to.join(entry.file_name());
        if entry.file_type()?.is_dir() {
            copy_dir(&entry.path(), &target)?;
        } else {
            std::fs::copy(entry.path(), target)?;
        }
    }
    Ok(())
}

/// Writes through a temporary file, so a crash never leaves half a file.
pub(crate) fn write_atomic(path: &Path, data: &[u8]) -> std::io::Result<()> {
    let temp = path.with_extension("tmp");
    std::fs::write(&temp, data)?;
    std::fs::rename(&temp, path)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn get(meta: &HashMap<String, String>, key: &str) -> Option<String> {
        meta.get(key).cloned()
    }

    #[test]
    fn front_matter_parsing() {
        let meta = front_matter("---\nname: pdf-helper\ndescription: >\n  Fill and summarize PDF forms.\n  Use when the user mentions PDFs.\nlicense: MIT\n---\n# PDF helper\n");
        assert_eq!(get(&meta, "name").as_deref(), Some("pdf-helper"));
        assert_eq!(get(&meta, "description").as_deref(), Some("Fill and summarize PDF forms. Use when the user mentions PDFs."), "folded description");
        assert_eq!(get(&meta, "license").as_deref(), Some("MIT"));
        let quoted = front_matter("---\r\nname: \"brand-voice\"\r\ndescription: 'Write like us: short.'\r\n---\r\n");
        assert_eq!(get(&quoted, "description").as_deref(), Some("Write like us: short."), "quoted values, CRLF");
        assert_eq!(get(&quoted, "name").as_deref(), Some("brand-voice"));
        assert!(front_matter("# no front matter").is_empty());
    }

    struct Scratch(PathBuf);
    impl Drop for Scratch {
        fn drop(&mut self) {
            std::fs::remove_dir_all(&self.0).ok();
        }
    }

    #[test]
    fn folders_reading_and_importing() {
        let scratch = Scratch(std::env::temp_dir().join(format!("HeyDecent-skills-test-{}", new_id())));
        let folder = scratch.0.join("my-skills");
        let write = |path: &str, text: &str| {
            let file = folder.join(path);
            std::fs::create_dir_all(file.parent().unwrap()).unwrap();
            std::fs::write(file, text).unwrap();
        };
        write("brand/SKILL.md", "---\nname: brand-voice\ndescription: How we write emails and posts.\n---\nAlways sign off with \"cheers\". See reference/tone.md.");
        write("brand/reference/tone.md", "Warm, short, no jargon.");
        write("group/travel/SKILL.md", "---\nname: travel-planner\ndescription: Plan trips with budgets.\n---\nAsk for dates first.");
        write("notes.txt", "not a skill");
        let mut found: Vec<String> = scan(&folder, false).into_iter().map(|s| s.name).collect();
        found.sort();
        assert_eq!(found, ["brand-voice", "travel-planner"], "finds skills in a folder, one level nested too");
        assert_eq!(scan(&folder.join("brand"), false)[0].name, "brand-voice", "a skill folder by itself");

        let skills = scan(&folder, false);
        let main = read(&json!({ "name": "brand-voice" }), &skills);
        assert!(!main.is_error && main.text.contains("cheers") && main.text.contains("reference/tone.md"), "{}", main.text);
        let file = read(&json!({ "name": "Brand", "file": "reference/tone.md" }), &skills);
        assert!(!file.is_error && file.text.contains("Warm"), "a file inside, by part of the name");
        for escape in ["../group/travel/SKILL.md", r"..\notes.txt", r"C:\Windows\win.ini", "/Windows/win.ini", "reference/../../notes.txt", "."] {
            let r = read(&json!({ "name": "brand-voice", "file": escape }), &skills);
            assert!(r.is_error && r.text.starts_with("Only files inside"), "{escape}: {}", r.text);
        }
        assert!(read(&json!({ "name": "brand-voice", "file": "missing.md" }), &skills).text.contains("has no file"));
        assert!(read(&json!({ "name": "nope" }), &skills).text.contains("brand-voice"), "unknown name lists what exists");

        // A library: added folders, switching off, the prompt and the tool.
        let library = SkillLibrary::new(scratch.0.join("imported"), scratch.0.join("tools").join("skills.json"));
        assert!(library.prompt_block().is_empty() && library.tools().is_empty());
        assert!(library.add_folder(&scratch.0.join("imported")).is_err(), "a folder without skills is refused");
        library.add_folder(&folder).unwrap();
        assert_eq!(library.skills().len(), 2);
        assert!(library.prompt_block().contains("Available skills:\n- brand-voice: How we write emails and posts."));
        assert_eq!(library.tools()[0].qualified_name, "skill__read");
        let travel = library.skills().into_iter().find(|s| s.name == "travel-planner").unwrap();
        library.remove(&travel); // in an added folder: switched off, files kept
        assert!(travel.folder.join("SKILL.md").exists());
        let reopened = SkillLibrary::new(scratch.0.join("imported"), scratch.0.join("tools").join("skills.json"));
        assert_eq!(reopened.enabled_skills().len(), 1, "folders and switched-off skills are saved");
        assert!(reopened.read(&json!({ "name": "travel-planner" })).is_error, "switched-off skills can't be read");

        // Importing a zip (made with tar, like Explorer's "Compress to ZIP file").
        let zip = scratch.0.join("brand.zip");
        let made = std::process::Command::new("tar").arg("-a").arg("-cf").arg(&zip).arg("-C").arg(&folder).arg("brand").status().unwrap();
        assert!(made.success());
        library.import_archive(&zip).unwrap();
        let imported = scan(&scratch.0.join("imported"), true);
        assert_eq!(imported.iter().map(|s| s.name.as_str()).collect::<Vec<_>>(), ["brand-voice"]);
        assert!(imported[0].folder.join("reference").join("tone.md").exists());
        assert!(library.skills().iter().any(|s| s.imported), "listed after import");
        let plain = scratch.0.join("plain.zip");
        std::process::Command::new("tar").arg("-a").arg("-cf").arg(&plain).arg("-C").arg(&folder).arg("notes.txt").status().unwrap();
        assert!(library.import_archive(&plain).unwrap_err().contains("has no SKILL.md"));
        assert!(library.import_archive(&scratch.0.join("missing.zip")).unwrap_err().starts_with("Couldn't unzip missing.zip"));
    }
}
