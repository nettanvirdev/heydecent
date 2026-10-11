# 07 — State model & flows

One observable app-state object is the single source of truth (`AppState`); every surface renders from it. A second, separate object holds the 60 Hz cursor data (`CursorModel`) so that per-frame updates don't redraw everything else.

## 1. State

### Enums
```
Phase          = onboarding | notchSetup | intro | tour | main
OnboardingStep = welcome | source | style | hello
CharacterStyle = dreamyCloud | puffPals
PermissionStep = microphone | accessibility | screen
NotchCard      = liveInNotch | permission(PermissionStep) | allSet | showAround
NotchMode      = idle | card(NotchCard) | textMode | peek | home
VoiceState     = idle | listening | thinking | speaking
TourStep       = hear | talk | curious | draw | circle | type | oneMore
HomeRoute      = agent(id) | settings(SettingsSection)
SettingsSection= account | general | invite | voice | microphone | dictation | shortcuts | cursor | agents | integrations
HomeModal      = upgrade | newBuddy | editCharacter(id) | customConnector | whatsNew | feedback(isBug) | confirmLogout | confirmDelete | comingSoon(title)
ShortcutID     = pushToTalk | textMode | dictate | handsFree
CursorMode     = pointer | listening | thinking
AgentStatus    = done | working | idle
ArtifactKind   = brief | webHero | musicCard | notes
ChatRole       = user | agent | activity
```

### Models
```
Agent      { id, name, role, summary, description, palette, background, time?, unread, badge?, isSuggestions,
             status, artifacts[], messages[], nextSteps[], latestUpdate, runTime }
Artifact   { id, fileName, shortName, kind }
ChatMessage{ id, role, text, artifact?, meta? }
Suggestion { agentName, palette, source, title, body }
```

### AppState fields (defaults)
| Group | Fields |
|---|---|
| Phase | `phase` onboarding, `onboardingStep` welcome, `selectedSource` nil, `characterStyle` dreamyCloud, `onboardingVisible`, `onboardingFlyAway`, `signingIn` |
| Notch | `notchMode` idle, `voice` idle, `voiceLevels` [5 × 0…1], `permissionGranted` set, `permissionOpened` set, `showAccessibilityHelper`, `textInput`, `voiceReplies` false |
| Intro | `introVisible`, `introCaption` 0…4, `introProgress` 0…1 |
| Tour | `tourVisible`, `tourStep` hear, `tourCompleted` set, `tourStatus` "waiting for you...", `musicOn` true, `interviewBubbles` [], `interviewIndex`, `interviewFinished`, `interviewSpeaking`, `interviewTyped`, `heldControl`, `heldOption` |
| Home | `agents` [], `selectedAgentID` "suggestions", `homeRoute`, `profileOpen`, `previewArtifact`, `sidebarCollapsed`, `homeSearch`, `showShortcutsPopover`, `modal`, `suggestionIndex`, `acceptedSuggestions`, `chatDraft` |
| Top-right | `stackIDs` [], `stackCollapsed`, `toastAgentID`, `toastHistoryOpen` |
| Settings | `showInDock` true, `showInRecordings` true, `quickPeek` true, `speechSpeed` 1.0, `voiceName` "Cedar", `inputDevice` "MacBook Pro Microphone", `autoDetectLanguage` true, `language` "English", `languageSearch`, `cursorColor` blue, `hideCursor` false, `agentFolder` "HeyDecent default", `autoApproveUsage` false, `alwaysAllowComputerUse` false, `suggestTasks` true, `speakOnStartFinish` true, `showUpdatesBesideCursor` true, `seeLegacyAgents` false, `connectedIntegrations` set, `customConnectors` [], `integrationSearch`, `updateCheckState` 0/1/2, `micTestActive`, `shortcutLabels` map, `recordingShortcut`, `talksUsed` 0, `agentMessagesUsed` 0 |
| Live | `micLevel` 0…1 |
| Derived | `unreadCount` = agents with unread; `visibleAgents` = filtered by search; `onboardingCardSize` (see 04) |

Persisted: only `onboardingCompleted` (bool). (`-resetOnboarding` launch arg clears it.)

**Generation counter:** every multi-step timed flow captures `generation` at start and bails if it changed (prevents stale timers firing after the user moved on). Increment it when starting a new flow (talk, intro, onboarding restart).

## 2. Startup

