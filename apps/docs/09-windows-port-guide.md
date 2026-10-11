# 09 — Windows port guide

How to build HeyDecent on Windows 10 (2004+) / Windows 11 with the same look and behavior. Read 01–08 first for *what* to build; this file covers *how* on Windows.

## 1. Recommended stack

**C# / .NET 8 + WPF**, with a thin Win32 interop layer (P/Invoke or CsWin32), **NAudio** for the microphone, and **Windows.Graphics.Capture** for screenshots.

Why WPF:
- Borderless, per-pixel-transparent, topmost windows are first-class (`WindowStyle=None`, `AllowsTransparency=True`, `Background=Transparent`, `Topmost=True`).
- Click-through is one extended style (`WS_EX_TRANSPARENT`) you can toggle every frame.
- Vector drawing (`StreamGeometry`, `DrawingContext`), gradients, `DropShadowEffect`, `BlurEffect`, and a per-frame hook (`CompositionTarget.Rendering`) cover every visual in this design.
- Global keyboard hooks and the DWM/backdrop APIs are easy to reach from C#.

Alternatives: **WinUI 3** (better native Mica/Acrylic, but custom-shaped transparent windows are awkward); **Electron/Tauri** (fastest UI iteration; transparency + `setIgnoreMouseEvents(true, {forward:true})` work, but you need a native module for the low-level keyboard hook and it is heavier). The rest of this guide assumes WPF; the mapping tables still apply to the others.

## 2. Platform mapping

