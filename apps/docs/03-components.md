# 03 — Components (drawing recipes)

Every reusable control, with enough detail to draw it from scratch in any UI framework. Sizes in pt. "Layer list" = draw top-to-bottom order is last-on-top. Source: `apps/heydecent-macos/heydecent/Design/*.swift`.

---

## Buttons

### Candy button — solid (primary) — `CandyButtonStyle` / `CandyCapsule`
The signature glossy capsule.
- **Shape:** capsule (corner radius = height / 2). Heights: 40 (onboarding/tour), 38 (notch cards), 31–32 (sidebar/modals), 30 (Upgrade), 28 (Connect), 22 (peek Upgrade).
- **Layers:**
  1. Outer dark ring: capsule stroke 1 pt black 45%, inset −1.5 (i.e. 1.5 pt *outside* the button).
  2. Fill: vertical gradient `#EFF4FD`@0 → `#CCE2FE`@0.28 → `#AFD3FF`@0.62 → `#9ECAEE`@1.
  3. Top specular: capsule, width = W − 0.55·H, height = 0.42·H, centered, top at y = 2; vertical gradient white 90% → white 0%.
  4. Bottom reflection: capsule 1.5 tall, width = W − H, centered at y = H − 3.5, white 60%.
  5. Border: capsule stroke 1 pt `#2A2C9C` (inside).
- **Label:** Semibold 15 (16–16.5 on onboarding), **black**, text shadow white 65% offset (0, +1), blur 0. One line. Horizontal padding 22 (24–26 on onboarding).
- **Pressed:** brightness −7% and scale 0.97 (spring 0.22 / 0.7).
- **Disabled:** fill `#A9B2C6`→`#939DB3`→`#838EA6`→`#76809A`, specular 35%, bottom line 20%, border 35%, label black 45%, no text shadow.
- **Tints:** blue (default), mint (`Invite & Earn`: `#EFFCF2 #D3F2DB #B7E7C5 #A2DAB2`, border `#5E9D72`), white (`No`, `Adjust`, pager next, `Change`, `Check for updates`, `Open`, `Edit character`: `#FFFFFF #F4F4F6 #E4E5E9 #D3D4DA`, border `#8D8E94`, no outer ring).

### Candy button — glass (setup window only)
Same geometry, translucent:
1. Within-window blur (`ultraThinMaterial`) clipped to the capsule.
2. Candy gradient with alphas 88% / 76% / 68% / 80%.
3. Top specular white 75% → 0.
4. **No bottom reflection line.**
5. Rim: capsule stroke 1 pt, vertical gradient white 85% → 25% → 55%.
6. Inner border: `#2A2C9C` 45%, inset 1.
7. Outer ring black 30%; glow `#AFD3FF` 25% blur 10 y +2.
Enabled automatically for everything inside the onboarding/tour card (environment flag `candyGlass`).

### Dark capsule — `DarkCapsuleButtonStyle`
Secondary actions, chips, `Apps +`, `Type…`, `‹ Back` (settings), `Open` (toast), `Cancel`.
- Fill `#26272B` (configurable: `#2A2A2C`, `#262628`, `#1E1F22`, `#37373A`), stroke 1 pt white 10%, capsule. Hover: brightness +4%. Pressed: fill 70% + scale 0.97.
- Label Semibold 13 (12–14), color primary or secondary. Height 24–40.

### White pill — `WhitePillButtonStyle`
Small glossy white capsule (white candy without outer ring). Height 22–32, Semibold 12–13.5 black.

### Icon button — `IconButton`
SF Symbol in a circular hit area (frame 26–30), color secondary or primary; hover = circle white 8%.

### Text link — `TextLinkButton`
`‹ Back`, `Skip demo`. Medium 13–13.5, secondary → primary on hover. Optional leading chevron (size −2, Semibold).

---

## Inputs & selection

