# HeyDecent — design & build docs

Everything needed to rebuild HeyDecent (a notch-dwelling AI buddy with a floating cursor, voice push-to-talk, on-screen drawing and background "Buddies") on another platform — written so you can hand this folder to Claude and say *"build the Windows app from apps/docs/"*.

The macOS app in this repo (`apps/heydecent-macos/`, SwiftUI + AppKit; open `heydecent.xcodeproj`) is the reference implementation. Every value here was taken from that code or measured from the original captures.

## Read in this order

| # | File | What's in it |
|---|---|---|
| 1 | [01-product-overview.md](01-product-overview.md) | What the product is, every surface, the app phases, naming |
| 2 | [02-design-tokens.md](02-design-tokens.md) + [design-tokens.json](design-tokens.json) | Colors, type, radii, spacing, shadows, materials |
| 3 | [03-components.md](03-components.md) | Every reusable control with an exact drawing recipe (candy button, toggles, key caps, bubbles, avatars, mascot…) |
| 4 | [04-screens.md](04-screens.md) | Every screen and state: size, layout, copy, buttons and what each one does |
| 5 | [05-notch-and-motion.md](05-notch-and-motion.md) | Notch geometry and shapes (path math), voice states, all animations and their timings, spring math |
| 6 | [06-cursor-overlay-and-drawing.md](06-cursor-overlay-and-drawing.md) | The floating companion cursor, speech bubble, freehand loop, drawn annotations |
| 7 | [07-state-and-flows.md](07-state-and-flows.md) | The full state model, every flow step by step, hotkey logic, timings |
| 8 | [08-demo-data-and-copy.md](08-demo-data-and-copy.md) | All demo data and every string of UI copy |
| 9 | [09-windows-port-guide.md](09-windows-port-guide.md) | **How to build it on Windows**: stack choice, window types, hotkeys, permissions, API mapping, project layout, build order, QA checklist |
| 10 | [10-brain-and-providers.md](10-brain-and-providers.md) | **The real brain**: provider contracts (brain / voice / ears), keys in the keychain, the voice-turn pipeline, reply + pointing format, model settings, mocks, latency, QA hooks |
| — | [heydecent-teardown.md](heydecent-teardown.md) | Original teardown of the product this was modelled on (flow notes from the captures) |

## Folders

- `assets/` — the app icon (`app-icon-1024.png`: the bird shared with the Windows app, on a white rounded square) and the script that draws it (`render-bird-icon.swift`, CoreGraphics vectors; port the drawing steps to any 2D API).
- `reference/original/` — the original product captures (downscaled). `detail_*.jpg` are full-resolution crops of specific parts (notch, buttons, toast, sidebar, etc.). `video_*.jpg` are frames from the notch video. `photo_*.jpg` are phone photos.
- `reference/clone/` — screenshots of this app, taken during QA and checked against the originals. Use these as the visual target; numbering follows the flow.

## Conventions used in these docs

- **Units are points (pt)** = device-independent pixels. On Windows, 1 pt = 1 DIP (WPF/WinUI unit). At 200% scaling 1 pt = 2 physical px.
- Coordinates are **top-left origin** unless stated.
- Colors are sRGB hex. `rgba(255,255,255,0.12)` style means white at 12% opacity.
- "Candy" = the glossy, aqua-style light-blue capsule look used for primary buttons.
- `Brand.name` = "HeyDecent", `Brand.agent` = "Buddy", `Brand.agents` = "Buddies". All copy uses these; change them in one place.

## Prompt to start the Windows build

> Read every file in `apps/docs/` (start with `README.md`, then `09-windows-port-guide.md`). Build the Windows app described there in `apps/heydecent-windows/`, with demo data only (no backend). Match `reference/clone/` screenshots. Follow the build order and QA checklist in the port guide. Implement the `-scene <name>` launch argument so each screen can be opened directly for verification.
