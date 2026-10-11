# HeyDecent for Windows

The Windows build of HeyDecent, written in Rust and [Slint](https://slint.dev). It copies the macOS app's UI exactly (`apps/heydecent-macos`, specced in `apps/docs`). Everything runs on demo data.

The notch is drawn at the top centre of the primary monitor, on a transparent, always-on-top, click-through window. Home, the peek, text mode and the setup cards all grow out of it, like the Mac app's notch.

## Run

```bash
cargo run --release
```

| Flag | What it does |
| --- | --- |
| `-resetOnboarding` | Start from the welcome card again |
| `-scene <name>` | Jump straight to a screen for QA (see `src/scenes.rs`: `welcome`, `tour3`, `home`, `chat`, `peek`, `settings-voice`, …) |
| `-ptt` / `-doubletap` | Simulate holding Ctrl + Alt / double-tapping Ctrl after 1.5 s |

```bash
cargo test
```

## Shortcuts

| | Windows | macOS |
| --- | --- | --- |
| Push to talk | hold **Ctrl + Alt** | hold ⌃ ⌥ |
| Text mode | double-tap **Ctrl** | double-tap ⌃ |
| Dictate | hold **Ctrl + Win** | hold ⌃ fn |
| Hands-free dictation | **Ctrl + Win** twice | ⌃ fn twice |

Shortcuts come from a low-level keyboard hook (`src/platform.rs`) that never swallows a key. Right Alt is treated as AltGr and never counts toward a chord. The chord and double-tap logic lives in `src/keys.rs` and is unit-tested.

## Layout

```
ui/
  tokens.slint        brand, colours, fonts, motion curves, cloud palettes
  icons.slint         SF Symbol stand-ins as vector paths
  kit/                buttons, controls, characters, bubbles, brand marks, file art
  notch/              the notch, its cards, text mode, the peek
  home/               Home: sidebar, suggestions, chat, preview, profile, modals
  settings/           the eight settings pages (no accounts: no Account, Invite & Earn or Upgrade)
  onboarding/         setup steps and the seven-step tour
  overlay.slint       companion cursor, ink, annotations, intro video card
  topright.slint      Buddy stack and toasts
  state.slint         the shared `S` global the Rust side drives
  app.slint           ScreenWindow (overlay) and SetupWindow (acrylic card)
src/
  app.rs              the app state and every flow (port of AppState.swift)
  keys.rs             shortcut state machine
  cursor.rs           cursor follow, ink trail and annotation geometry
  motion.rs           springs and bezier curves
  platform.rs         Win32: overlay window, click-through, hook, single instance, startup
  mic.rs, tray.rs, data.rs, scenes.rs
```

## Footprint

These numbers were measured on a release build (Windows 11, 1080p).

| | |
| --- | --- |
| `heydecent.exe` | 19.4 MB (mostly Skia) |
| Private memory, idle notch | ~16 MB |
| Private memory, Home open | ~25 MB |
| CPU, idle | ~0 % |

The renderer is Skia on the CPU, so no GPU driver is loaded into the process. The microphone is only opened while it's needed: the "hear you" step, listening, and the mic test.

## Differences from macOS

- **Wording.** "on your PC" replaces "on your Mac", "Show in taskbar" replaces "Show in Dock", and "I live up top now." replaces "I live in your notch now.".
- **Permission cards.** The setup cards ask for **Microphone**, **Screen**, and **Start with Windows** (an HKCU Run key). They replace Mac's Accessibility step.
- **Tray icon.** It offers Open Home, Settings, Replay tour and Quit, and stands in for the menu bar extra.
- **Acrylic.** The setup card uses Windows acrylic. Its corners are rounded by the system at 8 px; the spec says 14 px.
- **App icon.** The icon comes from the psi project. The companion cursor is the Mac app's.
