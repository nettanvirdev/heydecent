# src/audio

This folder holds the voice and the ears. It ports the Mac app's `Audio/` folder and its ElevenLabs, Groq and mock providers. It has no Slint types. Everything reports through one sink, `Sink = Arc<dyn Fn(AudioEvent) + Send + Sync>`, which the UI wraps in `slint::invoke_from_event_loop`. Calls block where noted, so make those calls off the UI thread.

## API

| File | What |
| --- | --- |
| `mod.rs` | `AudioEvent`, `Sink`/`sink()`, `ProviderError` (with the Mac's `user_message`), `KeyCheck`, `level(rms)`, and `preconnect(&player, voice_key, groq_key)`, which you call as the talk keys go down. |
| `capture.rs` | `Capture::new(sink)`, `.start(device)` and `.stop()`. `.start` returns at once. `.set_consumer(...)` takes 16 kHz mono `i16` buffers. `devices()` lists microphones with `SYSTEM_DEFAULT` first. Also has `Resampler` and `wav()`. |
| `player.rs` | `Player::new(sink)`. `.say(id, spoken, display, speak_aloud, &VoiceSettings)` is `Brain.enqueue`. `.play(id, text) -> Feed` is the lower-level version: call `push(TtsChunk)` and `end()` on the feed (dropping it also ends). The player also has `.stop()`, `.warm_up()`, `.wait_idle(timeout)`, `.is_playing()`, `.output_level()` and `.set_volume()`. Helpers: `choose_voice(key, force_mock)`, `reading_time()`, and `revealed(display, chars, spoken_len)`, which gives the bubble's words. |
| `elevenlabs.rs` | `synthesize(...)` (blocking and streaming), `validate(key)`, `lookup_voice(id, key)`, `preconnect()`, `MODELS`, `built_in_voices()`, `DEFAULT_MODEL`/`DEFAULT_VOICE` and `clamp_speed`. It also keeps the broken-voice memory: `broken_message`, `mark_broken` and `retry_voice`. |
| `stt.rs` | `choose_ears(groq_picked, groq_key, force_mock)`, `prepare(&ears)`, and `listen(&ears, vocabulary, &capture, sink) -> Listening`. `Listening` has `.finish()` (blocking, returns the text), `.finish_in_background()` (emits `Final`) and `.cancel()`. Also `transcribe`, `groq_validate`, `groq_preconnect` and `drop_hallucination`. |
| `insert.rs` | `insert(text) -> bool` puts dictation at the caret. |
| `mock.rs` | The voice used in "Demo responses" mode, which is Windows' own en-US voice. |
| `winspeech.rs` | WinRT speech recognition and synthesis (private). |

Events:
- `MicLevel` and `OutputLevel` carry a level from 0 to 1, about 30 times a second, sent only when it changes.
- `Partial` carries the live transcript.
- `Final` carries the finished transcript.
- `SpeechStarted`, `SpeechProgress { id, chars }` and `SpeechDone` track each utterance.
- `VoiceBroken { provider, message }` reports a remembered failure. Show it in Settings.
- `Error` carries a message already worded for the user.

One rule for the sink: don't call the `Player` from inside it. Post to your own thread first. `stop()` waits for in-flight events, and that wait is what guarantees that nothing fires after `stop()` returns.

### A voice turn

1. **Keys down:** call `preconnect(...)`, then `capture.start(dev)`, then `listen(...)`.
2. **Keys up:** call `listening.finish_in_background()` (or `finish()` on a worker thread), then `capture.stop()`.
3. **Each reply segment:** call `player.say(next_id, spoken, display, true, &voice)`. On `SpeechProgress`, show `revealed(display, chars, spoken_len)`.
4. **Cancel:** call `player.stop()`.

## Threading

- **Capture:** cpal input runs on its own thread. The consumer and the level run inside the audio callback.
- **Player:** one thread owns the output stream and ticks every 33 ms. The tick emits all player events in order. The audio callback renders from the shared queue.
- **Synthesis and uploads:** each runs on its own short-lived worker thread. At most 2 syntheses run at once, served in arrival order (the Mac's `AsyncGate`). Playback order always follows `say` order.
- **WinRT:** the blocking `.join()` calls run on worker threads in the MTA, which `windows-rs` sets up implicitly.

## Latency

Latency here means the time from key release to the first audio.

- **Speakers:** `warm_up()` opens them at key-down and holds them for 6 s (2 s after playback ends). Bluetooth needs this.
- **Connections:** `preconnect` HEADs the ElevenLabs and Groq origins on the shared `ureq` agent, so the real request reuses a pooled TLS connection.
- **Playback start:** the audio callback picks up the first decoded chunk on its next period, which is about 10 ms on WASAPI shared mode. There's no jitter buffer, matching the Mac.
- **Synthesis:** the next sentence synthesizes while the current one plays.
- **Groq:** the clip is collected from the first captured buffer. The upload starts at release.
- **Windows recognizer:** it's compiled at launch (`stt::prepare`) and kept warm between sessions. It finalizes on `StopAsync` at release.

Measured on the dev machine (Windows 11, WASAPI shared mode at 48 kHz, debug build):

| Step | Time |
| --- | --- |
| Opening the speakers (`warm_up`) | 40–60 ms (195 ms the first time) |
| A queued chunk to "heard" on a warm device | 35–68 ms. This includes about 62 ms of device latency, which the progress events already account for, and the 33 ms tick. |
| Mock voice (system voice) to its first chunk | about 190 ms |
| Preparing the Windows recognizer | 350–560 ms, done once at launch |

The remaining cost is the network. The Mac measured about 250 ms to the first ElevenLabs byte on a warm connection, using the same endpoint and model.

To measure your machine, run `cargo test -- --ignored --nocapture speakers_start_fast_when_warm`.

## Trade-offs and what's stubbed

**On-device ears.** The default ears use `Windows.Media.SpeechRecognition` with continuous dictation and en-US (the system language as a fallback). The Mac default runs fully on device. The Windows recognizer differs in four ways:

- **It needs a privacy setting.** Windows only allows dictation when **Settings → Privacy & security → Speech → Online speech recognition** is on. Recognition may go through Microsoft's service. When the setting is off, the user gets a message saying so (error 0x80045509).
- **It ignores the chosen microphone.** It opens Windows' default input itself. `Capture` still runs alongside it for the level meter.
- **It can miss the first word.** It can't take buffered audio, so speech from before `StartAsync` finishes isn't heard. The recognizer is pre-compiled to keep this short.
- **It ignores the vocabulary.** A topic constraint can't be combined with a word list.

With a Groq key, Groq has none of these four problems.

On the dev machine the privacy switch was off. The grammar compiled, but `StartAsync` failed with 0x80045509, so the default ears don't work there until the user turns the switch on.

A fully offline fallback is possible. The SAPI desktop engine (`MS-1033-80-DESK`, under `HKLM\SOFTWARE\Microsoft\Speech\Recognizers\Tokens`) is installed, and it can take our own 16 kHz audio through `ISpStream`. It isn't built yet.

**Mock ears.** Groq's mock uses Windows' recognizer behind Groq's rules: no partials, the 0.3 s minimum and the hallucination filter. The Mac mock transcribes the uploaded WAV instead.

**Mock voice.** It's Windows' `SpeechSynthesizer`, with word boundaries turned into character timings. It falls back to a synthetic babble. It doesn't fake the HTTP layer, so the Mac mock's key hooks (`bad…`, `quota…`) aren't ported.

**Insertion.** Short text is sent as Unicode `SendInput`. Long or multi-line text is pasted with the clipboard and Ctrl+V, and the clipboard is restored afterward. Memory-backed formats are restored. GDI bitmap handles are skipped, but `CF_DIB` covers images. UI Automation is only used to refuse password fields, because `ValuePattern` would replace the whole field.

**Broken-voice memory.** It lives in `%APPDATA%\HeyDecent\voice.broken` as JSON that maps an 8-byte SHA-256 fingerprint of `provider:key` to a message. The hash is computed with BCrypt.

**No output device.** If no output device opens, a clock plays the queue silently, so text still reveals at speaking pace. When the Mac's engine fails, it releases utterances at once instead.

**Not ported:**
- `SpeechBench`.
- The ElevenLabs `/v2/voices` premade-voice listing (the Mac doesn't use it either).
- The "prefer the built-in mic over a Bluetooth headset" switch. It needs MMDevice enumerator properties that cpal doesn't expose.

Device changes are handled. The output follows the default device (cpal does this), and other stream errors reopen it. The mic switches live with `restart()`.

## Tests

`cargo test` runs the pure logic:
- resampling, WAV header and WAV parsing
- the hallucination filter, the Whisper prompt and multipart encoding
- speed clamping, the URL and the request body
- splitting JSON streams and decoding chunks (odd-byte carry, absolute and relative timings)
- ElevenLabs error mapping and fingerprints
- progress (from timings and from the estimate), reading pace and revealing words
- render and segment mapping, ordered playback with a stop that leaves nothing behind (on the device-less clock), and the gate's FIFO with its limit of 2
- voice and ears fallback, mock character timings and the synthetic babble

`cargo test -- --ignored` uses real hardware: the speakers, the system voice, the recognizer and the clipboard.
