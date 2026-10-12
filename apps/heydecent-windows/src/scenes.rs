//! Jump straight to any screen for demos and visual QA: `heydecent.exe -scene home` (macOS
//! App/DemoScenes.swift). Extra flags: `-ptt` (holds the talk keys 1.5 s → 3 s after launch),
//! `-doubletap` (a Ctrl double-tap at 1.5 s), `-ask "question"` (typed into the text box at 1.5 s),
//! `-resetOnboarding`.

use crate::app::{App, with};
use crate::cursor::Mode;
use crate::ui::{Modal, NotchCard, Voice};
use slint::Timer;
use std::time::Duration;

/// In the order of ui/settings/common.slint SettingsInfo.
pub const SETTINGS: [&str; 13] = [
    "general", "voice", "microphone", "dictation", "shortcuts", "cursor", "agents", "integrations", "models", "memory", "tools", "skills", "control",
];

pub fn apply_launch_arguments() {
    let args: Vec<String> = std::env::args().collect();
    if let Some(i) = args.iter().position(|a| a == "-scene")
        && let Some(name) = args.get(i + 1).cloned()
    {
        Timer::single_shot(Duration::from_millis(300), move || {
            with(|a| apply(a, &name));
        });
    }
    if args.iter().any(|a| a == "-ptt") {
        Timer::single_shot(Duration::from_millis(1500), || {
            with(|a| {
                a.on_key(crate::platform::Key::Ctrl, true);
                a.on_key(crate::platform::Key::Alt, true);
            });
        });
        Timer::single_shot(Duration::from_millis(3000), || {
            with(|a| {
                a.on_key(crate::platform::Key::Alt, false);
                a.on_key(crate::platform::Key::Ctrl, false);
            });
        });
    }
    if let Some(i) = args.iter().position(|a| a == "-ask")
        && let Some(text) = args.get(i + 1).cloned()
    {
        Timer::single_shot(Duration::from_millis(1500), move || {
            with(|a| a.ask_typed(&text));
        });
    }
    if args.iter().any(|a| a == "-doubletap") {
        Timer::single_shot(Duration::from_millis(1500), || {
            with(App::control_double_tapped);
        });
    }
}

pub fn apply(a: &mut App, name: &str) {
    match name {
        "welcome" => a.scene_onboarding_step(0),
        "hello" => a.scene_onboarding_step(1),
        "live" => a.scene_setup_card(NotchCard::Live, 0),
        "perm-mic" => a.scene_setup_card(NotchCard::Permission, 0),
        "perm-screen" => a.scene_setup_card(NotchCard::Permission, 1),
        "perm-startup" | "perm-ax" | "ax-helper" => a.scene_setup_card(NotchCard::Permission, 2),
        "allset" => a.scene_setup_card(NotchCard::AllSet, 0),
        "tour1" => a.scene_tour(0),
        "tour2" => a.scene_tour(1),
        "tour3" => a.scene_tour(2),
        "tour4" => a.scene_tour(3),
        "tour5" => a.scene_tour(4),
        "tour6" => a.scene_tour(5),
        "tour7" => a.scene_tour(6),
        "main" | "badge" => a.scene_main(),
        "listening" => a.scene_voice(Voice::Listening, Mode::Listening),
        "thinking" => a.scene_voice(Voice::Thinking, Mode::Thinking),
        "speaking" => {
            a.scene_main();
            a.speak("(^_^)v hold ctrl + alt and i'll help you with anything", None);
        }
        "textmode" => {
            a.scene_main();
            a.open_text_mode();
        }
        "peek" => {
            a.scene_main();
            a.peek_pinned = true;
            a.open_peek();
        }
        "toast" => {
            a.scene_main();
            a.show_toast("research-buddy");
        }
        "draw" => {
            a.scene_main();
            a.draw_photos_demo();
        }
        "draw-buddies" => a.scene_draw_buddies(),
        "marks" => {
            a.scene_main();
            a.scene_marks();
        }
        "home" => {
            a.scene_main();
            a.open_home("suggestions");
        }
        "chat" | "conversation" => {
            a.scene_main();
            a.open_chat(None);
        }
        "buddy-chat" => {
            a.scene_main();
            a.open_home("research-buddy");
        }
        "clear-history" => {
            a.scene_main();
            a.open_chat(None);
            a.s_modal(Modal::ConfirmClearHistory);
        }
        "new-task" => {
            a.scene_main();
            a.open_chat(None);
            a.s_modal(Modal::NewAgentTask);
        }
        "shippy" => {
            a.scene_main();
            a.open_home("shippy");
        }
        "preview" => a.scene_preview(),
        "profile" => a.scene_profile(),
        "newbuddy" => a.scene_modal("suggestions", Modal::NewBuddy),
        "editcharacter" => a.scene_modal("research-buddy", Modal::EditCharacter),
        "shortcuts-popover" => a.scene_popover(),
        other => {
            if let Some(section) = other.strip_prefix("settings-").and_then(|s| SETTINGS.iter().position(|x| *x == s)) {
                a.scene_main();
                a.open_settings(section as i32);
            } else {
                eprintln!("heydecent: unknown scene {other}");
            }
        }
    }
}
