//! Folds older lines of the main conversation into a running summary, so every turn stays fast
//! (Compactor.swift). The last few exchanges always stay word for word; facts are kept in their own section.

use super::sessions::{ChatEntry, ChatSession, Role, store};
use super::{BRAND, LlmEvent, LlmMessage, LlmRequest, Speed, anthropic, settings};
use std::collections::HashSet;
use std::ops::RangeInclusive;
use std::sync::atomic::{AtomicBool, Ordering};

static RUNNING: AtomicBool = AtomicBool::new(false);

pub const PERCENT_RANGE: RangeInclusive<f64> = 2.0..=80.0;

pub fn running() -> bool {
    RUNNING.load(Ordering::SeqCst)
}

/// Compact when the prompt passes this share of the model's context window (`memory.compactPercent`).
pub fn threshold_tokens() -> u64 {
    let s = settings::get();
    (f64::from(s.brain_model().context_window) * s.compact_percent / 100.0) as u64
}

/// The prompt size: what the API reported last turn, or a rough count before the first turn.
pub fn prompt_tokens(session: &ChatSession) -> u64 {
    if let Some(reported) = session.last_prompt_tokens {
        return reported;
    }
    let chars: usize = session.live().iter().map(|e| e.wire.chars().count()).sum::<usize>() + session.summary.chars().count() + 6000;
    (chars / 4) as u64
}

pub fn should_compact(session: &ChatSession) -> bool {
    !running() && session.live().len() > 8 && prompt_tokens(session) > threshold_tokens()
}

/// Folds all but the last `keep` lines of the main session into its summary (blocking; run it on a worker
/// thread). Returns false if there was nothing to fold or the brain couldn't be reached (nothing is lost then).
pub fn compact_main(keep: usize) -> bool {
    let main = store().main();
    let live = main.live();
    if live.len() <= keep || RUNNING.swap(true, Ordering::SeqCst) {
        return false;
    }
    let done = compact(&main, &live[..live.len() - keep]);
    RUNNING.store(false, Ordering::SeqCst);
    done
}

fn compact(main: &ChatSession, fold: &[&ChatEntry]) -> bool {
    let transcript = fold
        .iter()
        .map(|e| {
            let who = if e.role == Role::User { "User" } else { BRAND };
            format!("{who} ({}): {}", e.date.local().format("%b %-d, %-I:%M %p"), e.text)
        })
        .collect::<Vec<_>>()
        .join("\n");
    let previous = if main.summary.is_empty() { "(none yet)" } else { main.summary.as_str() };
    let prompt = format!("<previous_summary>\n{previous}\n</previous_summary>\n\n<new_lines>\n{transcript}\n</new_lines>");

    let s = settings::get();
    let model = anthropic::models().find(|m| m.speed == Speed::Fastest).unwrap_or(s.brain_model());
    let request = LlmRequest::new(model.id, instructions(), vec![LlmMessage::user(prompt)], 1500);
    let mut summary = String::new();
    let result = anthropic::stream(&request, s.key("anthropic").as_deref(), &AtomicBool::new(false), &mut |e| {
        if let LlmEvent::Text(t) = e {
            summary += &t;
        }
    });
    let summary = summary.trim().to_owned();
    if result.is_err() || summary.is_empty() {
        return false;
    }
    let folded: HashSet<&str> = fold.iter().map(|e| e.id.as_str()).collect();
    let count = fold.len();
    store().update_main(|session| {
        session.summary = summary;
        session.compactions += 1;
        for e in session.entries.iter_mut().filter(|e| folded.contains(e.id.as_str())) {
            e.compacted = true;
        }
        session.last_prompt_tokens = None;
        session.entries.push(ChatEntry::new(Role::Note, format!("Compacted {count} earlier messages into memory"), ""));
    });
    true
}

fn instructions() -> String {
    format!(
        "You keep the memory of an ongoing conversation between a user and {BRAND}, a voice assistant that lives on their PC and can see their screen. Merge the previous summary and the new lines into one updated summary that replaces both.

Keep: facts about the user (name, work, projects, preferences, people, tools they use), decisions and conclusions, things promised or left open, and specifics they might refer back to later (\"that error\", \"the second option\", file names, numbers, links). Drop greetings, small talk and repetition. Never invent anything. Refer to the user by name or as \"they\"; never guess anyone's pronouns.

Write plain Markdown with exactly these sections:
## Facts
## What we talked about
(short bullets, oldest first, each with its day)
## Open threads
Stay under 600 words. Write it as notes, not as a reply to anyone."
    )
}
