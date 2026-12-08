# Velura — Design System

The one document a change has to agree with. If a screen disagrees with this
file, one of them is wrong.

## 1. Principles

1. **One hero per screen.** Drive is the instrument. Drive Mode is the road.
   History is the timeline. Settings is a list. Two things never compete for
   attention.
2. **Structure, not cards.** Hierarchy comes from position, size and contrast,
   not from another rounded surface. Cards are for equal peers (drive rows),
   never for a single fact.
3. **Colour means something.** One accent for interaction, red for warning,
   green for success. No decorative green on a maximum.
4. **Glass is the canopy.** Glass only on floating chrome. Content is opaque,
   calm and high-contrast. Never glass on glass.
5. **Motion is an object, not an effect.** Every transition explains where
   something came from. Anything else stays still.

## 2. Tokens

Defined in `Velura/VeluraTheme.swift`. Views read these; no literal radii,
spacing or sizes.

| Token | Value | Use |
|---|---|---|
| `Radius.sheet` | 28 | Sheets, full-screen cards |
| `Radius.card` | 20 | Content cards, HUD containers |
| `Radius.thumbnail` | 14 | Route thumbnails, small tiles |
| `Radius.control` | 12 | Inline controls, chips |
| `Spacing.hairline` | 4 | Label to value |
| `Spacing.tight` | 8 | Inside a row |
| `Spacing.gutter` | 20 | Screen gutter |
| `Spacing.section` | 24 | Between sections |
| `Spacing.page` | 32 | Between screens of content |

## 3. Colour

- **Canvas** `#060B11` — one value. A single soft accent glow may react to
  speed; it never loops.
- **Accent** `#45C9FA` (signal cyan) — interactive elements only.
- **Warning** `#FF574F`, **Success** `#57E8BA` — status only.
- **Text** primary 98 %, secondary 72 %, tertiary 52 % white.
- **Surface** 6 % white + 0.5 pt hairline. No shadows on content.

Contrast floor: 4.5:1 for text, 3:1 for icons and borders, against the darkest
and the lightest surface, in Light and Dark.

**Measured (WCAG, December 2026):** Dark — primary 19.34, secondary 9.13,
accent 10.36, ink-on-accent 9.61, white-on-button 5.84, success 12.84,
warning 6.31. Light — primary 16.63, secondary 6.53, accent 4.65,
white-on-button 5.84, success 6.48, warning 6.55.

## 4. Typography

- **SF Pro Display Semibold** for the instrument number and screen titles.
- **SF Pro Text** for everything else.
- Rounded design is retired except for the gauge number.
- Scale: 34 / 28 / 22 / 17 / 15 / 13 / **11 minimum**.
- Values use `.monospacedDigit()`; units may be uppercase, labels are sentence
  case.
- Explicit sizes go through `AdaptiveFont`, which follows the system Dynamic
  Type curve. No `minimumScaleFactor` on essential labels.

## 5. Glass

- `Glass.regular` for text-bearing controls; `Glass.clear` only over map or
  photo.
- `interactive()` on everything tappable.
- Neighbouring glass lives in one `GlassEffectContainer` and morphs by
  `glassEffectID`.
- Content cards use `veluraContentCard`, never glass.
- Reduce Transparency: the system handles it. Do not re-frost manually.

## 6. Motion

| Layer | Duration | Curve |
|---|---|---|
| Feedback | 80–150 ms | Critically damped spring |
| Transition | 250–420 ms | One spring, interruptible |
| Ambient | ≤ 650 ms | Eased, pauses on interaction |

Signature moves: gauge → Drive Mode morph, history row → detail zoom,
control cluster morph, speed/test segment swap.

Reduce Motion: calm crossfades at 180 ms, no scale or parallax, haptics stay.

## 7. Components

| Component | Owner | Rule |
|---|---|---|
| `VeluraGauge` | `VeluraGauge.swift` | Never wears glass; sits on content |
| `MetricStrip` | Drive | One opaque surface, three columns |
| `PrimaryAction` | Drive / Drive Mode | Exactly one per screen, `.glassProminent` |
| `GlassCluster` | Drive Mode | All floating controls in one container |
| `SectionHeader` | History / Settings | Sentence case, 13 pt, secondary |
| `EmptyState` | History / Insights | `ContentUnavailableView` + one action |

## 8. Screen contracts

- **Drive:** fixed header, instrument 45–55 %, metric strip, one primary,
  secondary actions behind the menu. No scrolling of the instrument.
- **Drive Mode:** status always visible, close confirms while a route runs,
  MapKit attribution unobstructed, landscape has its own composition.
- **History:** native large title, one calendar (Monday), swipe delete with
  undo, detail shows every stored metric and a map hero.
- **Settings:** four sections — Units, Driving, Appearance, About. Nothing
  else.
- **Onboarding:** two steps, system text styles, one primary each, Skip always
  reachable.

## 9. Accessibility

- Dynamic Type to AX5 without clipping.
- VoiceOver reads in visual order; every icon-only control has a label.
- Reduce Motion and Reduce Transparency both have a designed path.
- Interactive targets are at least 44×44 pt.

## 10. Acceptance

A change passes when: one primary action per screen, no glass on content, no
text below 11 pt, contrast floors met in Light and Dark, every transition
explains space, and Reduce Motion is a calm fade rather than a cut.
