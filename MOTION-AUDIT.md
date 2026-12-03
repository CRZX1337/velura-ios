# Velura — motion audit

Read-through of the UI at `473025c` on branch `motion/ergo`. Scope: every file in
`Velura/` and `VeluraLiveActivity/`, plus `HARNESS.md` and `ANALYSIS.md`. This is a
source audit only — there is no Apple SDK on this machine, so nothing here is a
rendering claim. Line numbers refer to the files as they stood before the motion
pass.

## 1. Motion inventory

### 1.1 Tokens — `Velura/VeluraMotion.swift:3-19`

| Token | Value | Used for |
|---|---|---|
| `selection` | spring 0.34 / 0.84 | pickers, filter/range/target capsules, toggles |
| `morph` | spring 0.42 / 0.86 | Drive control cluster, cockpit layout, sheets |
| `content` | spring 0.44 / 0.90 | list/empty-state changes, media widget, entrances |
| `stateChange` | smooth 0.26 | overspeed, GPS, badges, metric values |
| `tabChange` | smooth 0.28 | first-launch gate, tab selection |
| `gauge` | smooth 0.36 | legacy `SpeedometerGauge` in `ContentView` |
| `ambient` | smooth 0.65 | backdrop glow intensity |
| `press` | spring 0.22 / 0.82 | press scale/brightness |

`animation(_:reduceMotion:)` currently returns `nil` for Reduce Motion and
`transition(_:reduceMotion:)` returns `.identity` — i.e. every reduced-motion
path is a hard cut, not a calm crossfade. Several call sites also bypass the
helpers with raw `.smooth(duration:)` literals.

### 1.2 Call-site census (Swift sources only)

| API | Sites | Notes |
|---|---|---|
| `withAnimation` | 34 | 31 go through `VeluraMotion`; `VeluraGauge` uses raw `.smooth`; `DriveView`/`FirstLaunchSetupView` compute a local `motion` |
| `.animation(_:value:)` | ~80 | Most use `VeluraMotion`. Raw literals at `DriveView.swift:151,205`, `DriveHistoryView.swift:399`, `ActiveDriveAccessory.swift:33`, `VeluraGauge.swift:74,271` |
| `.transition` | 31 | All but four use `VeluraMotion.transition`; the four raw ones are the onboarding step swap (`FirstLaunchSetupView.swift:51-60`) and the first-launch gate (`ContentView.swift:68,71`) |
| `matchedGeometryEffect` | 5 | settings range (`ContentView.swift:1022,1046`), history filter (`DriveHistoryView.swift:450`), insights period (`DrivingInsightsView.swift:191`), Drive Mode layout (`DriveModeView.swift:353`), acceleration target (`AccelerationTestView.swift:142`) |
| `matchedTransitionSource` + `navigationTransition(.zoom)` | 1 pair | `DriveHistoryView.swift:547` → `DriveHistoryView.swift:841`; intact and correctly keyed by `drive.id` |
| `GlassEffectContainer` / `VeluraGlassGroup` | 11 | `VeluraGlass.swift:300`, `DriveView.swift:225`, `DriveModeView.swift:237,921`, `ActiveDriveView.swift:176,237`, `DriveRouteView.swift:330`, `DriveHistoryView.swift:767` |
| `glassEffectID` | 20 | All in the containers above; morph identity is present on Drive controls, cockpit header/actions, map chrome, detail actions |
| `glassEffectTransition` / `glassEffectUnion` | 0 | No explicit glass morph transitions; morphs rely on `glassEffectID` + container + animated state |
| `contentTransition(.numericText(...))` | 21 | Speed, metrics, Live Activity, insights, accessory |
| `contentTransition(.opacity)` / `.symbolEffect(.replace)` | 5 | Primary action titles/symbols, acceleration title |
| `symbolEffect` | 4 | Overspeed pulse (`ContentView.swift:124`, gated by `!reduceMotion`), three `.replace` swaps |
| `phaseAnimator` / `keyframeAnimator` | 0 | — |
| `sensoryFeedback` | 18 | Selection/impact/success; haptics are already independent of Reduce Motion |
| `TimelineView` | 8 | `DriveView.swift:172`, `DriveModeView.swift:165`, `ActiveDriveAccessory.swift:20`, `ActiveDriveView.swift:339,348`, `AccelerationTestView.swift:213`, plus Live Activity timer text |
| `repeatForever` | 0 | The only repeating animation is the overspeed `symbolEffect(.pulse)`, which is event-driven |