### Candy toggle — `CandyToggleStyle`
48 × 26 capsule.
- **On:** candy-blue capsule (no outer ring), knob **black** circle 20 at the right (radial gradient `#2A2A2A`→black, highlight at 35%/30%), knob shadow black 30% blur 1.5 y +1.
- **Off:** track `#48484C` with stroke white 6%, knob at left, vertical gradient `#F2F2F2`→`#C9C9CB`.
- Knob padding 3. Animate with spring 0.28 / 0.75.
- Text-mode variant: same toggle scaled to 62%.

### Selection tile — `SelectionTileBackground`
Used by style cards, voice tiles, cursor colors, languages, plans.
- Fill vertical gradient `#26262C`→`#1A1A1F`; radius 14–16 (9 for language chips).
- Unselected: stroke 1 pt white 8%.
- Selected: stroke 2 pt `#C4D6FB`, plus inner stroke 1 pt `#2A2C9C` 80% inset 2, plus outer glow `#9DB8FF` 25% blur 8. A **check badge** at top-right (inset 7–9).

### Check badge — `CheckBadge`
Circle 20–22 (16 in language chips), fill vertical gradient `#EFF4FD`→`#AFD3FF`, stroke 1 pt `#2A2C9C`, black bold checkmark at 48% of size.

### Dark search field — `DarkSearchField`
Height 30–32, radius 8, fill `#2A2A2C`, magnifying-glass icon 12 secondary, text 13 primary, placeholder secondary, padding 10.

### Key cap — `KeyCap`
Square, size 84 (tour) or 43 (inline), radius = 13% of size.
- Fill vertical gradient `#2B2B30`→`#1D1D21`; stroke 1 pt white 7%; shadow black 45% blur 6 y +3.
- Glyph (`⌃` or `⌥`) Semibold 30% of size; label (`control`, `option`) Medium 13% of size, secondary.
- **Pressed (key held):** stroke 1.5 pt `#5894F8`, outer glow `#5894F8` 55% blur 10, glyph `#7FA6FF`, label `#9DB8FF`. Animate 0.12 s ease-out.

### Shortcut key label — `ShortcutKeyLabel`
`⌃ control`, `⌥ option`, `fn`. Monospaced Medium 11, primary, padding 7 h, height 22, radius 5, fill `#3A3A3C`.

---

## Progress & meters

### Progress dots (tour) — `ProgressDots`
7 items, spacing 8, height 6.
- Current: capsule 22 × 6, fill `#AFD3FF`, stroke 1 pt `#2A2C9C` 90%.
- Done: dot 6 × 6 `#9DB6F5`.
- Upcoming: dot 6 × 6 `#3A3B46`.
- Width/position change springs (0.35 / 0.8).

### Segmented progress (permissions) — `SegmentedProgress`
3 capsules 30 × 5, spacing 7; filled `#7D9DF2`, empty `#505055`.

### Mic meter — `MicMeter`
14 capsules, width 9, spacing 7, idle height 26, max 52 (Settings variant: 16 bars, w 4, spacing 3, height 16 fixed).
- For level L ∈ [0,1]: bar i at normalized distance d from center (0 = center, 1 = edge) is **lit** if L > 0.95·d. Lit bars are `#4A7AF5`, others `#34353F`. Lit height = idle + (max − idle) · (1 − 0.6·d) · L.
- Animate heights 0.09 s ease-out.

### Bars glyph — `BarsGlyph`
Small vertical capsules for the notch and "is speaking…" buttons: width 2.5, spacing 2–2.2, max height 12–14, heights = level × max (min = width). 4–5 bars.

### Thinking dots — `ThinkingDots`
3 circles 4.5, spacing 3.6. Per-dot phase p = (sin(6t − 0.9·i) + 1) / 2; opacity 0.35 + 0.65·p; y offset −1.5·p.

### Usage ring — `UsageRing`
13 × 13 circle, track white 20% 2 pt, progress `#5894F8` 2 pt round cap from 12 o'clock.

