# 01 — Product overview

## What it is

HeyDecent is a tiny AI buddy that lives in the screen's notch. You talk to it by **holding two keys** (Control + Option on Mac), it answers in a **speech bubble next to a little floating cursor**, it can **see your screen and draw on it** (circle + arrow + label), you can **circle anything with the mouse and ask about it**, and it runs background helpers called **Buddies** that do longer tasks (research briefs, landing page drafts, plans) and report back.

Visually it is dark, glossy and soft: near-black panels with hairline rims, candy-gloss light-blue capsule buttons with a white specular highlight, peach chat bubbles, pastel cloud characters with `^ ^` eyes, and colored glows (blue, mint, magenta, orange).

## Surfaces (windows) — everything that appears on screen

| Surface | What it is | Takes clicks? | Z-order |
|---|---|---|---|
| **Notch** | Black shape flush with the top edge, centered on the hardware notch. Idle = exactly the notch. Expands into: voice "wings", unread badge, setup cards, text box, hover peek list, and the Home window. | Only inside its current shape | Above the menu bar / everything except overlay |
| **Overlay** | Full-screen transparent layer: floating companion cursor, its speech bubble, freehand stroke, drawn annotations. | Never (fully click-through) | Topmost |
| **Top-right panel** | Docked stack of Buddy avatars on the right edge + the "Done" toast card. | Only on avatars / toast | Above normal windows |
| **Onboarding window** | Centered floating card for the welcome flow and the 7-step tour. | Only on the card | Floating |
| **Intro video card** | Small floating video card that follows the pointer during the founder intro. | Yes (Skip) | Above normal windows |
| **Accessibility helper** | Floating "I'm HeyDecent — drag me into the list above" card pinned over System Settings. | Yes (drag) | Above System Settings |

There is **no normal app window**. The app shows in the Dock by default (togglable) with a standard menu bar (`HeyDecent  Edit  View  Window  Help`, ⌘, opens Settings).

## App phases

```
onboarding ──▶ notchSetup ──▶ intro ──▶ tour ──▶ main
(window)       (notch cards)  (video)   (7 steps)  (everyday)
```

1. **onboarding** — centered card: Welcome ("Get started"; no accounts) → "Hi there." → "Give me a home" (card flies up into the notch). The mascot is always Dreamy Cloud. *(The original also had sign-in, "How'd you find this?" and a style picker; HeyDecent dropped them. A2/A3 in 04-screens are kept for reference only.)*
2. **notchSetup** — notch cards: "I live in your notch now" → permissions (Microphone, Accessibility, Screen) → "All set" → Meet.
3. **intro** — founder video card follows the pointer with caption bubbles; two Buddies (Shippy, Research Buddy) spawn into the right-edge stack; ends with notch card "Okay, let me show you around" + Shippy "Done" toast.
4. **tour** — 7 dots: hear (mic test) → talk (hold keys) → curious (4-question voice interview, spawns 3 Buddies) → draw → circle → type (double-tap ⌃) → one more thing → Show me.
5. **main** — notch idle (with unread badge), hover = peek, click = Home, hold keys = talk, double-tap ⌃ = text box, Buddies report via toasts.

Completing the tour stores `onboardingCompleted = true`; next launch goes straight to **main**. Settings → General → "Replay the welcome tour" restarts from the intro. Account → Log out returns to the welcome screen.

## Naming

| Concept | UI name | Code constant |
|---|---|---|
| Product | HeyDecent | `Brand.name` |
| A background agent | Buddy | `Brand.agent` |
| Plural | Buddies | `Brand.agents` |
| Character style 1 | Dreamy Cloud | `CharacterStyle.dreamyCloud` |
| Character style 2 | Puff Pals (original characters) | `CharacterStyle.puffPals` |
| Version string | 1.0.0 (1) | `Brand.version` |

## Source map (macOS reference implementation)

Repo layout: `apps/heydecent-macos/` (Xcode project), `apps/docs/` (this folder), `apps/heydecent-windows/` (the Windows app goes here).

```
apps/heydecent-macos/heydecent/
  heydecentApp.swift          entry point + AppDelegate
  App/
    AppState.swift            all state + every flow (single source of truth)
    CursorModel.swift         companion cursor, speech bubble, stroke, annotation
    InputMonitor.swift        modifier-key monitor (push-to-talk, ⌃ double-tap) + MicMonitor
    WindowRegistry.swift      creates all panels, click-through, 60 Hz tick, hover, notch metrics
    Models.swift              Agent, Artifact, ChatMessage, Suggestion, SettingsSection, voices, languages
    DemoData.swift            all demo content
    DemoScenes.swift          -scene <name> launcher for QA
  Design/  Theme, Buttons, Components, Mascots, BrandIcons
  Notch/   NotchShape, NotchRootView (wings, cards), TextModeView, PeekView
  Home/    HomeContainer (sidebar), SuggestionsView, AgentDetailView (chat, profile), ArtifactViews, HomeModals
  Settings/ SettingsView (sidebar), SettingsPages (10 pages)
  Onboarding/ OnboardingRootView (phase A), TourView, IntroAndHelperViews
  Overlay/ CursorOverlayView
  TopRight/ TopRightView (stack + toast)
```
