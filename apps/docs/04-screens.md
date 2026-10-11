# 04 — Screens

Every screen and state, top to bottom: size, layout (vertical stack with paddings unless stated), exact copy, and what every control does. Visual targets are in `reference/clone/` (file names in brackets). Original captures are in `reference/original/`.

Card = the frosted onboarding card (see 02 § Materials) unless stated. All centered text unless stated.

---

## A. Onboarding window (centered card)

The card is centered on the screen's visible area (+10 pt up). It resizes with a spring (0.45 / 0.86) between steps; step content cross-fades with a slide (insert: opacity + x +18, 0.3 s ease-out, delay 0.08; remove: opacity + x −18, 0.18 s ease-in). Clicks outside the card pass through to the desktop. The card can be dragged by its background.

### A1. Welcome — 440 × 326 [01-welcome]
- Top padding 70 → title **"Welcome to HeyDecent."** (21 Semibold) → 8 → subtitle "A tiny AI buddy that lives on your Mac." (13.5, secondary).
- 10 → hero triangle (S 34, glow 44) in a 90-high frame.
- Flexible space.
- Candy button **"Get started"** (40 high, 16.5 font, padding 24), 44 from bottom; goes straight to A4 ("Hi there."). *(The original said "Sign in with Google"; HeyDecent has no accounts.)*
- Action: shows spinner + "Signing in…" for 0.9 s, then → A2. (Real app: Google OAuth.)

### A2. How'd you find this? — 440 × 466 [02-source] *(removed from HeyDecent — reference only)*
- Top: `‹ Back` text link at leading 28, top 34 → A1.
- 18 → title "How'd you find this?" / subtitle "We're a tiny team, and knowing where you heard about us helps a ton." (horizontal padding 36).
- 22 → chip grid, rows of 3/3/3/3/1, chip spacing 8, row spacing 9:
  `Instagram Ad · Instagram · YouTube Ad` / `YouTube · TikTok · X/Twitter` / `LinkedIn · Reddit · ChatGPT` / `Claude · Google · A friend` / `··· Other`.
- Chip: height 35, padding 13, icon 18 + 8 + label Semibold 14.5, fill `#1E1F26` 85% (hover 100% + brighten), stroke white 9%; **selected:** fill `#2E3550`, stroke 1.5 `#C4D6FB`.
- Action: tapping a chip selects it and after 0.25 s advances to A3 (no Continue button).

### A3. Pick the style you like — 440 × 466 [03-style] *(removed from HeyDecent — always Dreamy Cloud; reference only)*
- `‹ Back` (→ A2), title "Pick the style you like" / "Choose a look."
- 26 → two selection tiles side by side (spacing 14, side padding 26), each height 208, radius 16:
  - **Dreamy Cloud**: three clouds — blue (w 70, x −46, y +6), green (w 70, x +46, y +6), coral (w 82, front, y −4); title Bold 15, 26 from bottom.
  - **Puff Pals**: three original pals (blue tuft, yellow front larger, green).
  - Selected tile shows the check badge. Default: Dreamy Cloud.
- Candy **"Continue"** 40 from bottom → A4.

### A4. Hi, Tanvir. — 440 × 466 [04-hello]
- 70 → "Hi, Tanvir." / "I'm HeyDecent." → 42 → hero triangle (S 40, glow 70, frame 160).
- Candy **"Give me a home"** 42 from bottom.
- Action: card **flies into the notch**: scale → 0.12, move up by 62% of the window height, fade out (0.5 s ease-in); then the window hides and the notch springs open with card B1.

---

## B. Notch setup cards (black, hanging from the notch)

Size 420 × 202 (B5 is 460 × 166). Flat top flush with the screen top, bottom radius 14, black, shadow. Expand from the idle notch with spring 0.42 / 0.78; content fades in after 0.1 s. Text: title 16 Semibold, subtitle 13 secondary, horizontal padding 30. Button: candy 38 high, 15 font, padding 24–26, 20 below the text.

Controls (B2–B4 only): top-right `···` (menu: "Skip this step", "Start setup over") and `✕` (= skip this step), 22 × 22, secondary, 8 from top, 22 from right.