---

## Text containers

### Section label — `SectionLabel`
UPPERCASE, Semibold 10.5, tracking 1.3, `#76767C`, leading padding 4.

### Settings group + row — `SettingsGroup`, `SettingsRow`
- Group: radius 12, fill `#2A2A2A`, stroke 1 pt white 7%. Rows separated by 1 pt white 7% lines inset 14 left/right.
- Row: horizontal padding 14, vertical 11, min height 56. Left: title Semibold 13.5 primary; subtitle Regular 11.5 tertiary×1.3, wraps. Right: trailing control (toggle, pill, ↗ arrow 11 Semibold tertiary, chevron, key labels).

### Page header — `PageHeader`
Title Bold 20 primary, 4 below: subtitle Regular 13 secondary.

### Speech chip — `SpeechChip`
Peach capsule-ish (radius 17), padding 18 h × 9 v. Content: `waveform` symbol 12 Semibold (animated variable-color while active) + `“quoted text”` Semibold 14, color `#24170C`.
- Fill: vertical gradient `#FDF0E3`→`#F5C9A2`; inner top gloss white 55% → 0 (top half, inset 8 h / 2 top), screen blend; stroke 1 pt `#8C6A4E` 85%.
- **Nub:** triangle 14 × 7 on the top center, fill `#FDF0E3`, only its two slanted edges stroked `#8C6A4E`, offset −6.5 so it merges with the chip.

### Peach bubble (interview) — `PeachBubble`
Same fill as the chip, radius 12, padding 12 × 8, Medium 14 `#24170C`, wraps. The **last** bubble has a tail at bottom-left: 12 × 10 curved tail (quad curves), offset (+8, +7), fill `#F5C9A2`, stroke `#8C6A4E` 85%.

### Cursor speech bubble — `SpeechBubble`
Radius 6, fill `#4F86F7`, stroke 0.5 pt white 18%, padding 9 × 6, Semibold 12.5 white, max width 310, glow `#4F86F7` 55% blur 9.

### User chat bubble
Right-aligned, radius 14, fill `#2C2C2F`, padding 12 × 8, 14 primary.

---

## Characters & marks

### Cloud mascot — `CloudMascot` + `CloudShape`
Box W × H with H = 0.72·W. Union of shapes (unit coords on the box):
- Base rounded rect: x 0.02, y 0.22, w 0.96, h 0.74, corner (0.36·W, 0.40·H), continuous.
- Five ellipses ("lumps"), center (x, y), radius r (horizontal r·W, vertical r·H·1.15): (0.26, 0.30, 0.20), (0.46, 0.20, 0.22), (0.66, 0.24, 0.20), (0.80, 0.38, 0.17), (0.14, 0.44, 0.15).
- Fill: linear gradient palette.light → body → shade from (0.05, 0.3) to (1, 0.8); overlay radial gradient white 35% → clear centered (0.3, 0.35), radius 0.45·W. Tiny blur 0.4% of W. Glow shadow = palette.glow 75%, blur 9% of W (off for avatars).
- **Eyes:** two "^" (`HappyEye`): path from bottom-left → top-middle → bottom-right using quad curves with control points 22% in from each side and 10% down; stroke white, width max(2, 5% of W), round caps. Each eye 15% W × 6% W, gap 12% W, vertically offset +10% H from center.
- **Paws (optional):** two ellipses 16% × 9% of W, gradient light → body, shadow black 18% blur 1 y +1, spaced 38% W apart, centered at the bottom edge (they rest on the button below).
- **Blink:** every 2.5–5 s (random), eyes scale Y to 0.2 for 0.08 s then back over 0.1 s.
- **Bob (optional):** time-driven, y offset = −2.5% W · (sin(2π t / 3.2) + 1)/2. (Must be time-driven, not a repeating layout animation.)

