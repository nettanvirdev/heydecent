# 10 · Brain, voice and providers

How HeyDecent actually thinks, listens and talks. The macOS app (`apps/heydecent-macos/heydecent/Providers`, `Audio`, `Brain`) is the reference. Port the same seams to Windows.

There is **no HeyDecent server**: everything runs on the user's computer. Cloud models are called directly with the user's own API keys, which live in the OS keychain. Without a key, each cloud provider talks to an in-process **mock of its API**, so every flow works offline and in demos.

## The three roles

| Role | Protocol | macOS providers today | Windows equivalent |
|---|---|---|---|
| Brain (LLM) | `LLMProvider` | Anthropic: Claude Haiku 5.5 (default), Sonnet 5.5, Opus 5.5, Fable 5.1 | Same HTTP client (Messages API over SSE) |
| Voice (TTS) | `TTSProvider` | ElevenLabs (Flash v2 default, Flash v2.5, v4 Turbo); Mac voices (`AVSpeechSynthesizer`) | ElevenLabs (same API); Windows voices: `Windows.Media.SpeechSynthesis` |
| Ears (STT) | `STTProvider` | Apple Speech (`SpeechAnalyzer` + `SpeechTranscriber`, en-US, on device) | `Windows.Media.SpeechRecognition` (offline) or a bundled whisper.cpp model |

Contracts live in `Providers/ProviderContracts.swift`:

- `ProviderInfo` holds the id, name, role, blurb, `needsKey`, key placeholder, "get a key" URL and API host.
- `LLMProvider.stream(request, key:)` yields `.text` pieces, `.refusal` and `.done(stopReason, inputTokens, outputTokens)`.
- `TTSProvider.synthesize(text, voiceID, modelID, speed, key:)` yields `TTSChunk`s. Each chunk is mono s16le PCM with a sample rate and `CharTiming`s: the start and end of each character, counted from the start of the utterance.
- `STTProvider.startSession(vocabulary:)` returns a session. Call `append(buffer)` from the audio thread, read the live transcript from `updates`, and call `finish()` for the final text.
- `key == nil` means "use the mock of this API".

**Adding a provider** means one new type conforming to the protocol, appended to `ProviderCatalog`. Settings (Models & Keys, Voice), the Keychain rows and the pipeline pick it up with no other changes. User choices are persisted in `ProviderSettings` (UserDefaults): provider per role, model per provider, voice per provider, speed, vocabulary and "demo responses".

## Keys

- **Storage:** `KeyStore` saves one generic-password Keychain item per provider (service `com.heydecent.api-keys`, account = provider id). The item is accessible when the Mac is unlocked, on this device only. On Windows use Credential Manager (`CredWrite`, `CRED_TYPE_GENERIC`, target `HeyDecent/<provider>`).
- **Display:** Settings shows only `••••` plus the last 4 characters.
- **Validation:** keys are checked before saving.
  - Anthropic: `GET /v1/models?limit=1`.
  - ElevenLabs: `GET /v1/user`.
    - A 401 with `missing_permissions` means the key works but is restricted, for example to text-to-speech only.
    - A bad key comes back as 400 or 401 with `invalid_api_key`.
- **Account failure while speaking:** if a cloud voice fails for an account reason (bad key, no credits, free tier blocked), the pipeline stops trying it for that key and speaks with the local voice. The key's status line in Settings shows why.

## A voice turn, step by step

```
⌃⌥ down ─┬─ cancel anything still speaking
         ├─ preconnect: HEAD /v1/models on the brain + voice sessions (TLS/HTTP2 warm)
         ├─ screenshot of the display under the mouse, without HeyDecent's windows (ScreenCaptureKit), long side 1280 px
         └─ mic → AudioRelay → STT session (first buffers held until the session is ready)
⌃⌥ up ───┬─ STT finish() → final transcript (empty + a drawn loop ⇒ "what's this?")
         ├─ draw the loop the user drew onto the screenshot (bright blue), JPEG q0.72
         ├─ brain.stream(system, history + [image, <context>…</context>\n\ntranscript])
         ├─ ReplyParser: text → sentence segments + point tags (as they stream)
         │    segment → TTS (≤2 synthesizing at once) → SpeechPlayer (plays in order)
         │    point  → map px → screen points → cursor flies + circles it + label
         ├─ bubble reveals the words in step with SpeechPlayer progress
         └─ when the queue drains: idle, the bubble fades after 3.5 s
```

