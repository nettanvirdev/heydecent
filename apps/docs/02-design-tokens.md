# 02 — Design tokens

Machine-readable copy: [design-tokens.json](design-tokens.json). Values marked *(sampled)* were read pixel-exact from the original captures; *(video)* came from a phone video so treat as hue only.

The app is **dark-only**. It forces dark appearance on every surface and never follows a light system theme.

## 1. Color

### Text
| Token | Hex | Use |
|---|---|---|
| `textPrimary` | `#EDEDEF` *(sampled)* | Titles, labels, notch status words |
| `textSecondary` | `#8E8E96` | Subtitles, secondary labels, inactive icons |
| `textTertiary` | `#5E5E66` | Hints, footnotes, section labels (often used at ×1.3 opacity → effectively `#7A7A82`) |
| `sectionLabel` | `#76767C` | UPPERCASE settings section labels |
| `destructive` | `#F0695E` | "Delete account", "Quit" |
| `link` | `#5B8DEF` | "Open SpaceX_Competitor_Snapshot.pdf" |

### Onboarding / tour card ("navy glass")
| Token | Hex |
|---|---|
| `cardTop` (top-left) | `#1F2032` |
| `cardMid` | `#13151F` *(sampled)* |
| `cardBottom` (bottom-right) | `#0D0F19` |
| `cardRim` | white 20% → 7% → 12% diagonal gradient, 1 pt |
| `cardSheen` | white 0% → 3.5% → 0% diagonal band at 30–62% |

### Graphite surfaces (Home, Settings, peek, toast)
| Token | Hex | Use |
|---|---|---|
| `notchBlack` | `#000000` *(sampled)* | Notch and every notch panel |
| `sidebar` | `#1F1F1F` | Home + Settings sidebars |
| `content` | `#1C1C1C` | Detail area bottom (top is black→`#141414` gradient) |
| `group` | `#2A2A2A` | Settings row groups |
| `groupRim` | white 7% | 1 pt border of groups |
| `divider` | white 7–8% | Row separators |
| `sidebarSelected` | `#3A3A39` | Selected settings sidebar item |
| `field` | `#2A2A2C` | Search fields, small square buttons |
| `suggestionCard` | `#3A3A3C` | The suggestion card |
| `toast` | `#2B2B2D` | Buddy "Done" toast |
| `peekBody` | `#1D1D1D`→`#1F1F1F` | Peek dropdown below its black top |
| `chip` | `#26272B` / `#262628` | Dark capsule buttons and chips |
| `userBubble` | `#2C2C2F` | User chat message bubble |

### Candy (primary button) — light periwinkle gloss
| Token | Hex |
|---|---|
| `candy0` top highlight | `#EFF4FD` *(sampled)* |
| `candy1` upper | `#CCE2FE` *(sampled)* |
| `candy2` mid | `#AFD3FF` *(sampled)* |
| `candy3` bottom | `#9ECAEE` *(sampled)* |
| `candyBorder` | `#2A2C9C` (dark indigo) |
| `candyDisabled` 0→3 | `#A9B2C6`, `#939DB3`, `#838EA6`, `#76809A` |
| `mint` 0→3 (Invite & Earn) | `#EFFCF2`, `#D3F2DB`, `#B7E7C5`, `#A2DAB2`, border `#5E9D72` |
| `white` 0→3 (No / Adjust / Change / Open) | `#FFFFFF`, `#F4F4F6`, `#E4E5E9`, `#D3D4DA`, border `#8D8E94` |

### Brand & cursor
| Token | Hex |
|---|---|
| `cursorBlue` (default) | `#5894F8` *(sampled)* |
| `cursorRed` | `#F17266` *(sampled)* |
| `cursorYellow` | `#D6B04C` *(sampled)* |
| `cursorGreen` | `#6DC797` *(sampled)* |
| `heroBlue` (big glowing triangle + glow) | `#2E6AF3`, triangle gradient `#3F7CFA`→`#2A62EE` |
| `bubbleBlue` (cursor speech bubble, annotation label) | `#4F86F7` |
| `introCaption` | `#3D6FF2` |
| `unreadDot` | `#3D8BF7` |
| `meterBlue` / `meterIdle` | `#4A7AF5` / `#34353F` |