### Pointer triangle — `PointerTriangle`
Right-pointing triangle: vertices (minX, minY), (maxX, midY), (minX, maxY), every corner rounded with arc-tangent radius r. Companion cursor: 14 × 16, r 2.5. Hero: width 0.9·S, height S, r 9% of S.

### Hero triangle — `HeroTriangle` (static)
- Radial glow circle diameter 2·G: `#2E6AF3` 55% → 0.
- Triangle fill vertical `#3F7CFA`→`#2A62EE`, offset x +8% of S, glow `#2E6AF3` 80% blur 18% of S.
- Sizes: welcome S 34 / G 44; hello S 40 / G 70; tour step 7 S 78 / G 66. **No animation.**

### Agent avatar — `AgentAvatar`
Circle of size D, clipped.
- Normal Buddy: background circle (yellow `#F7EDB8`, pink `#F3D3E0`, light blue `#CDE6F7`, lavender `#EDE6F7`) + cloud mascot width 0.74·D (no glow) offset y +2% D.
- Suggestions: gradient `#F69BC7`→`#B689EE`→`#8D8EF0` (TL→BR) + white `sparkles` symbol 42% of D with white glow.
- Ring variant (right-edge stack): stroke white 92% width max(2, 7% D) + outer glow palette.glow 85% blur 22% D.

### Brand logo — `BrandLogo`
Stroked polyline in a box 1.3·s × 0.8·s, stroke width 12% of s, round caps/joins, `#EDEDEF`:
`M(0,0.62) L(0.24,0.22) L(0.52,0.82) L(0.70,0.82)` and `M(0.66,0.42) L(0.83,0.14) L(1,0.42)` (unit coords).

### Unread badge (notch) — `UnreadBadge`
Circle 17, fill vertical `#DCE7FB`→`#B4CCF4`, stroke 1.2 `#4E6FE0`, number Bold 11 black.

### Puff Pal (original style-2 character) — `PuffPal`
Nine tuft circles (36% of size) on a ring of radius 34% around center, colored tuft; face circle 78% radial gradient; two big eyes (white ellipse 22×26%, pupil 14% `#1B1B2A`, highlight 5%); tiny mouth capsule 12×3.5% `#5A2E2E` 75%. Three pals: blue `#4FA3D9`, yellow `#F2B940` (front, larger), green `#3BBF8A`, face `#F6D9C6`.

---

## Files & lists

### Artifact thumbnail — `ArtifactThumbnail`
Drawn miniatures (no image assets):
- **brief / notes:** white page; navy title bar (`#1F3A68`), 5 grey lines, a dark gradient photo block (brief only), two rows of 2 outlined boxes, dark footer band `#1B2A44`.
- **webHero:** cream gradient `#FFF6EC`→`#FFE3CB`, "hello, friend" in Black weight `#E8562A`, dark pill, 3 tan lines.
- **musicCard:** orange gradient `#F27A3D`→`#D9472B` with a green circle `#1ED760` and 3 black bars.

### Artifact card (chat) — `ArtifactCard`
134 wide, padding 10, radius 14, lavender gradient `#F4F1FF`→`#E2DCF7`, stroke white 80%, shadow black 45% blur 10 y +6, **rotated −2.5°** (straightens + scales 1.03 on hover). Thumbnail 112 × 86 radius 6, then name Semibold 13 `#16161A` and `PDF · Open` 11.5 `#6B6B78`.

### Thumbnail stack (peek rows) — `ThumbnailStack`
Up to 3 cards 34 × 42, radius 5, stroke white 90% 1.5, shadow, each next one rotated −6° and offset −12 x.

### Flow chips — `FlowChips` + `FlowLayout`
Wrapping row of dark capsule chips (height 28, Semibold 13), spacing 8, line spacing 8; a chip never exceeds the row width (truncates with "…").

### Source icons / integration icons
Simple stand-ins built from symbols and shapes (not real logos) — see `BrandIcons.swift`. On Windows, use the official brand SVGs if you have rights, otherwise replicate these stand-ins.