### 1.3 Idle / battery observations

- `VeluraAmbientBackdrop` (`VeluraGlass.swift:113-124`) only animates when
  `intensity`, `isWarning` or `isActive` changes. There is no free-running
  ambient animation. Good.
- `DriveView.swift:172` and `DriveModeView.swift:165` use
  `TimelineView(.periodic(from: .now, by: 1))` unconditionally. They wake once a
  second even when the session is idle/paused and the displayed duration cannot
  change. `ActiveDriveAccessory.swift:20` and `ActiveDriveView.swift:339,348`
  have the same shape while a paused drive is on screen.
- `AccelerationTestView.swift:213` already pauses its `.animation` schedule
  unless timing. That is the correct pattern.
- The overspeed pulse (`ContentView.swift:124`) is `isActive` only while the
  warning is true, so it never runs at idle.

## 2. Screen-by-screen findings

### 2.1 Drive — idle / active / paused / warning (`DriveView.swift`, `VeluraGauge.swift`, `ContentView.swift:148-289`)

Already moves:
- Gauge entrance: arc/ring sweeps from 0, labels and readout settle in
  (`VeluraGauge.swift:73-77, 162-164, 279-280`).
- Sweep and tip: arc/ring trim and the indicator dot follow `progress` with the
  same local `gaugeAnimation`; numeric readout uses `.numericText`.
- Start/pause: primary symbol `.replace`, title `.opacity`, glass controls
  morph via `glassEffectID` + `.animation(motion, value:)`
  (`DriveView.swift:262-292, 315`).
- Overspeed banner: top move + opacity, driven by
  `ContentView.swift:177-186`; warning icon pulses while active.

Cuts / pops:
- The reset affordance appears with a raw scale transition
  (`DriveView.swift:119`) while its parent animates with `motion`; under Reduce
  Motion the scale still runs because the transition is not reduce-aware.
- The Route/Finish ↔ 0–100 control swap (`DriveView.swift:237-258`) has no
  explicit transition; it depends on the container animation and default
  insertion, so the spatial story of the glass morph is implicit.
- GPS capsule (`DriveView.swift:151`) and metric values (`DriveView.swift:205`)
  use raw `.smooth` animations that ignore Reduce Motion.

Reduce Motion:
- `DriveView.motion` (`DriveView.swift:49-51`) and `VeluraGauge`
  (`VeluraGauge.swift:51-53,74`) shorten to 0.18–0.20 s, but the gauge's label
  (`:163`) and readout (`:280`) still **scale** from 0.92/0.94. The reduced path
  should remove scale, not just shorten it.
- Overspeed banner, control cluster and reset transitions all become `.identity`
  / `nil` through `VeluraMotion` (hard cuts).

Idle:
- `DriveView.swift:172` ticks every second at idle (see §1.3).

### 2.2 Drive Mode — Cockpit and Map (`DriveModeView.swift`)

Already moves:
- Layout switch: matched capsule (`DriveModeView.swift:328-365`), cockpit
  crossfade + 0.98 scale (`:167-173`), and `morph` on `layoutRawValue` (`:194`).
- Media widget insert/remove (`:177-180,195`), guidance banner (`:535-538`),
  finish action (`:947-969`), map camera moves (`:694-713`).
- Gauge uses the same `VeluraGauge` instrument.

Cuts / pops:
- `cockpitMap` ↔ `VeluraAmbientBackdrop` (`:152-160`) is an unlabelled `if`
  branch; only the surrounding animated layout change gives it a default fade.
- Opening/closing Drive Mode is a system `fullScreenCover` slide. The content
  inside has no settle/entrance, so the cover arrives fully "flat" while the
  gauge then sweeps on its own schedule.

Reduce Motion:
- All `VeluraMotion.transition` calls become `.identity`; the layout change
  loses the crossfade it is supposed to keep.

Idle:
- `DriveModeView.swift:165` ticks every second even when the drive is idle or
  paused; the map itself is event-driven.

### 2.3 Drives list (`DriveHistoryView.swift`)

Already moves:
- Empty/no-matches/filter-empty states have opacity + 0.98 scale transitions
  (`:154-164`); filter capsule uses `matchedGeometryEffect` (`:450`); rows have
  an insertion move/opacity and a `scrollTransition` (`:187-192`); summary
  numbers use `.numericText`.

