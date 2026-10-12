# HeyDecent for Windows

The Windows build of HeyDecent, written in Rust and [Slint](https://slint.dev). It matches the macOS app (`apps/heydecent-macos`, specced in `apps/docs`): the same UI and the same brain, voice, ears, tools, skills, memory and PC control, ported to Windows APIs.

The notch is drawn at the top centre of the primary monitor, on a transparent, always-on-top, click-through window. Settings, the conversation, the peek, text mode and the setup cards all grow out of it, like the Mac app's notch.

Without API keys, it runs on demo replies (an in-process stand-in for Claude) and shows replies as text. Add keys in **Settings → Models & Keys**:

| Key | What it adds |
| --- | --- |
| Anthropic | Real answers (Claude Haiku 5.5 by default) |
| ElevenLabs | The spoken voice |
| Groq | Whisper speech recognition (otherwise Windows' own, which needs **Online speech recognition** turned on in Windows' privacy settings) |

Keys are stored in Windows Credential Manager and only sent to their provider.

## Run

```bash
cargo run --release
```

| Flag | What it does |
| --- | --- |
| `-resetOnboarding` | Start from the welcome card again |
| `-scene <name>` | Jump straight to a screen for QA (see `src/scenes.rs`: `welcome`, `tour3`, `chat`, `peek`, `marks`, `settings-models`, …) |
| `-ptt` / `-doubletap` | Simulate holding Ctrl + Alt / double-tapping Ctrl after 1.5 s |
| `-ask "question"` | Ask a typed question 1.5 s after launch |
| `-mockAPI` | Use the demo replies even when keys are saved |
| `-buddies` | Turn on Buddies (agents, suggestions, the top-right stack), off by default as on the Mac |

```bash
cargo test
```

## Shortcuts

| | Windows | macOS |
| --- | --- | --- |
| Push to talk | hold **Ctrl + Alt** | hold ⌃ ⌥ |
| Text mode | double-tap **Ctrl** | double-tap ⌃ |
| Dictate (types where your cursor is) | hold **Ctrl + Win** | hold ⌃ fn |
| Hands-free dictation | tap **Ctrl + Win** twice, once more to stop | ⌃ fn twice |
| Stop it while it's clicking and typing | **Esc** | Esc |

Shortcuts can be re-recorded in Settings → Shortcuts. They come from a low-level keyboard hook (`src/platform.rs`) that never swallows a key. Right Alt is treated as AltGr and never counts toward a chord. The chord logic lives in `src/keys.rs` and is unit-tested.

## Layout

```
ui/
  tokens.slint, icons.slint   colours, fonts, motion curves, vector icons
  kit/                        buttons, controls, the notch-card look, cursor styles, bubbles
  notch/                      the notch, its cards, text mode, the peek
  home/                       the conversation, dialogs (Buddies' Home with -buddies)
  settings/                   the thirteen Settings pages and their `St` global
  onboarding/                 setup steps and the tour
  overlay.slint               companion cursor, ink, the marks it draws, its bubble
  state.slint, app.slint      the shared `S` global, the two windows
src/
  app.rs                      app state and every flow (port of AppState.swift)
  live.rs                     the assistant behind the UI: voice turns, brain events, speech in sync with the bubble
  pages.rs                    what the Settings pages and the conversation show and do
  brain/                      Claude client and demo stand-in, reply parser, prompt, sessions, memory, agents
  audio/                      microphone, speech to text, ElevenLabs and playback, dictation typing
  tools/                      MCP servers, OpenAPI specs, skills
  control/                    screen capture, PC control tools, snapping marks onto what's on screen
  cursor.rs, marks.rs         cursor follow, ink, the draw queue, mark shapes and label layout
  keys.rs, motion.rs, platform.rs, tray.rs, data.rs, scenes.rs
```

Each backend folder has its own README with its API and threading rules.

## Footprint

`heydecent.exe` is 25.5 MB as a release build (most of it is Skia; the brain, voice, tools and PC control add about 6 MB). The renderer is Skia on the CPU, so no GPU driver is loaded into the process. The microphone is only opened while it's needed, and tool servers connect in the background.

## Differences from macOS

- **Wording.** "on your PC" replaces "on your Mac", "Show in taskbar" replaces "Show in Dock", and "I live up top now." replaces "I live in your notch now.".
- **Permission cards.** The setup cards ask for **Microphone**, **Screen**, and **Start with Windows** (an HKCU Run key). They replace Mac's Accessibility step.
- **PC tools.** `win__powershell` stands in for AppleScript and `win__flow` (Power Automate Desktop) for Shortcuts. PDFs are read through OCR, since Windows has no PDF text API.
- **Ears.** Windows' speech recognition needs its online service switched on; Groq Whisper doesn't.
- **Tray icon.** It offers Open Home, Settings, Replay tour and Quit, and stands in for the menu bar extra.
- **The taskbar.** It can draw over the bottom edge of the overlay, where the Mac's menu bar can't.