### B1. Live in notch [05-notch-live]
Top padding 58 → **"I live in your notch now."** / "Need permissions to get started." → **"Let's start"** → B2 (microphone).

### B2. Permissions (3 steps) [06, 07]
Segmented progress (3 bars) at notch height + 16. Then 14 → title/subtitle → button.

| Step | Title | Subtitle | Button | Action |
|---|---|---|---|---|
| 1 Microphone | "I need to hear you." | "Allow microphone access so I can listen while you hold the keys." | **Allow** | Requests mic permission (OS prompt). Advances when answered. |
| 2 Accessibility | "I need accessibility permissions." | "Drag me into the Accessibility list." | **Open** → then **Continue** | Opens System Settings › Privacy › Accessibility, shows the drag helper (C2). Polls every 1 s; auto-advances when trusted. "Continue" advances manually. |
| 3 Screen | "Let me see your screen." | "So I can point at things and draw on it for you." | **Open** → then **Continue** | If already granted → advance. Else triggers the screen-capture prompt and opens the Screen Recording pane. |

After step 3 → B3.

### B3. All set [08-notch-allset]
58 → **"All set."** / "Turn your sound on and tap the button below." → **"Meet HeyDecent"** → notch collapses, phase = intro (C1).

### B5. Show you around (after the intro) [11-show-around-and-toast] — 460 × 166
42 → **"Okay, let me show you around"** / "I'm sorry my CEO yaps so much." → candy **"▶ Show me"** (play icon 12 Bold + text) → starts the tour (D). At the same time the Shippy toast (F2) slides in top-right.

---

## C. Intro & helpers