Cuts / pops:
- Loading → content and empty ↔ populated are separate `if` branches with no
  explicit transition on the `ProgressView` or the `LazyVStack` (`:148-204`);
  they rely on the two `.animation` modifiers (`:211-212`) and default
  behaviour.

Reduce Motion:
- `scrollTransition` (`:188-192`) always applies 0.7 opacity and 0.98 scale;
  Reduce Motion does not remove the scale.
- Empty-state scale transitions collapse to `.identity` via `VeluraMotion`.

Idle:
- No free-running animation. The route preview is a static `Canvas`.

### 2.4 Drive detail (`DriveHistoryView.swift:688-892`)

Already moves:
- Zoom transition from the row thumbnail is present and correctly paired:
  `matchedTransitionSource(id: drive.id, …)` (`:547`) and
  `.navigationTransition(.zoom(sourceID: drive.id, …))` (`:841`). No change
  needed; verified by source inspection.
- Glass action buttons share `detailActionsGlassNamespace` (`:767-817`).

Cuts / pops:
- Metric values are static; there is no numeric transition on distance,
  duration or top speed (`:878-891`). They do not need one on a static record,
  but unit changes while the screen is open currently swap instantly.

### 2.5 Driving Insights (`DrivingInsightsView.swift`)

Already moves:
- Period picker matched capsule (`:191`), period/empty/content transitions
  (`:107-129`), chart bars grow from zero with a per-index delay (`:283-291`),
  numeric summary (`:211-216`), tooltip (`:233-236`).

Cuts / pops:
- `distanceSummary` and metric tiles rely on ancestor `.animation` for their
  `.numericText`; the values themselves carry no value-scoped animation, so
  period changes can read as a text swap rather than a roll.
- Empty ↔ chart/metrics switches are animated only by the ancestor
  `.animation(content, value: store.drives.count)`.

Reduce Motion:
- Bar delays and transitions become `nil`/`.identity`; the bars still jump to
  their final height (which is acceptable) but the surrounding sections cut.

Timing:
- Bar stagger is `0.03 × index` (`:287`) on top of a 0.44 s spring. For a
  7-bucket week that is 180 ms of stagger; for denser periods the delay grows
  unbounded and should be capped.

### 2.6 Acceleration test (`AccelerationTestView.swift`)

Already moves:
- Target capsule (`matchedGeometryEffect`, `:142`), custom target slider
  insert (`:37-40`), result state crossfade (`:211,267-268`), numeric timer
  with a paused `.animation` timeline (`:213-250`), new-best badge (`:318`),
  attempt history (`:44-47`).

Cuts / pops:
- `customTargetControl` declares the same transition twice (call site `:39`
  and inside the control `:200`), which is redundant rather than harmful.
- Result value colour changes are covered by `stateChange`.

Reduce Motion:
- Badge scale and all `VeluraMotion` transitions collapse to identity; the
  timer keeps updating (data, not decoration), which is correct.

### 2.7 Settings (`ContentView.swift:291-347, 373-521, 927-1055`)

Already moves:
- `rangePicker` custom slider has a move/opacity transition and
  `selection` animation (`:964-1005`); range capsule uses
  `matchedGeometryEffect` (`:1022,1046`); dial/theme checkmarks scale in
  (`:545,613`).

Cuts / pops:
- `if overspeedWarningEnabled { warningThresholdRow }` (`:303-305`) has no
  transition and no animation keyed to `overspeedWarningEnabled`; the Form row
  appears/disappears as a hard insert.
- `rangeSettingsPage` and `appearanceSettingsPage` are plain navigation pushes;
  the system push is the correct spatial model.

### 2.8 Onboarding (`FirstLaunchSetupView.swift`)

Already moves:
- Whole-screen entrance opacity/offset (`:78-87`), step indicator capsule
  width (`:280-287`), authorization-driven content animation (`:234`), gauge
  entrance via `VeluraGauge`.

Cuts / pops:
- Step transitions (`:48-62`) are raw asymmetric moves, not routed through
  `VeluraMotion`; with Reduce Motion the surrounding `withAnimation(motion)`
  is short but the **move** still happens.

### 2.9 Active-drive bottom accessory (`ActiveDriveAccessory.swift`, `ContentView.swift:169-174`)

Already moves:
- The accessory itself is the system `tabViewBottomAccessory` expanding bar;
  its appearance/removal is owned by `TabView`.
- Speed uses `.numericText` + a raw 0.25 s animation (`:32-33`).

