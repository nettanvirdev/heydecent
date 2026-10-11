# 05 — Notch & motion

## 1. Notch metrics

- **Mac:** height = `screen.safeAreaInsets.top` (≈ 32–33 pt); width = `screen.width − auxiliaryTopLeftArea.width − auxiliaryTopRightArea.width` (≈ 185 pt on a 14" MBP). Centered on the screen's horizontal middle.
- **No notch** (external display, Windows): draw a stand-in black pill 185 × 32 at top-center. It is the product's "home" — always visible, always on top.

## 2. The canvas

The notch lives in one transparent, borderless, always-on-top window ("panel"):
- Width 1000, height 680, top edge flush with the screen top, horizontally centered on the notch.
- Everything is drawn top-aligned and centered in it.
- **Click-through:** the panel ignores the mouse everywhere except inside the current shape's rect (recomputed every frame at 60 Hz). The hit rect = shape rect including ears (+2 pt padding when idle).

## 3. NotchShape (all modes except Home)

Rect width = bodyWidth + 2·ear, height = bodyHeight. `e` = ear = 6, `br` = bottom radius (idle 10, cards 14, text mode 18, peek/home 20).

```
left  = minX + e
right = maxX - e
br    = min(br, (right-left)/2, height - e)

move   (minX, minY)                                   // top-left outer ear point
quad → (left, minY + e)        control (left, minY)   // concave ear
line → (left, maxY - br)
arcTo  corner (left, maxY) → (left + br, maxY), radius br
line → (right - br, maxY)
arcTo  corner (right, maxY) → (right, maxY - br), radius br
line → (right, minY + e)
quad → (maxX, minY)            control (right, minY)  // concave ear
close
```

The ears make the black blend into the bezel at the top corners. Fill pure black. For the peek, a graphite gradient overlay fades in on the **same** shape (never swap the shape out — swapping makes the new one pop in instead of morphing).

## 4. HomeSilhouette (Home window)

One path: notch column on top flowing into the window body.
`cw` column width (= hardware notch width), `ch` column height (= notch height), `rad` 20, `f` fillet = min(10, ch − ear), `cx` = midX, `cl = cx − cw/2`, `cr = cx + cw/2`, `top = minY + ch`.

```
move   (cl - ear, minY)
quad → (cl, minY + ear)          ctrl (cl, minY)
line → (cl, top - f)
quad → (cl - f, top)             ctrl (cl, top)          // concave fillet into body
line → (minX + rad, top)
arcTo  (minX, top) → (minX, top + rad), rad
line → (minX, maxY - rad)
arcTo  (minX, maxY) → (minX + rad, maxY), rad
line → (maxX - rad, maxY)
arcTo  (maxX, maxY) → (maxX, maxY - rad), rad
line → (maxX, top + rad)
arcTo  (maxX, top) → (maxX - rad, top), rad
line → (cr + f, top)
quad → (cr, top - f)             ctrl (cr, top)
line → (cr, minY + ear)
quad → (cr + ear, minY)          ctrl (cr, minY)
close
```
Fill black; window content (sidebar + detail) is clipped to a 20-radius rounded rect placed at y = ch.

## 5. Shape sizes per mode

| Mode | Size (body, without ears) | Bottom radius |
|---|---|---|
| idle | notch (185 × 33) | 10 |
| idle + voice ≠ idle | notch + 158 wide (343 × 33) | 10 |
| idle + unread (main phase) | notch + 70 wide (255 × 33) | 10 |
| card (live / permission / all set) | 420 × 202 | 14 |
| card (show around) | 460 × 166 | 14 |
| text mode | 406 × max(93, notchH + 60) | 18 |
| peek | 440 × 477 | 20 |
| home | 874 × (notchH + 560) | 20 |

Shadow when not idle: black 45%, blur 22, y +10.

## 6. Voice wings (listening / thinking / speaking)

Inside the 343 × 33 shape:
- **Label** at leading 22: "Listening" / "Thinking" / "Speaking", Semibold 13, `#EDEDEF`, cross-fades between states.
- **Glyph** 26 × 16 at trailing 22:
  - Listening: 4 bars (`#A8F2D8`), heights = level × (0.55 + 0.15·i), width 2.5, gap 2, max 12.
  - Thinking: 3 dots (`#FF9BD6`), see ThinkingDots in 03.
  - Speaking: 5 bars (`#F5B879`), width 2.5, gap 2.2, max 14.
- **Glow** — the "light leaking out of the right end": an ellipse 120 × 84 filled with a radial gradient (state color 62% → 22% → 0% at radius 52), positioned at the **trailing edge**, offset (+26, +22) from vertical center, i.e. centered near the bottom-right corner, **clipped by the notch shape**. Opacity breathes: 0.86 + 0.14·sin(2πt / 2.4). It must live in an overlay that does **not** participate in layout (it is taller than the notch — if it takes part in layout it pushes the label out of view).
- Levels update at 15 Hz: base = listening: max(0.25, mic × 1.4); speaking: 0.75; else 0.3. Each bar i: min(1, max(0.2, base × (1 − |i − 2| × 0.22) × random(0.55…1.15))). Animate 0.1 s ease-out.
- Colors: listening `#5FD3B0`, thinking `#C83CD8`, speaking `#F28A3C`.

## 7. Unread badge

When idle in the main phase with ≥ 1 unread Buddy: shape grows to 255 wide, badge (17 pt, see 03) at leading 16, vertically centered.

## 8. Motion catalogue

Springs are given as SwiftUI `spring(response, dampingFraction)`. Conversion to a physical spring (mass 1): stiffness k = (2π / response)², damping c = 4π · ζ / response.

| Transition | Animation |
|---|---|
| Notch grows (any expanded mode, voice wings, badge) | spring 0.42 / 0.80 |
| Notch collapses to idle (peek, card, text mode) | cubic-bezier(0.25, 0.8, 0.25, 1), 0.36 s — moves immediately, settles gently, no bounce |
| Setup card in / step change | spring 0.42 / 0.78, then 0.38 / 0.80 |
| Text mode open / close | 0.38 / 0.80 · 0.32 / 1.0 |
| Home open | spring 0.45 / 0.82 + grow transition: scale X 0.25→1, Y 0.06→1 (anchor top), opacity ×2.5 speed, blur 8→0 |
| Home close | spring 0.36 / 1.0 (reverse) |
| Notch content insert | opacity + scale 0.97 (anchor top), ease-out 0.22 s, **delay 0.08 s** (shape grows first) |
| Notch content remove | **keep the old content mounted** at its full size while the shape collapses (masked by the shape), fade it with ease-in 0.24 s, unmount after 0.4 s |
| Voice-wing content | opacity ease-out 0.2 s delay 0.08 |
| Onboarding card resize | spring 0.45 / 0.86 |
| Onboarding step change | insert opacity + x+18 (0.3 s ease-out, delay 0.08); remove opacity + x−18 (0.18 s ease-in) |
| Give me a home | ease-in 0.5 s: scale 0.12, offset y −0.62 × window height, opacity 0 |
| Tour step change | same as onboarding step change; progress pill spring 0.35 / 0.8 |
| Home route / sidebar / preview / profile / modal | spring 0.30–0.35 / 0.85; modals scale 0.94 + fade |
| Toast in / out | in: move from trailing + fade (spring 0.40 / 0.82); out: fade + scale 0.95 (anchor top-trailing), ease-in 0.18 |
| Stack avatar add/remove | scale 0.3 + fade, spring 0.45 / 0.70 |
| Buttons | press scale 0.97, spring 0.22 / 0.70 |
| Toggle | spring 0.28 / 0.75 |
| Interview bubble | scale 0.85 from bottom-left + fade, spring 0.35 / 0.80 |
| Cursor bubble | show: spring 0.3 / 0.8 scale 0.9 from top-left + fade; hide: ease-out 0.3 |
| Annotation draw | circle stroke trim 0 → 1 over 0.9 s ease-in-out (starts 0.45 s after the cursor starts flying); arrow trim follows (progress × 1.6 − 0.6); label pops at 50% (spring 0.35 / 0.7) |

**Rule (masking):** notch content is always laid out at its *final* size and only revealed/hidden by the animated notch shape used as a **mask** (shadow drawn by a separate shape behind). Never animate the content's frame (it reflows) and never let leaving content render outside the mask (ghost rows). Collapsing = the shape swallows the content, like a Dynamic Island.

**Rule (looping):** anything that loops forever (glow breathing, mascot bob, blink, thinking dots, cursor waveform/spinner, helper arrow nudge, intro speaker) is **driven by a clock** (value = f(time) each frame), never by a repeating layout animation. Repeating animations started on appear leak into layout and make things drift.

## 9. Hover logic (peek)

Runs every frame in the main phase:
- **Idle → peek:** only if `quickPeek` is on and voice is idle. Hot zone = notch rect widened by 40 pt each side, top 2 pt taller. Pointer inside for > 0.15 s → open peek.
- **Peek → idle:** pointer outside the peek hit rect (expanded by 14 pt) for > 0.35 s → close.
- **Click outside** (global mouse-down monitor) while Home / text mode / peek is open → close it.

## 10. Spring implementation (for frameworks without springs)

```csharp
// Critically/under-damped spring stepped per frame. response in seconds, zeta = dampingFraction.
public sealed class Spring {
    public double Value, Velocity, Target;
    readonly double k, c;
    public Spring(double response, double zeta, double initial) {
        k = Math.Pow(2 * Math.PI / response, 2);
        c = 4 * Math.PI * zeta / response;
        Value = Target = initial;
    }
    public void Step(double dt) {               // call at 60–120 Hz; sub-step if dt > 1/120
        double a = -k * (Value - Target) - c * Velocity;
        Velocity += a * dt;
        Value += Velocity * dt;
    }
    public bool Settled => Math.Abs(Value - Target) < 0.01 && Math.Abs(Velocity) < 0.01;
}
```
Animate width, height and bottom radius of the notch shape with three springs sharing the same parameters.