| macOS (reference) | Windows |
|---|---|
| Hardware notch at top-center | **Virtual notch**: the same black shape, 185 × 32 DIP, centered at the top edge of the primary monitor (or the monitor with the pointer — pick one and keep it). Always visible, always on top. |
| Menu bar app + Dock icon | **Tray icon** (NotifyIcon) with menu: Open Home, Settings, Replay tour, Quit. "Show in Dock" → "Show in taskbar" (a hidden owner window with/without taskbar button). |
| `NSPanel` borderless, non-activating | `Window` with `WindowStyle=None`, `ShowInTaskbar=False`, `ShowActivated=False`, ex-styles `WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE` (+ `WS_EX_LAYERED` implied by `AllowsTransparency`). |
| `ignoresMouseEvents` | Toggle `WS_EX_TRANSPARENT` via `SetWindowLongPtr(GWL_EXSTYLE)` each frame from the hit rect (only when it changes). |
| Window level above the menu bar | `Topmost=True` + `SetWindowPos(HWND_TOPMOST, …, SWP_NOMOVE|SWP_NOSIZE|SWP_NOACTIVATE)`; re-assert every ~1 s (the taskbar and other topmost apps compete). Order: notch < top-right < overlay. |
| `NSVisualEffectView` behind-window blur | DWM backdrop: Win 11 22H2+ `DwmSetWindowAttribute(hwnd, DWMWA_SYSTEMBACKDROP_TYPE=38, DWMSBT_TRANSIENTWINDOW=3)` (Acrylic) with `DWMWA_USE_IMMERSIVE_DARK_MODE=20` = 1 and `DWMWA_WINDOW_CORNER_PREFERENCE=33` = `DWMWCP_ROUND`; Win 10: `SetWindowCompositionAttribute` with `ACCENT_ENABLE_ACRYLICBLURBEHIND` (gradient color = tint). See § 5. |
| `sharingType = .none` ("Show in screen recordings" off) | `SetWindowDisplayAffinity(hwnd, WDA_EXCLUDEFROMCAPTURE)` (Win 10 2004+); `WDA_NONE` to show. |
| Global modifier monitor | `SetWindowsHookEx(WH_KEYBOARD_LL)` on a thread with a message loop. No permission prompt. |
| Mouse position at 60 Hz | `GetCursorPos` in the frame tick (physical px → divide by the monitor's DPI scale for DIPs). Click-outside: `WH_MOUSE_LL` (`WM_LBUTTONDOWN`/`WM_RBUTTONDOWN`) or `GetAsyncKeyState(VK_LBUTTON)` edge detection. |
| `AVAudioEngine` input tap | NAudio `WasapiCapture` (shared mode) → RMS per buffer → `level = clamp((20·log10(rms) + 50) / 40, 0, 1)`, smoothed `level = 0.6·old + 0.4·new`. |
| Microphone permission (TCC) | Windows privacy switch "Let desktop apps access your microphone". Detect by trying to open the device (error = blocked); button opens `ms-settings:privacy-microphone`. |
| Screen recording permission + ScreenCaptureKit | `Windows.Graphics.Capture` via `GraphicsCaptureItem` from `HMONITOR` (interop `IGraphicsCaptureItemInterop.CreateForMonitor`). Win 11: `GraphicsCaptureAccess.RequestAccessAsync(GraphicsCaptureAccessKind.Borderless)` to hide the yellow capture border. |
| Accessibility (AX) / computer use | **UI Automation** (`System.Windows.Automation` or FlaUI) to read controls + `SendInput` to click/type. No permission needed. (Elevated apps can't be driven unless HeyDecent is elevated / `uiAccess`.) |
| "Drag me into the Accessibility list" helper | **Not needed on Windows.** See § 7 for the replacement permission steps. |
| `NSWorkspace.open(url)` | `Process.Start(new ProcessStartInfo(url) { UseShellExecute = true })` |
| `NSOpenPanel` (folder / file) | `Microsoft.Win32.OpenFolderDialog` (.NET 8) / `OpenFileDialog` |
| `NSPasteboard` | `Clipboard.SetText` |
| `UserDefaults` | `%AppData%\HeyDecent\settings.json` |
| SwiftUI `@Observable` | `INotifyPropertyChanged` view models (CommunityToolkit.Mvvm `[ObservableProperty]`) |
| SwiftUI `spring(response, damping)` | `Spring` class (05 § 10) stepped in `CompositionTarget.Rendering` |
| `TimelineView(.animation)` / `Canvas` | `CompositionTarget.Rendering` + `DrawingVisual` / custom `FrameworkElement.OnRender` |
| `Path` / `Shape` | `StreamGeometry` (`BeginFigure`, `LineTo`, `QuadraticBezierTo`, `ArcTo`) |
| `.blur(radius: r)` | `BlurEffect { Radius ≈ 2r }` |
| `.shadow(color, radius: r, y)` | `DropShadowEffect { BlurRadius ≈ 2r, ShadowDepth = y, Direction = 270, Opacity = alpha }` |
| Black label with white 1 px text shadow (candy buttons) | `DropShadowEffect { Color=White, ShadowDepth=1, Direction=270, BlurRadius=0, Opacity=0.65 }` on the `TextBlock` |
| `.popover` | `Popup { AllowsTransparency=True, StaysOpen=False }` |
| SF Pro / SF Mono | Segoe UI Variable (Text/Display) / Cascadia Mono |
| SF Symbols | Fluent UI System Icons (MIT; e.g. `FluentIcons.Wpf`) — see § 10 |

## 3. Windows (surfaces)

| Window | Size / position | Styles | Takes focus? |
|---|---|---|---|
| **NotchWindow** | 1000 × 680 DIP, top edge at the monitor's top (y = 0, covering title bars), centered | transparent, topmost, toolwindow, noactivate; click-through except the shape rect | Only in Home / text mode: temporarily remove `WS_EX_NOACTIVATE`, call `Activate()`; restore after closing |
| **OverlayWindow** | Prefer a **small window that follows the pointer** (e.g. 420 × 260) holding the companion cursor + bubble; create a **full-monitor** overlay only while drawing ink or an annotation (see § 8 performance) | transparent, topmost, toolwindow, noactivate, **always** `WS_EX_TRANSPARENT` | Never |
| **TopRightWindow** | 340 × 760 at the monitor's top-right (work area top) | transparent, topmost, toolwindow, noactivate; click-through except stack + toast rects | No |
| **OnboardingWindow** | Exactly the card size (440 × 326 … 760 × 594), centered on the work area; resize with the spring | **Not** layered: real DWM window with Acrylic backdrop (§ 5), `WindowStyle=None`, `ResizeMode=NoResize`, `WindowChrome` with `GlassFrameThickness=-1`, `CaptionHeight=0`; drag by background (`DragMove()`) | Yes (keyboard for the tour) |
| **IntroWindow** | 380 × 280, follows the pointer (top-left = pointer + 26,24 DIP) | transparent, topmost, toolwindow, noactivate | No (Skip is clickable) |

Per-monitor DPI v2 in `app.manifest` (`<dpiAwareness>PerMonitorV2</dpiAwareness>`). Recompute placement on `SystemEvents.DisplaySettingsChanged` and `WM_DPICHANGED`.

## 4. The notch on Windows

- Draw exactly the shapes in 05 (`NotchShape`, `HomeSilhouette`) with `StreamGeometry`. Idle = 185 × 32 black with the concave ears; it sits on top of whatever is at the top-center (usually a title bar), like a Dynamic-Island pill.
- **Full-screen apps / games / presentations:** hide the notch, overlay and top-right windows while the foreground window is full screen (`SHQueryUserNotificationState` returns `QUNS_BUSY`, `QUNS_RUNNING_D3D_FULL_SCREEN` or `QUNS_PRESENTATION_MODE`; or compare the foreground window rect to the monitor rect). Show them again afterwards.
- Hover/peek/click/Home behavior is identical (05 § 9).
- Copy change: "I live in your notch now." → **"I live up top now."** (see § 9 for all copy changes).

## 5. Frosted glass on Windows (setup window)

The onboarding/tour card is real frosted glass (02 § 6 A):
1. Make the onboarding window a normal (non-layered) borderless window sized to the card.
2. Win 11 22H2+: set dark mode + `DWMSBT_TRANSIENTWINDOW` (Acrylic) + round corners (DWM radius is 8 px; acceptable — or keep it square and draw your own 14 radius if you go the layered route below). Extend the frame into the client area (`DwmExtendFrameIntoClientArea` with margins −1) and keep the WPF background transparent.
3. Win 10: `SetWindowCompositionAttribute(hwnd, WCA_ACCENT_POLICY, { AccentState = ACCENT_ENABLE_ACRYLICBLURBEHIND (4), GradientColor = 0x99131520 /*AABBGGRR*/ })`.
4. Draw the tint on top in WPF: diagonal gradient `#1F2032`@50% → `#13151F`@58% → `#0D0F19`@66%; 1 px rim gradient white 30% → 10% → 18%; **no sheen band**. DWM supplies the shadow.
5. Glass candy buttons inside it: WPF can't blur what's behind a single element cheaply — approximate with the candy gradient at 88/76/68/80% opacity + white rim gradient + top specular + soft blue glow (02 § 6). That reads the same.
- Fallback if the backdrop API is unavailable: opaque card (02 navy gradient) with the sheen.

## 6. Hotkeys on Windows

| Action | macOS | Windows default | Notes |
|---|---|---|---|
| Push-to-talk (hold) | ⌃ Control + ⌥ Option | **Ctrl + Alt** (left keys) | Ignore Right Alt (`VK_RMENU`) — it is AltGr on many layouts. Configurable. |
| Text mode | double-tap ⌃ | **double-tap Ctrl** | Same timing rules (07 § 8). |
| Dictate (hold) | ⌃ + fn | **Ctrl + Shift** | `fn` is not visible to Windows. |
| Hands-free dictation | ⌃ fn ⌃ fn | **double-tap Ctrl + Shift** | |

Implementation (`KeyboardHook`):
- `SetWindowsHookEx(WH_KEYBOARD_LL, proc, GetModuleHandle(null), 0)` on a dedicated thread running `GetMessage` loop (or the UI thread).
- In the callback only read `vkCode`, `flags` (`LLKHF_UP`), update a small modifier bitmask (LCtrl, RCtrl, LAlt, RAlt, LShift, RShift, LWin), note whether a non-modifier key went down, then `Dispatcher.BeginInvoke` the logic. Always `CallNextHookEx` (never swallow keys). Keep it < 1 ms (Windows unhooks slow hooks — `LowLevelHooksTimeout`).
- Chord rule: push-to-talk is active while held modifiers are exactly {Ctrl, Alt} (left side); ends the moment that's false.
- Double-tap rule: identical to 07 § 8 (Ctrl down from no modifiers, up within 0.30 s, no other key between; two taps within 0.40 s).
- Ctrl+Alt+Del and secure desktop are never seen — expected.
- When the foreground app is elevated, the hook still sees keys but `SendInput`/UIA into it fails unless HeyDecent is elevated.

## 7. Setup / permission steps on Windows

Keep the same 3-segment card and visuals; change what each step checks:
1. **Microphone** — "I need to hear you." / "Allow microphone access so I can listen while you hold the keys." → **Allow**: try opening the default capture device. If blocked by privacy settings, open `ms-settings:privacy-microphone` and change the button to **Continue**.
2. **Screen** — "Let me see your screen." / "So I can point at things and draw on it for you." → **Allow**: Win 11 `GraphicsCaptureAccess.RequestAccessAsync(Borderless)`; Win 10: nothing to grant (advance).
3. **Start with Windows** (replaces Accessibility) — "Want me around when you sign in?" / "I'll start quietly up top every time you log in." → **Turn on** (write `HKCU\Software\Microsoft\Windows\CurrentVersion\Run\HeyDecent`) / `✕` skips.
No drag helper is needed.

## 8. Rendering & performance

- WPF `AllowsTransparency=True` windows are composited through a software read-back (`UpdateLayeredWindow`). That's fine for the notch (≤ 1000 × 680) and the top-right panel, but **a full-screen layered window redrawn at 60 Hz is expensive**. Therefore:
  - Companion cursor + bubble: a small layered window that **moves** with the pointer (`SetWindowPos` each frame, no repaint unless the bubble/state changes).
  - Ink trail and annotations: create a full-monitor layered window only while drawing (hold keys / annotation visible), destroy it 1 s after it's empty.
  - Alternatively render the overlay with DirectComposition / Win2D (WinUI) for GPU compositing.
- Only invalidate what changes; use `CompositionTarget.Rendering` for animation and stop it when nothing animates.
- Freeze brushes/geometries (`Freeze()`) that never change.

## 9. Copy changes for Windows

| macOS copy | Windows copy |
|---|---|
| A tiny AI buddy that lives on your Mac. | A tiny AI buddy that lives on your PC. |
| I live in your notch now. | I live up top now. |
| Hold Control + Option … / hold control + option | Hold Ctrl + Alt … / hold ctrl + alt |
| Double-tap control … / tap it twice, quickly | Double-tap Ctrl … |
| Key caps `⌃ control`, `⌥ option` | `Ctrl` / `ctrl`, `Alt` / `alt` (show the word big instead of the symbol; label underneath in the small style) |
| Show in Dock — Turn off to keep HeyDecent notch only. | Show in taskbar — Turn off to keep HeyDecent up top only. |
| How HeyDecent behaves on your Mac. | How HeyDecent behaves on your PC. |
| No legacy agents on this Mac. / Your Buddies stay on this Mac. | … this PC. |
| MacBook Pro Microphone / AirPods Pro | Real WASAPI device names; first item "System default" |
| System Settings | Windows Settings |
| Safari (suggestion source) | Edge / Chrome (whatever browser the context came from) |
| Open in Preview / Show in Finder | Open / Show in File Explorer |
| Shortcut labels (`⌃ control`, `fn`) | `Ctrl`, `Alt`, `Shift`, `Win` |

## 10. Icon mapping (SF Symbols → Fluent UI System Icons)

| Use | SF Symbol | Fluent icon |
|---|---|---|
| Upgrade | sparkle / sparkles | Sparkle |
| Settings | gearshape.fill | Settings (filled) |
| Info / shortcuts | info.circle | Info |
| Close | xmark | Dismiss |
| Back / next / expand | chevron.* | Chevron Left/Right/Up/Down |
| Mic | mic.fill / mic | Mic (filled/regular) |
| Type | keyboard | Keyboard |
| Waveform | waveform | draw bars yourself (BarsGlyph) |
| Apps | square.grid.2x2 | Apps / Grid |
| Invite | gift.fill | Gift (filled) |
| Open Home / expand | arrow.up.left.and.arrow.down.right | Arrow Maximize |
| Compact view | rectangle.on.rectangle | Window Multiple |
| Sidebar toggle | sidebar.left | Panel Left |
| Search | magnifyingglass | Search |
| New Buddy | plus | Add |
| Attach | paperclip | Attach |
| Send | arrow.up | Arrow Up |
| Speak replies | speaker.wave.2(.fill) | Speaker 2 |
| Music on/off | music.note / speaker.slash | Music Note 2 / Speaker Mute |
| Play | play.fill | Play (filled) |
| Adjust | slider.horizontal.3 | Options |
| Check | checkmark | Checkmark |
| Copy | doc.on.doc | Copy |
| Folder | folder | Folder |
| Open externally | arrow.up.forward.app | Open |
| External link | arrow.up.right | Arrow Up Right |
| Link | link | Link |
| Account | person.crop.circle.fill | Person Circle |
| Dictation | character.cursor.ibeam | Text Edit Style |
| Shortcuts | command | Keyboard Shortcuts |
| Cursor | cursorarrow | Cursor |
| Agents | circle.hexagongrid.fill | Bot |
| Integrations | puzzlepiece.extension.fill | Puzzle Piece |
| Circle gesture | scribble | Draw Shape / Pen |
| Drag | hand.draw | Hand Draw |
| Friend | person.2.fill | People |
| Brand mark | (custom path) | (same custom path, 03) |

## 11. Suggested project layout

```
HeyDecent.sln
src/HeyDecent/
  App.xaml(.cs)                 single-instance, tray icon, startup, -scene parsing
  app.manifest                  PerMonitorV2 DPI
  Core/       AppState.cs  CursorModel.cs  Models.cs  DemoData.cs  DemoScenes.cs  Spring.cs  FrameClock.cs  Settings.cs
  Platform/   Win32.cs (P/Invoke)  WindowStyles.cs  KeyboardHook.cs  MouseHook.cs  MicMonitor.cs (NAudio)
              Backdrop.cs (DWM/Acrylic)  CaptureExclusion.cs  FullScreenDetector.cs  Monitors.cs (DPI, work area)  StartupRegistration.cs
  Design/     Tokens.xaml (02 as resources)  Typography.xaml
              Controls/  CandyButton  DarkCapsuleButton  WhitePillButton  IconButton  TextLink  CandyToggle  KeyCap  ShortcutKeyLabel
                         ProgressDots  SegmentedProgress  MicMeter  BarsGlyph  ThinkingDots  SpeechChip  PeachBubble  CursorBubble
                         SelectionTile  CheckBadge  SectionLabel  SettingsGroup  SettingsRow  PageHeader  SearchField  UsageRing  FlowPanel
              Shapes/    NotchGeometry  HomeSilhouette  PointerTriangle  CloudMascot  HappyEye  BrandLogo  WobblyEllipse  ArrowStroke  InkRibbon  PuffPal
              Art/       ArtifactThumbnail  ArtifactCard  DocumentPreview(brief page)  SourceIcons  IntegrationIcons
  Windows/    NotchWindow  CursorWindow  DrawingOverlayWindow  TopRightWindow  OnboardingWindow  IntroWindow
  Views/      Notch/ (Wings, SetupCards, TextMode, Peek)
              Home/  (HomeView, Sidebar, Suggestions, Chat, Preview, Profile, ShortcutsPopup, Modals/*)
              Settings/ (SettingsSidebar + 10 pages)
              Onboarding/ (Welcome, Source, Style, Hello, Tour/Step1…7, Interview)
              TopRight/ (AgentStack, AgentToast)
  Assets/     HeyDecent.ico (make from apps/docs/assets/app-icon-1024.png: 16, 24, 32, 48, 64, 128, 256)
```

## 12. Build order

1. **Foundation:** tokens, fonts, `Spring`, frame clock, `AppState` + models + demo data, `-scene` launcher, tray icon.
2. **Controls:** candy (solid + glass), dark capsule, white pill, toggle, key cap, chips, bubbles, meters, tiles, settings rows. Build a hidden "gallery" scene to eyeball them against 03.
3. **Notch window:** metrics, shape, click-through, idle → wings → badge, spring sizing, glow (overlay, not layout).
4. **Keyboard hook:** push-to-talk + double-tap; voice pipeline simulation (07 § 6); text mode.
5. **Cursor window:** follow, states, bubble streaming; drawing overlay (ink ribbon + annotation).
6. **Onboarding window** (acrylic) with steps A1–A4 and the fly-into-notch transition; setup cards B1–B5 (Windows permission steps).
7. **Intro window** (follows pointer) + top-right stack + toast.
8. **Tour** steps 1–7 incl. interview.
9. **Peek, Home** (sidebar, suggestions, chat, preview, profile, popover, modals).
10. **Settings** pages and their side effects (07 § 11).
11. Full-screen detection, DPI/multi-monitor, capture exclusion, start-with-Windows, single instance.

## 13. QA checklist (compare against `reference/clone/`)

For each `-scene`: open it, screenshot, compare with the matching file. Then:
- [ ] Idle notch is 185 × 32, black, ears visible, centered; nothing else on screen is blocked from clicks.
- [ ] Hover the notch 0.15 s → peek grows **out of the notch** (no pop); leave → collapses without bounce.
- [ ] Hold Ctrl+Alt → wings "Listening" (mint glow right end) → release → "Thinking" (magenta dots) → "Speaking" (orange bars) + streaming bubble next to the cursor → idle.
- [ ] Moving the mouse while holding draws a smooth tapered ink trail that fades within 0.6 s.
- [ ] Double-tap Ctrl → text box drops from the notch, focused; Enter replies; Esc / click outside closes. Typing "draw" → annotation circles the Buddy stack (flips left near the edge).
- [ ] Setup card is frosted (desktop visible, blurred), darker navy tint, no center flare; glass buttons have no bottom line; hero triangle is static.
- [ ] Give me a home → card shrinks up into the notch → setup card springs out.
- [ ] Intro card follows the pointer, top-left where the cursor would be; no companion cursor during the intro; Skip reachable.
- [ ] Interview: bubbles appear one by one, max 5, answering via keys / click / typing; Continue appears at the end; 3 Buddies created.
- [ ] Home grows from the notch; selected row is candy blue with black text; preview hides the sidebar; profile panel 320; modals dim the window.
- [ ] Every Settings toggle changes state; Show in screen recordings off → windows vanish from a screen recording; Show in taskbar off → no taskbar button.
- [ ] 100%, 150%, 200% scaling look identical in DIPs; second monitor doesn't break placement; full-screen video hides everything.
