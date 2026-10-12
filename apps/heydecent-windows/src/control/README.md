# src/control

The Mac app's PC control ported to Windows (Control/ComputerControl.swift, MacBasics.swift, BackgroundControl.swift,
Brain/ScreenCapture.swift, Brain/MarkSnapper.swift). Pure Rust on Win32/WinRT through `windows` and `windows-sys`;
no Slint types, no extra crates.

## API

```rust
let control = Arc::new(control::Control::new(scale /* overlay DPI scale, 1.5 at 150% */, control::Hooks {
    // Optional: ask "OK to press alt+f4?" in the UI and block until answered. None (or no answer within
    // control::APPROVAL_TIMEOUT, 60 s) falls back to the Mac's flow: the brain asks out loud, a "yes" next turn approves.
    approve: Some(Arc::new(|what: &str| ui_confirm(what))),          // -> Option<bool>
    // Optional: the companion cursor flies over (Act), pulses (Pulse) and lets go (End). Overlay coordinates.
    cue: Some(Arc::new(|cue: control::Cue| { slint::invoke_from_event_loop(move || show(cue)).ok(); })),
}));
control.set_scale(new_scale);                     // the overlay's monitor DPI changed

control.screenshot(&loop_points) -> Option<Shot>  // capture + finalize; loop in overlay points, may be empty
control::capture::grab(scale) -> Option<Raw>      // talk keys down: take the raw capture early …
control::capture::finalize(raw, &loop_points)     // … talk keys up: downscale, draw the loop, close-up, JPEG
control.snap(&tag, &shot) -> PointTag             // before drawing a BrainEvent::Mark (blocking, off the UI thread)

control.begin_turn(text, shot) -> (Vec<ToolDef>, Option<String>)  // tools + TurnTools::control
control.call(name, &input) -> ToolResult           // one win__ tool, blocking
control.actions() -> Vec<String>                   // what it did this turn
control.latest_shot() -> Option<Shot>              // the screen after the last action
control.is_acting() / control.stop()               // Esc while acting: stop() then brain.cancel()
```

## Wiring into `TurnHost`

```rust
impl TurnHost for Host {
    fn screenshot(&self) -> Option<Shot> { self.control.screenshot(&self.take_loop()) }
    fn begin_turn(&self, text: &str, shot: Option<&Shot>) -> TurnTools {
        let (pc, control) = self.control.begin_turn(text, shot);
        let mut tools = self.registry.ready_tools();   // the user's tools and skill__read
        tools.extend(pc);
        TurnTools { tools, summary: self.registry.summary(), control }
    }
    fn call_tool(&self, name: &str, input: &Value) -> ToolResult {
        if name.starts_with("win__") { self.control.call(name, input) } else { self.registry.call(name, input) }
    }
    fn actions(&self) -> Vec<String> { self.control.actions() }
    fn latest_shot(&self) -> Option<Shot> { self.control.latest_shot() }
    // agent_tools(), skills(): the registry's
}
```

`begin_turn` returns no tools with Control off (`control.mode` = off), the four basic tools (`win__info`, `win__apps`,
`win__files`, `win__convert`) otherwise, and the screen tools (`win__click`, `type`, `keys`, `scroll`, `drag`, `media`,
`powershell`, `flow`, `open_app`, `look`) plus `Some(context)` when the shot can be pointed at. Settings
(`control.mode`, `control.maxSteps`, `control.moveMouse`) are read from `brain::settings` on every call.

## Threads

Everything is blocking; call it from worker threads (the brain's turn and tool threads), never the UI thread. COM is
joined as MTA on whatever thread calls in. `Control` is `Send + Sync`; its state sits behind a mutex that's never held
while acting. `Hooks` callbacks run on tool threads (`approve` on its own short-lived thread, capped at 60 s).
OCR for snapping runs on its own thread after each capture (words are ready ~80 ms later; marks drawn before that are
snapped onto controls only). `uia::press` runs Invoke on a helper thread capped at 1.5 s, since invoking a classic
button that opens a modal dialog doesn't return until the dialog closes.

Input is SendInput, so it needs a per-monitor DPI aware process (winit makes the app one): all points are physical
pixels of the primary monitor, which the overlay covers. Our own key presses carry `LLKHF_INJECTED`, so the keyboard
hook can ignore them while `is_acting()`.

## What's what

- `capture.rs`: GDI BitBlt of the primary monitor → 1280-px shot under 1.15 MP (HALFTONE StretchDIBits), the loop drawn
  in (rgb 41,115,255, round pen), a full-resolution close-up of the loop (+18 % / 24-pt margin, min 160×120, long side
  ≤ 1280), JPEG at 0.72 / 0.8 like the Mac. Our windows are excluded from capture (WDA_EXCLUDEFROMCAPTURE).
- `snap.rs`: MarkSnapper (labels, highlights, underlines, arrows snap to OCR words; taps and circles to UIA controls)
  and the screen text, read with Windows OCR (`Windows.Media.Ocr`).
- `uia.rs`: the front window's controls with ids (one cached `FindAll`), the element at a point, the focused one,
  pressing through Invoke / Toggle / SelectionItem.
- `input.rs`: clicks, drags, the wheel, shortcuts (`ctrl+shift+t`; Mac words map to Ctrl), Unicode typing, media keys.
- `apps.rs`: the front app (FileDescription of its exe, window title for Store apps), running apps (app windows),
  installed apps (`shell:AppsFolder`), opening and switching.
- `background.rs`: media sessions (`GlobalSystemMediaTransportControlsSessionManager`), Spotify `spotify:` URIs, master
  volume, PowerShell (hidden, 20 s cap, UTF-8, refuses elevation/credentials/download-and-run), Power Automate Desktop
  flows (`ms-powerautomate:/console/flow/run?workflowName=…`).
- `basics.rs`: `win__info`, `win__files` (list, find, read, info, reveal), `win__convert` (PDF pages through
  `Windows.Data.Pdf`, PDF text through OCR, images through WIC, new PDFs written by a small JPEG-page writer).
- `wic.rs`: WIC encode/decode/resize.

## Differences from the Mac

- Approvals can also be answered in the UI (`Hooks::approve`); without it, it's the Mac's spoken ask-and-yes.
- PDFs: Windows has no PDF text API, so `read`/`pdf_to_text` OCR the rendered pages (stops past the length limit);
  `merge_pdfs` writes the pages as images (said in the result: their text can't be selected).
- `.docx`/`.odt`/`.rtf` are read through .NET from PowerShell (~0.5 s), not natively.
- `find` walks the folders (4 s budget) instead of a search index.
- `play_uri` opens the item in Spotify; tracks play, playlists open on their page (the result says to click play).
- `set_volume` sets the PC's master volume, not the app's.
- Flows can't be listed (Power Automate keeps them in the cloud); `win__flow` runs one by name, output isn't returned.
- Long text is typed as Unicode keystrokes, not pasted.

## Measured (release, 1920×1080, this dev PC)

Capture + downscale + JPEG: 26 ms warm (62 ms the first time: grab 15–47 ms, downscale+encode 10–14 ms), 54 KB.
OCR of the screen (background): ~80 ms. Listing the front window's controls: ~70 ms.
