# src/brain

The Mac app's brain (Brain/, Providers/, Sessions/, Agents/) ported to Rust. No Slint types; the UI drives it
through `Brain` and a `TurnHost` it implements.

## API

```rust
let brain = brain::Brain::new(host /* Arc<dyn TurnHost> */, Box::new(|event| {
    // worker thread: hop to the UI
    slint::invoke_from_event_loop(move || handle(event)).ok();
}));
brain.preconnect();                                   // talk keys went down: warm TLS to api.anthropic.com
brain.ask(text, TurnMode::Voice, drew_loop, tour_hint); // cancels any turn in flight, returns at once
brain.say("a fixed line");                            // segments without the model
brain.cancel();                                       // new turn / Esc (the host stops speech)
```

`TurnHost` (turn.rs): `screenshot()`, `begin_turn(text, shot) -> TurnTools { tools, summary, control }`,
`agent_tools()`, `skills()`, `call_tool(name, input) -> ToolResult`, and optionally `actions()` (what the PC
tools did this turn) and `latest_shot()`. `control: Some(..)` means the PC tools are on this turn (allowed
and the screen can be drawn on).

`BrainEvent`s, in order: `Thinking`, `ReplyStarted`, `Segment { id, segment }` (each sentence as soon as it
completes: `display` for the bubble, `spoken` for the voice), `Mark { utterance, tag, shot }` (draw when
sentence `utterance` starts playing, or now if it has / is None), `ToolsRunning`, `Remembered`,
`Error(message)` (show after queued speech), `Done { ok, pointed }` (wait for speech, then end the reply),
and `AgentFinished { line, .. }` from background agents (say/show `line` once idle). `turn::Bubble` reproduces
the Mac's bubble reveal from the voice's progress callbacks; `turn::reading_time` paces silent replies;
`turn::mark_color` maps mark colors.

Other entry points: `sessions::store()` (main + agent sessions; `subscribe` for change callbacks,
`streaming_reply()` for the live reply), `memory::MemoryFile`, `settings::{get, update}`,
`keystore::{key, save_key, remove_key, get, set, delete}`, `anthropic::{validate, models}`,
`brain.agents` (`AgentRunner`: `start`, `follow_up`, `stop`, `delete`, `context_lines`, `set_watching`),
`compactor::compact_main`.

## Threads

`ask` runs the turn on its own thread; tool calls run on their own threads (25 s cap, `win__` ones in order);
agents run one thread per run; session saves are debounced 400 ms on short-lived threads. The sink is called
from those threads, so the UI must wrap its work in `slint::invoke_from_event_loop`. Events from a cancelled
turn are dropped. A stalled real socket read can't be interrupted, so a cancelled stream ends at its next byte.

## Files

- `%APPDATA%\HeyDecent\settings.json`: the Mac UserDefaults keys (`providers.*`, `memory.compactPercent`,
  `agents.model`, `control.*`); unknown keys are kept.
- `%APPDATA%\HeyDecent\sessions\main.json` and `<UUID>.json`: same JSON as the Mac app.
- `%APPDATA%\HeyDecent\memory\USER.md`, `DECENT.md`, `MEMORY.md`.
- API keys: Windows Credential Manager, generic credential `<provider>.com.heydecent.api-keys` (UTF-8).

No key, or "Demo responses" (`providers.forceMock`, `-mockAPI`): every request goes to `mock.rs`, an
in-process api.anthropic.com with the real wire format and the `mock:overloaded|ratelimit|refuse|slow|error`
hooks.

## Differences from the Mac

- Platform words: PC/Windows, Ctrl + Alt, `win__` tools. The engine special-cases `win__look`, and treats
  `win__media`, `win__powershell` (was AppleScript), `win__flow` (was Shortcuts), `win__info`, `win__apps`,
  `win__files`, `win__convert` and `skill__read` as instant; the PC tools must use these names.
- Not here (host side): speech recognition and the empty-transcript lines, synthesis/playback, screen
  capture, MarkSnapper and drawing, the tool registry/MCP, skills loading, ComputerControl.
- `speakable` drops emoji with a hand range table instead of Unicode emoji properties; the parser counts
  chars where Swift counts grapheme clusters.
- The mock's demo point reply names the start button.