### Peach (interview bubbles, speech chips)
| Token | Hex |
|---|---|
| `peachTop` | `#FDF0E3` |
| `peachBottom` | `#F5C9A2` |
| `peachBorder` | `#8C6A4E` (1 pt, 85%) |
| `peachText` | `#24170C` |

### Notch voice states
| State | Glow | Glyph |
|---|---|---|
| Listening | `#5FD3B0` mint *(video)* | bars `#A8F2D8` |
| Thinking | `#C83CD8` magenta *(video)* | dots `#FF9BD6` |
| Speaking | `#F28A3C` orange (peaks ≈ `#6D4122` on black = ~40%) *(sampled)* | bars `#F5B879` *(sampled)* |

### Status
| Token | Hex |
|---|---|
| Done dot | `#F0B08A` |
| Working dot | `#5894F8` |
| Idle dot | `#5E5E66` |
| Connected label | `#6DC797` |

### Cloud character palettes (light / body / shade / glow)
| Palette | light | body | shade | glow |
|---|---|---|---|---|
| blue | `#C4E8F3` | `#95CBEB` | `#7DB8E3` | `#8FD3FF` |
| pink | `#F7CFDB` | `#EBA4B9` | `#DE8BA4` | `#FFB3CB` |
| peach | `#FBE1CC` | `#F0BE9C` | `#E6A784` | `#FFC9A3` |
| green | `#D3F0D1` | `#9FD6A0` | `#86C68C` | `#A9F0B4` |
| coral | `#F9C6BC` | `#EE9C92` | `#E2857B` | `#FFAD9F` |

Avatar background circles (behind the cloud): yellow `#F7EDB8`, pink `#F3D3E0`, light blue `#CDE6F7`, lavender `#EDE6F7`. Suggestions avatar: gradient `#F69BC7` → `#B689EE` → `#8D8EF0` (top-left → bottom-right) with a white ✦ sparkles symbol.

## 2. Typography

Mac uses **SF Pro** (system). On Windows use **Segoe UI Variable** (Win 11) — closest metrics; or bundle **Inter** for cross-platform consistency (slightly wider; drop ~0.5 pt). Monospaced labels (`⌃ control`) use SF Mono → **Cascadia Mono**.

| Role | Size | Weight | Color |
|---|---|---|---|
| Onboarding title | 21 | Semibold | primary |
| Tour title | 19 | Semibold | primary |
| Card/onboarding subtitle | 13.5 | Regular, line spacing +2.5 | secondary, centered, max width 372 (480 on interview) |
| Notch card title | 16 | Semibold | primary |
| Notch card subtitle | 13 | Regular | secondary |
| Notch status word | 13 | Semibold | primary |
| Settings page title | 20 | Bold | primary |
| Settings page subtitle | 13 | Regular | secondary |
| Settings row title | 13.5 | Semibold | primary |
| Settings row subtitle | 11.5 | Regular | tertiary ×1.3 |
| Section label | 10.5 | Semibold, UPPERCASE, tracking 1.3 | `#76767C` |
| Sidebar item (settings) | 13.5 | Medium (Semibold when selected) | `#C4C4C9` / primary |
| Home list title | 14.5 | Semibold | primary |
| Home list subtitle | 13 | Regular | secondary |
| Peek list title / subtitle | 15 Semibold / 13.5 Regular | | |
| "Suggested for you" | 18 | Bold | primary |
| Suggestion title / body | 16 Semibold / 13.5 Regular (+2 line spacing) | | primary / `#C9C9CE` |
| Chat message | 14 | Regular | primary |
| Cursor bubble | 12.5 | Semibold | white |
| Interview bubble | 14 | Medium | peach text |
| Speech chip | 14 | Semibold | peach text |
| Candy button label | 15 (16–16.5 on onboarding) | Semibold, black, 1 px white shadow below | black |
| Key cap glyph / label | 30% / 13% of cap size | Semibold / Medium | |
| Shortcut key label | 11 | Medium, monospaced | primary on `#3A3A3C` |

## 3. Radii

| Element | Radius |
|---|---|
| Onboarding / tour card | 14 (continuous / squircle) |
| Notch idle bottom corners | 10 |
| Notch cards | 14 |
| Text-mode panel | 18 |
| Peek / Home window | 20 |
| Notch top "ears" (concave) | 6 |
| Home junction fillets (concave) | 10 |
| Settings groups | 12 |
| Selection tiles (voices, styles, cursor colors) | 14–16 |
| Sidebar selected row (Home) | 14 |
| Sidebar selected item (Settings) | 9 |
| Suggestion card | 20 |
| Toast | 18 |
| Modal | 18 |
| Peach bubble | 12; speech chip 17 (capsule-ish) |
| Cursor bubble | 6 |
| Key cap | 13% of size (84 → 11) |
| Search field / small buttons | 8 |
| All buttons, chips, toggles | full capsule |