```
start():
  if onboardingCompleted → enterMain(openHome: false)
  else → beginOnboarding()   // phase onboarding, step welcome, agents = [], show onboarding window
then apply "-scene <name>" if present (QA)
```

## 3. Onboarding → notch setup

1. Welcome **Sign in** → signingIn 0.9 s → step source.
2. Source chip → select, after 0.25 s → style.
3. Style → Continue → hello.
4. **Give me a home** → animate `onboardingFlyAway` (0.5 s) → hide window → phase notchSetup → notch card liveInNotch (spring).
5. **Let's start** → permission(microphone).
6. Microphone **Allow** → OS prompt → (granted or not) advance → permission(accessibility).
7. Accessibility **Open** → open OS accessibility settings + show drag helper + poll trust every 1 s (auto-advance when trusted). Second press (**Continue**) advances manually. Helper `✕` skips.
8. Screen **Open** → if already allowed advance; else request + open the pane; **Continue** advances.
9. → allSet. **Meet HeyDecent** → notch idle, phase intro, `startIntro()`.
Any card: `✕` / "Skip this step" = advance; "Start setup over" = beginOnboarding.

## 4. Intro (15 s)

```
startIntro():
  generation += 1; caption 0; progress 0; show intro panel (follows pointer)
  every 0.1 s: progress += 1/150; caption = floor(progress × 5)
  at 6 s spawn "shippy" (into agents + stack, unread)
  at 9 s spawn "research-buddy"
  at 15 s or Skip → finishIntro():
     hide card; ensure both spawned; notch card showAround; after 0.6 s showToast("shippy")
Show me → toast hidden, notch idle, startTour()
```

## 5. Tour

```
startTour(): phase tour; step hear; tourCompleted = {}; status "waiting for you..."; show window; start mic monitor
Continue → next step; Back → previous; Skip demo → finishTour()
On entering curious the first time → startInterview(). On leaving type with the text box open → close it.
finishTour(): hide window; clear annotation; onboardingCompleted = true; enterMain(openHome: true);
              after 0.8 s cursor says "(^_^)v hold control + option and i'll help you with anything" (hold 5 s)
enterMain(openHome): phase main; add every demo agent not yet present (keep demo order);
              stackIDs = unread agents; if openHome → Home on Suggestions; stop mic monitor
```

### Interview (step 3)
```
startInterview(): speakBubbles([intro 1, intro 2, intro 3, question 1])
speakBubbles(lines): interviewSpeaking = true; voice speaking;
   append one bubble every 0.9 s (keep last 5); when done: speaking false, voice idle, then()
answer (hold keys and release, click the answer button, or type + Enter):
   clear bubbles; voice thinking 0.8 s; then
   if more questions: speakBubbles([ack[i], question[i+1]])
   else: speakBubbles([4 closing lines]) → interviewFinished, step done, spawn build-desk, market-radar, vibe-lab
```

## 6. Voice pipeline (simulated)

```
pushToTalkBegan():   // keys down
  allowed only in tour/main (not during interview speaking/finished, not on step 7)
  generation += 1; clear annotation; begin ink trail; cursor mode listening; voice listening; status "listening..."; mic on
pushToTalkEnded():   // keys up
  stroke length = endStroke(); circle = length > 140
  main: talksUsed += 1; stop mic unless mic test
  think(1.0 s: voice thinking, cursor spinner, status "thinking...") then by context:
    tour.talk   → speak("nice to meet you, tanvir (^‿^)") → step done, status "nice! hit continue"
    tour.curious→ answer interview with the demo answer
    tour.draw   → speak("found something. watch this (ˆ▽ˆ)") → draw annotation around the progress dots → step done
    tour.circle → circle ? speak("nice circle! …") → step done : speak("try drawing a little loop …")
    other tour  → speak("i heard you! hit continue when you're ready (^_^)")
    main        → circle ? speak("got it. that circled bit looks like a good place to start (ˆ▽ˆ)") : speak(next main reply)
speak(text): voice speaking; cursor pointer; stream bubble (0.11 s/word, hold 3.5 s); after stream + 0.4 s → voice idle
```
With a backend: listening = stream mic to speech-to-text; thinking = send transcript (+ screenshot / circled region) to the model; speaking = TTS playback (drive the speaking bars with output level) while streaming the reply into the bubble.

## 7. Text mode

