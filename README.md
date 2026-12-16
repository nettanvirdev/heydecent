# HeyDecent

A tiny AI buddy that lives in your notch: hold two keys to talk, it answers next to a little floating cursor, draws on your screen, and runs background helpers ("Buddies").

| Path | What |
|---|---|
| `apps/heydecent-macos/` | macOS app (SwiftUI + AppKit). Open `heydecent.xcodeproj` in Xcode and run. Demo data only, no backend yet. |
| `apps/docs/` | Full design + build spec (tokens, components, screens, motion, flows, copy) and the Windows port guide. Start at `apps/docs/README.md`. |
| `apps/heydecent-windows/` | Windows app (to be built from `apps/docs/`). |

Jump straight to any screen for QA: run the app with `-scene <name>` (e.g. `-scene home`, `-scene tour3`, `-scene settings-voice`). Scene list: `apps/heydecent-macos/heydecent/App/DemoScenes.swift`.

## License

[MIT](LICENSE) © 2026 [Tanvir Ahamed](https://github.com/nettanvirdev)
