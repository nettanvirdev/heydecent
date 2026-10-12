//! Long-term memory as plain Markdown files the AI and the user both edit, loaded into every conversation
//! (MemoryFiles.swift): USER.md (about you), DECENT.md (HeyDecent itself) and MEMORY.md (everything else),
//! in `%APPDATA%\HeyDecent\memory`.

use regex_lite::Regex;
use std::path::PathBuf;
use std::sync::LazyLock;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MemoryFile {
    User,
    Decent,
    Memory,
}

impl MemoryFile {
    pub const ALL: [Self; 3] = [Self::User, Self::Decent, Self::Memory];

    pub fn file_name(self) -> &'static str {
        match self {
            Self::User => "USER.md",
            Self::Decent => "DECENT.md",
            Self::Memory => "MEMORY.md",
        }
    }

    /// The name the brain uses in `[[remember:<key>|…]]`.
    pub fn key(self) -> &'static str {
        match self {
            Self::User => "user",
            Self::Decent => "decent",
            Self::Memory => "memory",
        }
    }

    pub fn from_key(key: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|f| f.key() == key.to_lowercase())
    }

    pub fn title(self) -> &'static str {
        match self {
            Self::User => "About you",
            Self::Decent => "About HeyDecent",
            Self::Memory => "Everything else",
        }
    }

    pub fn blurb(self) -> &'static str {
        match self {
            Self::User => "Who you are, what you're working on, what you like. HeyDecent adds to it when you tell it to remember something.",
            Self::Decent => "HeyDecent's own notes: how it should talk to you and things it has learned.",
            Self::Memory => "Things worth keeping that aren't about you: project details, decisions, links, things to follow up on.",
        }
    }

    pub fn path(self) -> PathBuf {
        super::data_dir().join("memory").join(self.file_name())
    }

    fn starter(self) -> &'static str {
        match self {
            Self::User => "# About me\n\n<!-- Anything here is remembered in every conversation. HeyDecent adds notes below when you ask it to remember something. -->\n\n## Notes\n",
            Self::Decent => "# About HeyDecent\n\n<!-- How HeyDecent should behave with you, and what it has learned. -->\n\n## Notes\n",
            Self::Memory => "# Memory\n\n<!-- Anything else worth keeping: project details, decisions, links, follow-ups. -->\n\n## Notes\n",
        }
    }

    /// The file's text, created with a starter template the first time.
    pub fn read(self) -> String {
        if let Ok(text) = std::fs::read_to_string(self.path()) {
            return text;
        }
        self.write(self.starter());
        self.starter().to_owned()
    }

    pub fn write(self, text: &str) {
        super::write_atomic(&self.path(), text.as_bytes()).ok();
    }

    /// Adds a dated bullet to the file's notes.
    pub fn remember(self, note: &str) {
        let clean = note.trim().replace('\n', " ");
        if clean.is_empty() {
            return;
        }
        let mut text = self.read();
        if text.to_lowercase().contains(&clean.to_lowercase()) {
            return;
        }
        if !text.ends_with('\n') {
            text.push('\n');
        }
        let day = chrono::Local::now().format("%b %-d, %Y");
        text += &format!("- {clean} ({day})\n");
        self.write(&text);
    }
}

static COMMENT: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?s)<!--.*?-->").unwrap());

/// All three files for the system prompt, without HTML comments; empty if nothing useful is in them.
pub fn prompt_block() -> String {
    let parts: Vec<String> = MemoryFile::ALL
        .iter()
        .filter_map(|file| {
            let read = file.read();
            let text = COMMENT.replace_all(&read, "");
            let text = text.trim();
            // Only headings left: nothing to remember yet.
            let has_content = text.split('\n').any(|l| !l.is_empty() && !l.starts_with('#') && !l.trim().is_empty());
            has_content.then(|| format!("<{0}>\n{text}\n</{0}>", file.file_name()))
        })
        .collect();
    parts.join("\n\n")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn remember_appends_once() {
        let _guard = crate::brain::TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let file = MemoryFile::Decent;
        file.write(file.starter());
        assert!(!prompt_block().contains("<DECENT.md>"), "starter only: nothing to remember yet");
        file.remember("Keep answers under two sentences");
        file.remember("keep answers under two sentences"); // already there
        let text = file.read();
        assert_eq!(text.matches("- Keep answers").count(), 1, "{text}");
        assert!(prompt_block().contains("<DECENT.md>\n# About HeyDecent\n\n\n\n## Notes\n- Keep answers under two sentences ("));
        assert_eq!(MemoryFile::from_key("USER"), Some(MemoryFile::User));
        file.write(file.starter());
    }
}