```
controlDoubleTapped(): only tour/main. If text box open → close. If Home/peek open → ignore. Else open (focus the field).
  On tour step type: mark done; after 0.4 s cursor says "found it. that box is always a double-tap away (ˆ▽ˆ)"
submitText(): close; generation += 1; talksUsed += 1 (main); think →
  text contains draw/show/where/point/circle → speak("here! watch this (ˆ▽ˆ)") then draw the demo annotation (06 § 4)
  else → speak(next main reply)
```

## 8. Hotkey detection (modifier-only, no regular key)

Listen to modifier-change events both locally and globally:
- **Push-to-talk:** begins when the held modifiers are **exactly** Control + Option (Mac) and wasn't already active; ends as soon as that's no longer true.
- **Double-tap Control:** a "tap" = Control pressed from *no modifiers* and released within 0.30 s with no other key pressed in between. Two taps with ≤ 0.40 s between the first release and the second release → `controlDoubleTapped()`. A Control press that comes from releasing another modifier (e.g. letting go of Option after a push-to-talk) is not a tap.
- **Shortcut recording** (Settings › Shortcuts › Change): while recording, accumulate every modifier pressed; when all are released, store the accumulated set as the new label (display only in the demo).
- Also mirror `heldControl` / `heldOption` for the key caps in the tour.

## 9. Home navigation

- Notch click (idle/peek, main) → Home on the first unread Buddy else Suggestions. Peek row → that Buddy. Dock icon click → same.
- `selectAgent(id)`: clears preview & profile, route = agent(id); for real Buddies also marks read, removes from stack, hides its toast.
- `openSettings(section)`: opens Home if needed, route = settings(section).
- `closeHome()`: clears modal and popover, notch idle (spring 0.36 / 1.0).
- Suggestions: No → next; Yes → mark accepted, Buddy working + message, cursor bubble, agentMessagesUsed += 1, next; badge = 3 − accepted.
- Chat send: user message + "Working on it…" activity, status working; after 1.6 s replace activity with an agent reply, status done.

## 10. Top-right

- `showToast(id)`: history closed; slide in. `dismissToast()`. `markRead(id)`: unread false, remove from stack.
- Stack avatar click toggles its toast. Toast Open → Home on that Buddy; file → Home + preview; suggested chip → Home + send; Type… → text mode; Follow up → cursor hint bubble.

## 11. Settings side effects

| Setting | Effect |
|---|---|
| Show in Dock | app activation policy regular ↔ accessory (Windows: show/hide taskbar button) |
| Show in screen recordings | every window's capture sharing on/off (Windows: `SetWindowDisplayAffinity(WDA_EXCLUDEFROMCAPTURE)`) |
| Quick peek | enables hover-to-peek; off → hover does nothing, click opens Home |
| Cursor color / Hide | companion cursor color / visibility |
| Replay the welcome tour | close Home, phase intro, startIntro() (keeps existing Buddies) |
| Log out | clear onboardingCompleted, close Home, after 0.4 s beginOnboarding() |
| Quit | terminate |
| Check for updates | state 1 for 1.4 s → 2 ("You're up to date.") → 0 after 3 s |
| Test microphone | micTestActive for 6 s (meter uses live mic level) |
| Agent folder | system folder picker; shows the chosen folder name |
| Files & Folders | opens the OS privacy page |

## 12. The 60 Hz tick

Every frame:
1. For each interactive panel set "ignore mouse" = pointer not inside its interactive rects (notch shape rect; stack + toast rects; onboarding card rect).
2. Only allow the notch panel to take keyboard focus in Home / text mode.
3. Update the companion cursor (follow / flight / ink).
4. Move the intro card toward the pointer (unless hovered).
5. Hover-to-peek logic (05 § 9).
6. Every 4th frame: recompute `voiceLevels`; if no real mic, simulate `micLevel` (random 0.25–0.85 while listening / on the hear step / mic test, else decays to 0).

Plus a global mouse-down monitor: click outside the notch rect closes Home / text mode / peek.

## 13. QA scenes (`-scene <name>`)

`welcome source style hello live perm-mic perm-ax perm-screen allset intro around tour1…tour7 main badge listening thinking speaking textmode peek toast draw draw-buddies home chat shippy preview profile upgrade newbuddy editcharacter shortcuts-popover ax-helper settings-<section>`

Extra QA flags: `-ptt` (simulates holding the talk keys from 1.5 s to 3.0 s after launch), `-doubletap` (simulates a Control double-tap at 1.5 s), `-resetOnboarding`.