### C1. Founder intro video [10-intro-video]
- Panel 380 × 280, top-aligned content. **Follows the pointer**: its top-left = pointer + (26, 24) — exactly where the companion cursor would be — eased 20% per frame; clamped 12 pt inside the visible screen. Stops following while the pointer is over the card (so Skip is clickable). **The companion cursor is hidden** during the intro.
- Caption bubble on top (overlapping the video's top edge): radius 7, fill `#3D6FF2`, Semibold 13 white, padding 10 × 7, glow; text changes every ~3 s (5 captions, see 08) with a cross-fade.
- Video area 196 high, radius 12, stroke white 18%, shadow; placeholder art (warm gradient, speaker silhouette bobbing, "🔊 Our founder says hi" pill bottom-left). Replace with a real video.
- Progress bar: 3 pt `#5894F8` along the bottom edge, 0 → 100% over 15 s.
- **Skip** pill (bottom-right, black 45%, Semibold 11 white) → ends intro.
- At 6 s Shippy pops into the right-edge stack, at 9 s Research Buddy. At the end: B5 + Shippy toast.

### C2. Accessibility drag helper [09-accessibility-helper] — 440 × 160
- Pinned inside the bottom-right of the System Settings window (14 from right, 10 from bottom); if that window can't be found within 5 s, bottom-center of the screen 40 up.
- Card radius 14, fill `#1C1C1E`, stroke white 12%, shadow; padding 14.
- Row 1: circular `↑` (30, fill `#24304A`, blue arrow, nudges up 3 pt every 1.4 s) + "I'm HeyDecent — drag me into the list above." Semibold 14 + `✕` (= skip permission).
- Row 2 (draggable): 50 high, radius 10, fill `#26272B`, stroke blue 35%: app icon 28 + "HeyDecent" + hand icon. **Dragging provides the app bundle file URL** so it can be dropped into the Accessibility list.

---

## D. Tour (7 steps) — card 498 × 570 (step 3: 760 × 594)

Header (top 24, height 30): progress dots centered; `‹ Back` left (hidden on step 1); right: `♫` music toggle (hidden on step 1; `music.note` ↔ `speaker.slash`) and `Skip demo` (hidden on step 7). Skip demo → finish tour.

Title block: top 36 → title 19 Semibold → 8 → subtitle 13.5 secondary (max width 372; 480 on step 3).

Bottom: candy **Continue** (40, 15 font), 24 from bottom, disabled until the step's task is done where noted.

| Step | Title | Subtitle | Body | Continue |
|---|---|---|---|---|
| 1 hear [12] | First, can I hear you? | Say anything out loud. If the bars dance, your mic works. I hear best on built-in or wired mics: Bluetooth ones get flaky. | 64 → mic meter (live mic level) → 44 → speech chip "Testing, testing, 1, 2, 3" → 14 → mic picker (menu: System Default / AirPods Pro / MacBook Pro Microphone; 38 high, radius 10, fill `#1C1D24`, stroke white 12%, `🎙 name ⌃⌄`) | always |
| 2 talk [13] | This is how you talk to me | Hold the keys down, say hi or tell me your name, then let go. I'm listening the whole time you hold them. | 70 → `Hold [⌃ control] [⌥ option] and say` (84 caps light up while held) → 14 → chip "My name is Tanvir" → 14 → status line (12 Medium secondary): waiting for you... / listening... / thinking... / speaking... / nice! hit continue | after a successful hold |
| 3 curious [14] | I'm curious about you. | Four quick questions about you, so I can make this whole thing actually useful for you. | Interview (below) | appears when finished |
| 4 draw [15] | I can draw on your screen | I see what you see. Hold the keys, ask me to draw, and watch your screen. | 62 → keys row → chip "Find and draw something interesting on my screen" (max width 300) → status | after the drawing |
| 5 circle [16] | Circle anything, ask about it | Hold the keys, circle something on your screen with the cursor, and ask about it. Like this: | 26 → looping demo clip 320 × 194 radius 10 (a cursor loops around a detail, 4 s cycle) → 14 → `Hold [⌃][⌥] and [✍] highlight anything, then ask` (43 caps, 12 Medium text) | after a real circle (stroke > 140 pt) |
| 6 type [17] | Not in the mood to talk? Type | Double-tap control and you can just talk to me ChatGPT style. But, just a note I use Claude in the background! | 84 → single `⌃ control` cap → 16 → "tap it twice, quickly" / "nice, that's it!" | always |
| 7 one more [18] | There's one more thing... | Voice, drawing, text mode, agents: you've seen it all. But, hey, can I show you one more thing? | 44 → static hero triangle (S 78) → 22 → candy **Show me** (no Continue) → finish tour | — |

### Step 3 interview layout (760 × 594, absolute positions inside a 760 × 360 area below the title)
- Bubble column: x 290, width 382, height 200, bottom-aligned; bubbles stack with spacing 8, max 5 visible (oldest drop off); each pops in with scale 0.85 from bottom-left + fade; last one has the tail.
- Thought dots: 7 pt at (284, 210), 4.5 pt at (278, 218), peach.
- Cloud mascot w 158 at (106, 176) with paws (sits on the button); when finished, paws hide and it drops to y 190.
- Answer button at (106, 284): candy 330 × 52 (with a white 18% ring 4 pt outside). Labels: `🎙 Hold Control + Option to answer` / `▮▮▮ Listening… let go to send` / `▮▮▮ HeyDecent is speaking...`. Clicking it answers with the demo answer (fallback when keys aren't available).
- Type field: 198 × 52 capsule, fill `#1C1D22`, stroke white 10%, `⌨ Or type here` placeholder (tertiary); Enter submits; disabled while speaking.
- Flow: see 07 § Interview.

---

## E. Notch states (main phase)

| State | Size | Content | Ref |
|---|---|---|---|
| Idle | hardware notch (185 × 33) | nothing | — |
| Unread | +70 wide (255 × 33) | badge (count of unread Buddies) at leading 16 | [22-notch-badge] |
| Listening / Thinking / Speaking | +158 wide (343 × 33) | status word at leading 22; glyph (26 × 16) at trailing 22; colored glow at the right end | [22-notch-*] |
| Text mode | 406 × 93 | see E2 | [23] |
| Peek | 440 × 477 | see E3 | [24] |
| Home | notch column + 874 × 560 window | see G | [30–33] |

Hover the idle notch (± 40 pt around it, 0.15 s) → peek. Click the idle notch → Home (first unread Buddy, else Suggestions).

### E2. Text mode (double-tap ⌃)
- Row 1 (height = notch height − 4): right-aligned `🔈` (speaker.wave.2, filled when on) + mini toggle "speak replies" + 1 pt divider (white 15%, 14 high) + `✕` in a 20 circle `#2C2C2E`. Trailing padding 16.
- Row 2: input 40 high, radius 14, fill `#1C1C1E`, stroke white 13%, side padding 16: text field (placeholder "ask HeyDecent...", 14), `📎` (opens a file picker; appends `[filename]`), round send button 26 (`#8D9AB3` when empty, candy gradient when not) with `↑`.
- Auto-focus. Enter / send → closes and answers via voice pipeline (thinking → speaking bubble). Esc or click outside → close. Double-tap ⌃ again → close.

### E3. Peek (hover)
- Background: notch black at top fading to graphite (`#000` → `#000`@10% → `#1D1D1D`@24% → `#1F1F1F`).
- Header (38 high, padding 22, top 8): logo 16 · candy **Upgrade** (22 high, 12.5 font) · spacer · `ⓘ` (opens Home + shortcuts popover) · `⚙` (opens Settings › General).
- Scrollable list of all Buddies (row: avatar 46, name 15 Semibold + optional badge pill + time 13; summary 13.5 one line; thumbnails stack on the right; unread dot 8 at x 10; dividers inset 86; hover white 5%). Click → Home with that Buddy.
- Footer (padding 22, bottom 14): dark capsule `⊞ Apps +` (→ Settings › Integrations), mint candy `🎁 Invite & Earn` (→ Settings › Invite & Earn), spacer, round `⤢` 32 (→ Home).
- Leaves after the pointer is out of the shape (+14 pt) for 0.35 s.

---

## F. Top-right corner

### F1. Buddy stack [25-agent-stack]
- Top-right of the screen: 54 from top, 24 from the right edge.
- Collapse capsule 42 × 18 (fill `#15161C` 92%, stroke white 10%, blue chevron `#6E9BFF`); collapsed shows `⌄ N`.
- Avatars 40 with white ring + colored glow, spacing 8, unread dot 9 (blue with white stroke) at top-right; hover scale 1.08. Only **unread** Buddies are in the stack. New ones pop in (scale 0.3 → 1 + fade, spring).
- Click → toggles the toast (F2) for that Buddy.

### F2. Buddy "Done" toast [26-agent-toast] — width 272
62 from top, 26 from right; slides in from the right. Radius 18, fill `#2B2B2D`, stroke white 12%, padding 12, spacing 12.
1. Header: avatar 38 · name Bold 13.5 (one line) + `● Done` (status color) · spacer · `Open` dark pill (→ Home with this Buddy) · `✕` circle 24 (marks read, removes from stack, closes).
2. Latest update text, Semibold 13 primary, wraps.
3. File row (if any): tilted thumbnail 46 × 56 + "N file(s)" Semibold 13 / "Click to open" 11.5 → Home + preview.
4. "Suggested next:" (11.5 tertiary) + dark chip (→ Home + sends that request in chat).
5. Actions: candy **🎙 Follow up / hold control + option** (40 high, fills width) → cursor bubble hint; dark `⌨ Type...` (→ text mode).
6. Optional history (last 4 messages, 11.5 secondary, 2 lines each).
7. `History ⌄` right-aligned toggle.

---

## G. Home window (grows out of the notch) — 874 × 560 below the notch

Silhouette: the notch column (hardware notch width × notch height) flows into the window body via concave fillets (radius 10); body corner radius 20; black base; shadow black 50% blur 26 y +14. Opens with a grow transition (scale x 0.25 → 1, y 0.06 → 1 from the top, opacity, blur 8 → 0) on spring 0.45 / 0.82; closes 0.36 / 1.0. Click outside / Esc / `✕` → close.

Top-right window controls (14 from top, 16 from right, hidden while the profile or preview is open): `⧉` "Compact view" (closes Home and opens the peek) and `✕`.

Detail background: vertical gradient `#000` → `#141414`@18% → `#1C1C1C`@50% → `#1E1E1E`.

### G1. Sidebar — 257 wide, fill `#1F1F1F`
1. Top 24, leading 26, trailing 20: logo 20 · spacer · candy `✦ Upgrade` (30 high, 14.5) → Upgrade modal.
2. 18 below, padding 20: `▯` sidebar toggle (hides sidebar; a `▯` button appears in the detail's top-left to bring it back) · search field (filters by name/summary) · `+` 30 square (radius 8, `#2A2A2C`) → New Buddy modal.
3. List (top 10, horizontal 7; scrolls; bottom 10% fades out; auto-scrolls the selected row to center): rows 57 high: avatar 39 · name Semibold 14.5 (+ badge pill) · time 12.5 · summary 13 one line. **Selected row:** candy gradient (`#EFF4FD`→`#CCE2FE`→`#AFD3FF`) radius 14, stroke `#2A2C9C`, white 85% 3 pt highlight line at the top, **black text** (secondary 60% black). Unread dot 8 at leading 4. Dividers inset 70, hidden around the selected row. Empty search → "No Buddies match “…”".
4. Footer: dark `⊞ Apps +` → Settings › Integrations · mint `🎁 Invite & Earn` → Settings › Invite & Earn (padding 22).
5. Divider (white 8%, inset 25), then user row 62 high: avatar 30 (initial on slate gradient) · "Tanvir A." Semibold 14 / "Free" 12 + usage ring · spacer · `ⓘ` → shortcuts popover · `⚙` → Settings › General.

### G2. Suggestions [30-home-suggestions]
Padding 44 h.
- 22 top: "Suggested for you" Bold 18 / "3 ideas, ready when you are. Last checked 7:34 AM." 13.5.
- 22: pager — prev (30 × 23; disabled = flat `#8B9099` capsule with dark chevron), "1 of 3" 13.5, next (white candy). Changes slide in from the right.
- Flexible space.
- Card (radius 20, fill `#3A3A3C`, stroke white 12%, padding 14/12/14) starting 58 below a cloud mascot (w 100, paws, bobbing) that sits on its top-left: Buddy name 14 Medium secondary · source pill (`🧭 Safari`, 22 high, `#2C2C2E`) · title 16 Semibold · body 13.5 `#C9C9CE` line spacing 2.
- 18: "Want me to do it?" (→ "On it. I'll ping you when it's ready." once accepted).
- 12: white candy `✕ No` (→ next idea), white candy `≡ Adjust` (→ closes Home and opens text mode prefilled "Adjust: <title>"), blue candy `✓ Yes, do it` (→ Buddy status Working, adds a message, cursor says "on it! i'll ping you when it's done (ˆ▽ˆ)", badge count decreases, label → "Started" disabled). 31 high, 14 font. Bottom padding 64.

### G3. Buddy chat [31-home-chat]
- Header (top 12): avatar 36 · 6 · dark pill "Research Buddy ›" (→ toggles profile panel). While a preview is open, the logo + Upgrade show at the top-left (sidebar is hidden).
- Messages (scroll, padding 44 h, spacing 14, auto-scroll to bottom on new messages):
  - user: right-aligned dark bubble.
  - activity: `✓` or a spinner (when the text ends with "…") + 12.5 secondary text.
  - agent: text 14; with a file: blue link "Open <file>" (→ preview) · meta "3m 23s · 7:26 AM" + copy icon (copies message, cursor says "copied!") · text · artifact card (→ preview).
  - "NEXT STEPS" section label + flow chips (→ send that request).
- Composer (padding 16, bottom 10): cloud mascot (w 92, paws, bobbing; Buddy's palette) sits on the left end of the **hold-to-talk** candy (40 high, max 330, label leaves 64 pt for the mascot): "🎙 Hold Control + Option to talk" (short label "Hold Control + Option" when narrow). Press and hold the button = talk to this Buddy (listening while pressed; on release thinking 0.6 s, then sends the first next step as a request). Right: dark `⌨ Type…` (118) → turns into an inline field with a round send button. Caption "Release to send" 11.5 under it. When the profile is open the Type button hides.
- Sending: adds the user message + "Working on it…" activity; after 1.6 s replaces it with an agent reply; status → Done.

### G4. Document preview [32-home-preview]
Right side, 430 wide (560 expanded), padding 12, radius 12, fill `#111113`, stroke white 10%. Header 50: shortened file name Semibold 14 + "· PDF" · icons: open-in-app (demo bubble), folder (opens Finder/Explorer), expand/shrink, `✕` (closes). White page below, scrollable, with the rendered brief (title "SpaceX: who can compete?", short-version box, launch photo block, 4 competitor cards, "WHAT TO WATCH" navy box, sources). The **sidebar hides** while the preview is open.

### G5. Buddy profile [33-home-profile] — 320 wide
Fill `#1A1A1A`, left divider white 7%, scrolls, padding 16 / 14: `✕` top-left · avatar 120 · white pill `✎ Edit character` overlapping the avatar bottom by 18 (→ Edit character modal) · name Bold 18 · role 13.5 secondary · description 12.5 `#C2C2C8` · "ROUTINES" + box (radius 12) "No routines yet. Ask this Buddy to do something “every morning”, “every few hours”, or “every Monday” and it will run here on repeat." · "ARTIFACTS" + thumbnails 112 × 104 on lavender `#E6E0FA` frames (→ preview).

### G6. Shortcuts popover [34-shortcuts-popover] — 300 wide
From `ⓘ`: "⌨ Shortcuts" Semibold 13 + white pill `⚙ Edit` (→ Settings › Shortcuts). Rows: `Talk — Hold [⌃ control][⌥ option]`, `Text — Double-tap [⌃ control]`, `Dictate — Hold [⌃ control][fn]`.

### G7. Modals (centered over the Home body, dim black 45%, tap outside or Esc to close; scale 0.94 + fade)
Card: radius 18, fill `#232325`, stroke white 12%, padding 22, shadow. Header: title Bold 18 + subtitle 13 + `✕`.
- **Upgrade** [35] (560 wide): segmented Monthly / Yearly · save 20%; three plan tiles (Free $0 current, **Plus** $12/$15 highlighted, Pro $29/$36) with feature lists (check marks), "Current plan" outline / candy "Choose Plus/Pro" (→ note "Checkout for Plus isn't connected in this demo.").
- **New Buddy** [36] (440): cloud preview (live palette) · Name field · 5 palette swatches · "What should it do?" field · Cancel / candy "Create Buddy" (disabled until a name) → adds the Buddy (status Working, greeting message) and selects it.
- **Edit character** [37] (470): 5 cloud tiles (selected one glows) → changes the Buddy's palette live · Done.
- **Add custom connector** (420): Name, Server URL (must start with http) → adds to Integrations › Custom connectors (connected).
- **What's new** (420): changelog entries.
- **Request a feature / Report a bug** (420): text editor; bug shows "📎 Diagnostics attached"; Send → "Thanks! We read every one of these."
- **Log out?** / **Delete your account?** / community links ("This opens in your browser in the full version.").

---

## H. Settings (inside the Home window)

Sidebar 200 wide (`#1F1F1F`): dark pill `‹ Back` (→ last Buddy) + "Settings" Bold 17 (leading 18, top 26). Items 40 high, radius 9, icon 12 + label 13.5 (selected: fill `#3A3A39`, Semibold, primary). Groups: Account, General, Invite & Earn | **HEYDECENT** Voice, Microphone, Dictation, Shortcuts, Cursor | **WORK** Agents, Integrations. Footer: "HeyDecent 1.0.0 (1)" 10.5 tertiary. Content: page header + groups, padding 28/30, top 76 (window controls sit above). Page switch cross-fades. Full-window reference: [40-settings-general-full-window].

| Page | Content |
|---|---|
| **Account** [40] | Plan box: "You're on the Free plan." Bold 14.5 + "Talk to HeyDecent 25 times a month and send 25 agent messages. Your current usage resets in 30d 23h." + two usage bars ("Talk to HeyDecent 0 / 25", "Agent messages 0 / 25"; 4 pt white bars) + candy "Upgrade HeyDecent". REFERRALS: Invite & Earn › ("Get paid a share of every payment your friends make."). ACCOUNT: Log out (email) → confirm; Delete account (red) → confirm; Quit HeyDecent (red) → quits. |
| **General** [41] | BEHAVIOR toggles: Show in Dock ("Turn off to keep HeyDecent notch only." → hides the Dock icon); Show in screen recordings ("Let screen sharing and recording tools capture HeyDecent." → excludes all windows from capture when off); Quick peek on notch hover ("Hovering the notch shows your Buddies and their latest files. Turn off to open Home straight away."). UPDATES: App updates ("You're on version …", white pill Check for updates → "Checking…" 1.4 s → "You're up to date."); What's new ↗ (modal). COMMUNITY: WhatsApp community ↗, Reddit ↗. WELCOME TOUR: Replay the welcome tour ▶ ("Watch the intro video again, then redo the hands-on tour and the interview. HeyDecent makes three new Buddies from your answers; the ones you have stay."). SUPPORT: Request a feature ↗, Report a bug ("Sends diagnostics along so we can actually fix it."). |
| **Invite & Earn** [42] | YOUR LINK row: 🔗 `heydecent.app/r/tanvir` (mono, selectable) + mint "Copy link" (→ "Copied" 1.6 s). Three stat tiles (Friends invited 0, Paying friends 0, You've earned $0.00). HOW IT WORKS: 1 Share your link, 2 They try HeyDecent, 3 You get paid (30% of every payment). |
| **Voice** [43] | SPEECH SPEED segmented in a group: 0.5x 0.75x **1x** 1.25x 1.5x (40 × 24 pills; selected = candy). "Takes effect on the next spoken reply." VOICE: 5 × 2 grid of tiles 112 high (symbol 20 colored, name Bold 13.5, detail 11): Cedar Warm default · Marin Bright & natural · Alloy Balanced · Ash Calm & even · Ballad Expressive · Coral Friendly · Echo Crisp · Sage Measured · Shimmer Light & airy · Verse Lively. Tap = select + preview bubble. "Tap a voice to hear it. The pick applies to future spoken replies." |
| **Microphone** [44] | INPUT DEVICE radio list (System Default, AirPods Pro, MacBook Pro Microphone; 18 pt radio with candy fill when selected). TEST: white pill "Test microphone" (→ "Listening…" 6 s) + 16-bar meter; "Tap to test selected input"; footnote "Speak normally — the bars should move as HeyDecent hears you." |
| **Dictation** [45] | Auto-detect language toggle ("HeyDecent figures out the language as you speak."); search field; 4-column grid of language chips (name + native name, 46 high); grid dims to 38% and is disabled while auto-detect is on. |
| **Shortcuts** [46] | TALK TO HEYDECENT: Push to talk (⌃ control ⌥ option), Text mode (⌃ control ⌃ control). DICTATION: Dictate (⌃ control fn), Hands-free dictation (⌃ control fn ⌃ control fn). Each row: key labels + white pill Change (→ "Press keys…" blue outline; the next modifier combination pressed and released becomes the label; button becomes Cancel). Reset to defaults row. |
| **Cursor** [47] | COLOR: four 120 × 120 tiles with a 24 × 27 triangle (red, **blue**, yellow, green) + check badge. VISIBILITY: Hide floating cursor toggle ("Hides the cursor and stops it from following you."). |
| **Agents** [48] | WORKSPACE: Agent folder › "HeyDecent default" (opens a folder picker). AUTONOMY toggles: Auto-approve extra usage (off), Always allow computer use (off), Suggest agent tasks (on). ANNOUNCEMENTS: Speak when a Buddy starts or finishes (on), Show updates beside the cursor (on). Footnote about quiet mode. LEGACY AGENTS: See legacy agents (off) + "No legacy agents on this Mac. Everything already lives in a Buddy." WHAT AGENTS CAN REACH: 📁 Files & Folders ↗ (opens the OS privacy pane). |
| **Integrations** [49] | Search + white pill "Add custom connector" (modal). Optional CUSTOM CONNECTORS group (Remove). AVAILABLE INTEGRATIONS: Notion, Linear, GitHub, Google Docs, Google Calendar, LinkedIn, Gmail, Slack, Figma, Google Drive — icon 26 + name + "Connected" (green) + description (11.5) + candy Connect / white Disconnect. |