Use **continuous (squircle) corners** where possible — on Windows a plain rounded rect is acceptable; for a closer match use a superellipse path (see 05).

## 4. Spacing & sizes (frequently used)

| Thing | Value |
|---|---|
| Candy button height | 40 (onboarding/tour), 38 (notch cards), 31–32 (sidebar/modals), 30 (Upgrade), 28 (Connect), 22–24 (peek Upgrade) |
| Candy horizontal padding | 22–26 |
| Settings content padding | leading 28, trailing 30, top 76 (leaves room for window controls), bottom 30 |
| Settings row | padding 14 h / 11 v, min height 56 |
| Sidebar widths | Home 257, Settings 200 |
| Profile panel width | 320 |
| Preview pane width | 430 (560 expanded) |
| Peek row | avatar 46, row height ≈ 63, leading 26 |
| Home list row | avatar 39, height 57 |
| Stack avatar | 40, spacing 8 |
| Toast width | 272, padding 12 |

## 5. Shadows

| Element | Shadow |
|---|---|
| Onboarding card | black 55%, blur 30, y +18 |
| Notch panels (expanded) | black 45%, blur 22, y +10 |
| Home window | black 50%, blur 26, y +14 |
| Toast | black 45%, blur 18, y +8 |
| Modal | black 50%, blur 30, y +12 |
| Artifact card | black 45%, blur 10, y +6 |
| Key cap | black 45%, blur 6, y +3 (+ blue 55% blur 10 when pressed) |
| Cursor triangle | its own color 75%, blur 5 |
| Cursor bubble | `#4F86F7` 55%, blur 9 |
| Cloud mascot | palette glow 75%, blur 9% of width |
| Stack avatar | palette glow 85%, blur 22% of size |
| Hero triangle | `#2E6AF3` 80%, blur 18% of size + radial glow circle |

(SwiftUI `radius` ≈ Gaussian blur radius; on Windows `DropShadowEffect.BlurRadius` ≈ 2× this value.)

## 6. Materials

Two surface types:

**A. Frosted glass — the setup window (welcome flow + 7-step tour) and its buttons.**
- Real *behind-window* blur of whatever is under the window (desktop, other apps). macOS: `NSVisualEffectView`, `blendingMode = .behindWindow`, `material = .hudWindow`, `state = .active`, clipped with a rounded-rect `maskImage` (radius 14).
- Dark navy tint on top, diagonal (top-left → bottom-right): `#1F2032` @ 50% → `#13151F` @ 58% (at 45%) → `#0D0F19` @ 66%.
- **No sheen band / no center flare** on glass (it reads as a flare once the background is visible).
- Rim: 1 pt diagonal gradient white 30% → 10% → 18%.
- Shadow drawn **only outside** the card (black 45%, blur 28, y +18), masked so it never darkens the glass.
- Glass candy button: light within-window blur (`.ultraThinMaterial`) + candy gradient at 88% / 76% / 68% / 80% opacity, white top specular (75% → 0), white rim gradient 85% → 25% → 55%, inner indigo border at 45%, soft candy-blue glow (`#AFD3FF` 25%, blur 10, y +2). **No bottom reflection line** on the glass variant.
- Hero triangle is **static** (no pulse/scale), with a static radial glow.

**B. Opaque — everything else.** Notch and notch cards are pure black (they must merge with the physical notch). Home, Settings, peek, toast and modals are opaque graphite. Their "glass" feel comes from hairline rims, subtle gradients, colored glows and the solid candy buttons (which *do* keep the bottom reflection line).

Windows mapping: use DWM backdrop blur for A (`DwmSetWindowAttribute(DWMWA_SYSTEMBACKDROP_TYPE, DWMSBT_TRANSIENTWINDOW)` = Acrylic, Win 11 22H2+; or `SetWindowCompositionAttribute` ACCENT_ENABLE_ACRYLICBLURBEHIND on Win 10) with the same tint drawn on top. See 09.