Cuts / pops:
- Recording/paused subtitle and the play/pause symbol swap without a content
  transition (`:35-38,56-57`).
- Appearance is gated by `selectedTab != .drive && (isSessionActive ||
  hasUnfinishedSession)` (`ContentView.swift:169`); there is no app-side
  transition to tune, but the content should still settle calmly when the
  system presents it.

Reduce Motion:
- The raw speed animation ignores Reduce Motion.

### 2.10 Live Activity (`VeluraLiveActivity/VeluraLiveActivity.swift`)

- Numeric text only (`:235,364,388`). There are no app-driven animations to
  make reduce-aware; ActivityKit owns the update/alert transitions. Deliberate
  no-touch.

## 3. Ranked gaps and concrete fixes

| # | Impact | Gap | Fix |
|---|---|---|---|
| 1 | High | Reduce Motion is implemented as `nil`/`.identity` everywhere, so every state change is a hard cut (`VeluraMotion.swift:13-19`) | Add `VeluraMotion.reduced` (calm ~0.18 s) and make `animation(_:reduceMotion:)` return it and `transition(_:reduceMotion:)` return `.opacity`. One change upgrades every existing call site to a short crossfade. |
| 2 | High | Drive control swap (Speed/test ↔ Route/Finish) and reset button rely on implicit/raw transitions (`DriveView.swift:119,237-258`) | Route the reset transition and secondary buttons through `VeluraMotion.transition`; keep the glass morph as the spatial explanation. |
| 3 | High | Gauge reduced path still scales labels/readout; entrance and readout use raw durations (`VeluraGauge.swift:51-53,74,163,271,280`) | Tokenize entrance/readout; make scale conditional on `!reduceMotion`; use an opacity content transition for the number when reduced. |
| 4 | High | Drive Mode layout map/backdrop swap is an unlabelled cut and the cover content has no entrance (`DriveModeView.swift:152-160`) | Add an explicit opacity transition to both branches and a short content settle on open. |
| 5 | Medium | Settings overspeed threshold row hard-inserts (`ContentView.swift:303-305`) | Add a move+opacity transition and key a `stateChange` animation to `overspeedWarningEnabled`. |
| 6 | Medium | History loading/empty/populated branches lack explicit transitions (`DriveHistoryView.swift:148-204`) | Add `VeluraMotion.transition(.opacity)` to the loading and list branches so empty ↔ populated crossfades. |
| 7 | Medium | History `scrollTransition` scales under Reduce Motion (`DriveHistoryView.swift:188-192`) | Make opacity/scale phase values identity when `reduceMotion` is on. |
| 8 | Medium | Insights metric values and summary rely on ancestor animation; bar stagger is unbounded (`DrivingInsightsView.swift:211-216,283-291,439-443`) | Add value-scoped numeric animations and cap the stagger at ~0.16 s. |
| 9 | Medium | Accessory speed/subtitle/symbol changes are raw or unanimated (`ActiveDriveAccessory.swift:32-38,56-57`) | Tokenize the numeric animation, add symbol replace and state-change animation. |
| 10 | Medium | Onboarding step moves ignore Reduce Motion (`FirstLaunchSetupView.swift:48-62`) | Route both step transitions through `VeluraMotion.transition` so reduced becomes a crossfade. |
| 11 | Low | Four `TimelineView`s tick at 1 Hz while idle (`DriveView.swift:172`, `DriveModeView.swift:165`, `ActiveDriveAccessory.swift:20`, `ActiveDriveView.swift:339,348`) | Use the existing paused `.animation(minimumInterval: 1, paused:)` pattern, paused when the session is not active. |
| 12 | Low | Raw metric animations bypass tokens (`DriveView.swift:151,205`, `DriveHistoryView.swift:399`) | Move them onto `VeluraMotion.stateChange` via the reduce-aware helper. |

## 4. Deliberately out of scope

- No copy, colour, layout, glass-rule or information-architecture changes.
- No new `glassEffectTransition`/`glassEffectUnion` morphs; the existing
  `glassEffectID` + container morphs are already the right mechanism and are
  left intact.
- Live Activity stays untouched: it has no app-driven animation.
- `VeluraTests/` and `VeluraUITests/` stay untouched.
- The static `SpeedometerGauge` in `ContentView.swift` is legacy/unreferenced
  by the current UI (the product uses `VeluraGauge`); only its existing token
  use is left as-is.
