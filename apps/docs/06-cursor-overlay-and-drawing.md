# 06 — Companion cursor, overlay & drawing

All of this lives in one **full-screen, transparent, always-on-top, fully click-through** window covering the notch screen (the overlay). It never takes mouse or keyboard input. Coordinates below are overlay-local, top-left origin.

## 1. Companion cursor

- **Look:** right-pointing rounded triangle 14 × 16 (corner radius 2.5), color = cursor setting (blue `#5894F8` default; red `#F17266`, yellow `#D6B04C`, green `#6DC797`), glow = same color 75%, blur 5. Drawn centered at `position + (8, 9)` inside a 22 × 22 box.
- **Follow:** every frame (60 Hz) target = pointer + **(26, 24)** (down-right of the system arrow). position += (target − position) × **0.22**. First frame snaps. Only while the pointer is on the overlay's screen.
- **Flight:** when `flightTarget` is set, target = flightTarget and the factor is **0.12** (slower, smooth glide). Used when it draws something.
- **States (morph with scale + fade, spring 0.25 / 0.75):**
  - `pointer` — the triangle.
  - `listening` — 4 bars (width 3, spacing 2), heights 5 + 9·(sin(9t + 1.3·i) + 1)/2, same color + glow.
  - `thinking` — ring (trim 0 → 0.72, 2.5 pt, round cap) 13 × 13, rotating 7 rad/s.
- **Hidden when:** Settings › Cursor › Hide floating cursor is on, during the onboarding window phase, and **during the founder intro video**.

## 2. Speech bubble

- Anchored at `position + (10, 24)`, max width 310, wraps (see 03 for style).
- `say(text, hold)`: splits into words, shows one more word every **0.11 s** (the bubble grows as it streams), stays for `hold` seconds (default 3–3.5) after the last word, then fades out (0.3 s). A new `say` cancels the previous one.
- Text is lowercase, playful, with kaomoji: `(^_^)v`, `(ˆ▽ˆ)`, `(=^·^=)`, `(^‿^)`.
- Used for: replies, tour feedback, "copied!", voice previews, agent updates ("Show updates beside the cursor").

## 3. Freehand ink trail (circle-to-ask)

While the push-to-talk keys are held, pointer movement draws ink:
- Record a point when the pointer moved > 2 pt since the last point; each point stores its timestamp. Keep a running total length.
- **The ink fades behind the pointer:** a point lives **0.6 s**; its *life* = 1 − age / 0.6. Expired points are dropped every frame. After the keys are released nothing new is added and the tail is gone within 0.6 s.
- **Draw it as one smooth tapered ribbon** (never as separate round-capped segments: overlapping semi-transparent caps look like beads/dots):
  1. Smooth the live points with Catmull-Rom (4 samples per segment), interpolating *life* along the way.
  2. Build a filled outline: at each sample offset left/right along the normal by `halfWidth × (0.15 + 0.85 × life)`; path = left side forward + right side backward, closed, plus a round head (circle) at the newest point.
  3. Glow: same ribbon with halfWidth 4.5, color 40%, Gaussian blur 4 (drawn in its own layer).
  4. Core: ribbon with halfWidth 1.7, solid cursor color.
  Result: a continuous comet-like stroke, full width at the pointer, thinning to nothing at the tail.
- On release, if total length > **140 pt** it counts as a circle ("circle anything, ask about it"): the app screenshots the circled region (bounding box of all recorded points — keep them in a separate list if you need the region after they faded) and sends it with the question. In the demo it just replies.

## 4. Drawn annotation ("I can draw on your screen")

Given a target point C, radii (rx, ry) and a label:
1. Cursor flies to (C.x + rx + 18, C.y + 6) (flight factor 0.12); flight ends after 2.2 s.
2. After 0.45 s, `progress` animates 0 → 1 over 0.9 s ease-in-out.
3. **Wobbly ellipse** (stroke 3, round, glow 70% blur 5) in a frame (2rx + 16) × (2ry + 16) centered at C, trimmed to `progress`. Path: 90 samples, angle = −0.85π + t·2.12π (overshoots its own start like a quick pen loop), radius scale = 1 + 0.045·sin(11t) + 0.03·t.
4. **Arrow** (70 × 34 box centered at (C.x + rx + 48, C.y − ry − 6)): quad curve from top-right to bottom-left (control at mid + (0.15w, 0.25h)) plus a two-line head at the end; trimmed to max(0, progress × 1.6 − 0.6).
5. **Label pill** centered at (C.x, C.y − ry − 30): radius 7, fill `#4F86F7`, stroke white 35%, Bold 13 white, padding 12, height 28, glow; pops (scale 0.6 → 1 + fade, spring 0.35 / 0.7) when progress > 0.5.
6. **Edge handling:** if C.x + rx + 110 exceeds the screen width, mirror the arrow horizontally and put it on the left (center x = C.x − rx − 48), and fly the cursor to (C.x − rx − 40, C.y + 6). Clamp the label's center x to [halfWidth + 8, screenWidth − halfWidth − 8] (halfWidth ≈ 4.2 × characters + 14) and its y to ≥ 22.
7. Cleared (fade 0.3 s) at the next push-to-talk or tour step change.

**Demo triggers (no backend):** tour step 4 circles the tour's progress dots; in normal use, typing a message containing *draw / show / where / point / circle* in the text box makes it say "here! watch this (ˆ▽ˆ)" and circle the right-edge Buddy stack ("your buddies"; if the stack is empty, a spot under the notch: "i live up here"). QA scene: `draw-buddies`.

Tour step 4 targets the tour's own progress dots ("you are here", rx 92, ry 24) because it needs no screen understanding. With a backend: screenshot → vision model returns a normalized box + label → map to overlay coordinates → `draw(around:radius:label:)`.

## 5. Coordinate conversion

Mac global coordinates are bottom-left origin: `local = (p.x − screen.minX, screen.maxY − p.y)`. Windows screen coordinates are already top-left origin; just subtract the monitor's origin and divide by its DPI scale to get DIPs.
