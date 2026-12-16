<p align="center">
  <img src="apps/docs/assets/app-icon-1024.png" width="120" alt="HeyDecent app icon">
</p>

<h1 align="center">HeyDecent</h1>

<p align="center">
  A tiny AI buddy that lives at the top of your screen.<br>
  Hold two keys, talk, and it answers beside a small floating cursor.
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT license"></a>
  <img src="https://img.shields.io/badge/macOS-27%2B-black" alt="macOS 27 or later">
  <img src="https://img.shields.io/badge/Windows-10%20%7C%2011-0078D4" alt="Windows 10 and 11">
</p>

HeyDecent sees your screen when you ask it something. It can point at things, draw on them, or do the clicking and typing for you. There are two native apps: SwiftUI on macOS, and Rust with [Slint](https://slint.dev) on Windows.

There is no HeyDecent server and no account. You bring your own API keys, and the app calls each provider directly. Without keys it runs on built-in demo replies, so you can try the whole interface first.

## What it does

- **Talk:** hold the keys, speak, let go. The reply appears in a bubble and, with a voice key, is spoken.
- **Type:** double-tap Control for a text box that drops out of the notch.
- **Draw and point:** it circles, underlines, highlights and labels what it's talking about. You can also circle something yourself and ask about it.
- **Control:** it can click, type, scroll and open apps. You choose between off, ask first, and automatic (asks only for risky steps). Esc stops it.
- **Dictate:** hold the dictation keys to type by voice in any app.
- **Tools and skills:** connect MCP servers (URL or local command), OpenAPI specs and skill folders.
- **Memory:** it keeps conversations and notes in plain files on your computer, which you can edit.

## Quick start

There are no prebuilt downloads yet, so you build it yourself.

```bash
git clone https://github.com/nettanvirdev/heydecent.git
cd heydecent
```

### macOS

You need macOS 27 or later and Xcode 27 or later.

1. Open `apps/heydecent-macos/heydecent.xcodeproj`.
2. Under **Signing & Capabilities**, pick your own team.
3. Press **⌘R**.

Full guide, with permissions and troubleshooting: [macOS setup](apps/heydecent-macos/README.md).

### Windows

You need Windows 10 (2004 or later) or Windows 11, [Rust](https://rustup.rs) 1.88 or later, and the Visual Studio C++ build tools.

```bash
cd apps/heydecent-windows
cargo run --release
```

Full guide: [Windows setup](apps/heydecent-windows/README.md).

## API keys

All of them are optional. Add them in **Settings → Models & Keys**.

| Key | What it adds | Without it |
| --- | --- | --- |
| [Anthropic](https://console.anthropic.com/settings/keys) | Real answers from Claude | Demo replies |
| [ElevenLabs](https://elevenlabs.io/app/settings/api-keys) | A spoken voice | Replies as text only |
| [Groq](https://console.groq.com/keys) | Whisper speech recognition | The system's own speech recognition |

Providers bill you for what you use.

## Shortcuts

| | macOS | Windows |
| --- | --- | --- |
| Talk | hold ⌃ ⌥ | hold Ctrl + Alt |
| Type | double-tap ⌃ | double-tap Ctrl |
| Dictate | hold ⌃ fn | hold Ctrl + Win |
| Hands-free dictation | ⌃ fn twice, once more to stop | Ctrl + Win twice, once more to stop |
| Stop it while it's controlling the computer | Esc | Esc |

## Privacy

- **Keys** are stored in the macOS Keychain or Windows Credential Manager, and each is sent only to its own provider.
- **Anthropic** gets your question, the conversation, and a screenshot of the display your pointer is on.
- **ElevenLabs** gets the text of replies to speak. **Groq** gets your recorded speech, if you choose it.
- **Windows speech recognition** uses Microsoft's online service. The macOS recognizer runs on the device.
- **Tools you add** get whatever HeyDecent sends them to answer you, so only add ones you trust.
- **Conversations, memory and settings** stay on your computer. The setup guides list the folders.

## Repository

| Path | What's there |
| --- | --- |
| [`apps/heydecent-macos`](apps/heydecent-macos/README.md) | macOS app (SwiftUI and AppKit, no third-party packages) |
| [`apps/heydecent-windows`](apps/heydecent-windows/README.md) | Windows app (Rust and Slint) |
| [`apps/docs`](apps/docs/README.md) | Design tokens, components, screens, motion, flows, and how the assistant works |

Background agents ("Buddies") are unfinished and hidden. Launch with `-buddies` to see them.

## Contributing

Bug reports and pull requests are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md), and report security problems privately as described in [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE) © 2026 [Tanvir Ahamed](https://github.com/nettanvirdev)

Third-party libraries keep their own licenses. The Windows app is made with [Slint](https://slint.dev), which has its own [license options](https://slint.dev/pricing) to check before you distribute a build.