- **Text mode** (double-tap ⌃) runs the same turn with the typed text. The reply is spoken only if the speaker toggle in the text box is on; otherwise words are revealed at reading pace.
- **Dictation** (hold ⌃fn) skips the brain. It runs on-device STT and then inserts the text at the focused cursor: Accessibility first, with paste plus ⌘V as the fallback. Tapping ⌃fn twice starts hands-free dictation and a third tap stops it.

## Reply format (the brain's side)

The system prompt (`Brain/SystemPrompt.swift`) is byte-stable so providers can cache it. Everything per-turn goes in a `<context>` block at the top of the user message:

- the time and screenshot size
- the mouse position in pixels
- the front app
- whether a loop was drawn
- voice or typed input
- the onboarding tour hint, if any

The model replies in short spoken sentences. To point at something it writes one tag:

```
[[point:X,Y,R|label]]   X,Y = center in screenshot px, R = radius px, label = 1–4 lowercase words
```

The parser:

- removes tags from what's shown and spoken
- cuts the text into sentences, or at a comma after about 48 characters for the first piece so audio starts sooner
- strips markdown
- keeps kaomoji in the bubble but not in the voice

## Model settings (Anthropic)

| Model | thinking | effort | fallbacks |
|---|---|---|---|
| `claude-haiku-5-5` | `{"type":"disabled"}` | low | none |
| `claude-sonnet-5-5` | `{"type":"between_tools"}` | low | `"default"` + `anthropic-beta: server-side-fallback-2026-07-01` |
| `claude-opus-5-5` | omitted (always thinks) | low | same as Sonnet |
| `claude-fable-5-1` | omitted (always thinks) | low | same as Sonnet |

Other request details:

- The system prompt is sent with `cache_control: ephemeral`.
- The request never includes temperature or prefill.
- Blocks are read by type, and thinking blocks are ignored.
- A `refusal` stop reason makes the bubble say it would rather not help.
- Retries: once on overload or a dropped connection, and only before any text has arrived.

## ElevenLabs

- **Request:** `POST /v1/text-to-speech/{voice}/stream/with-timestamps?output_format=pcm_24000`. Speed is clamped to 0.7–1.2.
- **Response:** a stream of JSON objects (`audio_base64` plus `alignment`). The parser accepts newline-delimited objects, back-to-back objects and keep-alive blank lines.
- **Default voices:** ten American voices (Jessica, Sarah, Laura, Bella, Matilda, River, Will, Chris, Eric, Brian). With a key, the list also includes the account's own American voices.

## Latency

These are measured on this Mac with a real key, Haiku 5.5, thinking off, and no image:

| Request | Time to first word |
|---|---|
| Warm | **~0.8 s** |
| Cold | ~1.1–1.25 s |

The full release-to-voice chain adds on-device STT finish, about 0.1–0.3 s with the new Speech framework, and the voice's first audio. That is about 0.2–0.3 s for ElevenLabs Flash (published third-party measurements) and tens of milliseconds for Mac voices. **Settings → Models & Keys → Test latency** measures the brain and voice with your keys.

## Mock APIs (`Providers/Mock`)

`MockAPI.session` is a `URLSession` whose `URLProtocol` answers `api.anthropic.com` and `api.elevenlabs.io` with the real wire formats: status codes, error JSON, SSE and the JSON stream.

- **Anthropic mock:**
  - It enforces the real per-model request rules.
  - It streams at realistic pacing.
  - When asked to find or draw something, it points at the Apple menu.
- **ElevenLabs mock:** renders real speech with a system voice.
- **Test triggers** (put them in the message text): `mock:overloaded`, `mock:ratelimit`, `mock:refuse`, `mock:slow`, `mock:error`.

## QA hooks

| Launch argument | What it does |
|---|---|
| `-selftest providers\|audio\|brain\|all` | Headless checks, printed as PASS/FAIL |
| `-mockAPI` | Use the mocks even when keys are saved |
| `-ask "question"` | A typed turn, spoken aloud, 2 s after launch |
| `-pttFile /path.aiff` | A push-to-talk turn whose audio comes from a file |
| `-latency N` | Prints brain and voice first-output times N times |
| `-buddies` | Show the hidden Buddies features |
