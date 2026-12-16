# HeyDecent for macOS

The macOS app, written in SwiftUI and AppKit. It has no third-party packages, so there is nothing to install besides Xcode.

## Requirements

- macOS 27 or later
- Xcode 27 or later
- An Apple ID added in Xcode → Settings → Accounts, for signing (a free one is enough to run it on your own Mac)

A Mac with a notch looks best. On a screen without one, HeyDecent draws its own at the top centre.

## Build and run

1. Open `heydecent.xcodeproj` in Xcode.
2. Select the **heydecent** target, then **Signing & Capabilities**, and change **Team** to your own.
3. If Xcode says the bundle identifier is taken, change it to something of yours, such as `com.yourname.heydecent`.
4. Press **⌘R**.

## Permissions

The setup cards ask for these on first launch. You can change them later in System Settings → Privacy & Security.

| Permission | Why |
| --- | --- |
| Microphone | To hear you while you hold the keys |
| Accessibility | For shortcuts in every app, and for clicking and typing when you ask |
| Screen Recording | To see what you're asking about. macOS may quit the app after you allow it; it reopens by itself |
| Automation | Asked once per app, the first time it controls that app (Spotify, Music, Safari) |

## API keys

Add them in **Settings → Models & Keys**. They go in your login Keychain. Without keys, the app uses demo replies. See [the main README](../../README.md#api-keys) for what each key adds.

## Where your data lives

| What | Where |
| --- | --- |
| API keys | Login Keychain, service `com.heydecent.api-keys` |
| Conversations, memory, skills, tools | `~/Library/Application Support/HeyDecent` |
| Settings | The app's UserDefaults |

## Launch arguments

Add these under Product → Scheme → Edit Scheme → Run → Arguments.

| Argument | What it does |
| --- | --- |
| `-resetOnboarding` | Start from the welcome card again |
| `-scene <name>` | Jump straight to a screen, such as `welcome`, `tour3`, `chat`, `peek` or `marks` (full list in `heydecent/App/DemoScenes.swift`) |
| `-ask "question"` | Ask a typed question at launch |
| `-mockAPI` | Use demo replies even when keys are saved |
| `-buddies` | Show the unfinished background agents |

## Tests

The tests are built into the app. Run it with `-selftest` and a suite: `all`, `providers`, `audio`, `brain`, `tools`, `agents`, `control`, `skills` or `mac`. It prints PASS and FAIL lines, then exits with 0 or 1.

```bash
HeyDecent.app/Contents/MacOS/HeyDecent -selftest all
```

To find the built app, use Product → Show Build Folder in Finder.

## Troubleshooting

- **Signing fails.** The project still has the original author's team. Pick your own in Signing & Capabilities.
- **Shortcuts do nothing.** Check that HeyDecent is on in Privacy & Security → Accessibility. If it's already on after a rebuild, remove it from the list and add it again, because macOS ties the permission to the app's signature.
- **It can't see the screen.** Turn on Screen Recording, then reopen the app.
- **There's no voice.** Speech needs an ElevenLabs key. Settings shows the reason if a voice fails.

## Code map

| Folder in `heydecent/` | What's there |
| --- | --- |
| `App/` | App state and flows, input monitoring, windows, QA scenes |
| `Brain/`, `Providers/`, `Audio/` | Claude, voices, speech recognition, and the in-process mock APIs |
| `Control/` | Clicking, typing, scripting and file tools |
| `Tools/`, `Skills/` | MCP servers, OpenAPI specs, skills |
| `Sessions/`, `Agents/` | Conversations, memory, background agents |
| `Notch/`, `Overlay/`, `Onboarding/`, `Settings/`, `Home/`, `TopRight/`, `Design/` | The interface |

[How the assistant works](../docs/10-brain-and-providers.md) explains the voice turn, the providers and how to add one.
