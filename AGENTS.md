# Agents' notes

## Syncing with core

The native map (`meteocool/NativeMap/`) follows core's `develop`. Core is
ahead most of the time; a sync ports what it has gained since the last one.

### What records the state
- `scripts/core-sync.json` is the ledger. `core` is the core commit the port
  is synced to. `pending` lists older commits skipped so far. `webOnly`
  (never ported, such as the WebGL tile cache) and `unported` (not yet) set
  core files aside, each with a reason.
- A Swift file names the core files it ports in a comment, as
  `lib/archive.ts` or `StormPanel.svelte`. That is the map from core to
  Swift, and `scripts/core-sync.py` reads it. Keep the names current, with
  enough of the path to tell `lib/cellPulse.ts` from `layers/cellPulse.ts`.

### How a sync goes
1. `scripts/core-sync.py` lists core's commits since the ledger's, and for
   each changed file the Swift files that port it. `NEW` marks a file that
   nothing ports and the ledger omits.
2. `scripts/core-sync.py export` writes core at `origin/develop` to
   `build/core`, emptied first. Read core there, not in the core checkout,
   which may be on another branch. `git -C ../core show <sha>` shows what a
   commit changed.
   - Core moves while a sync is under way. To port up to a chosen commit,
     pin every step to it: pass `--ref <sha> --no-fetch` to `status`,
     `export`, `coverage` and `mark` alike (`mark <sha> --no-fetch`).
3. Port commit by commit, in core's order, one iOS commit per core feature
   with core's subject where it fits. For a core file:
   - rules (`src/lib/*.ts`) go into a `*Rules.swift` with no app
     dependencies, rule for rule, and core's `scripts/tests/*.test.ts` into
     `tests/*Check.swift`, compiled and run by `scripts/check.sh`;
     what needs the app's own classes gets a hosted test in `meteocoolTests/`;
   - a component (`*.svelte`) becomes a SwiftUI view that keeps core's
     behaviour and wording and follows the design notes below;
   - a layer (`src/layers/`, `src/caps/`) becomes a `NativeMapFeature`
     (NativeMapFeature.swift), added in NativeMapView.swift;
   - a new route goes into NativeMapEndpoints.swift, a socket event through
     `socketEvent`, a link parameter into NativeMapLink.swift and the
     feature's `open` and `linkParameters`;
   - strings come from `scripts/core-strings.py build/core`, never by hand,
     and the radars' pages (facts and texts) from
     `scripts/core-radar-info.py build/core`.
4. A core change with no native counterpart goes into the ledger's
   `webOnly` or `unported` with its reason, so the next sync does not weigh
   it again.
5. `scripts/check.sh` and `scripts/build.sh` pass, and the UI tests for what
   changed pass on a simulator (`MC_SIMULATOR_UDID` pins `scripts/test.sh`
   to one when others are booted). Then `scripts/core-sync.py mark`, and
   `scripts/core-sync.py coverage` lists nothing new. A core test is matched
   by its name (`x.test.ts` with what names `x.ts`): one named otherwise is
   cited by its own name in its Check, or set aside.

## Design: Apple's guidelines first

The native map (`meteocool/NativeMap/`) ports core's web frontend. Keep
core's behaviour, data and wording, but the look and feel may deviate from
core: where core's web design and Apple's Human Interface Guidelines
disagree, follow Apple. The app should feel like a modern iOS app, not a web
page in a frame.

Summary of the HIG as of iOS 26/27 (Liquid Glass), from
developer.apple.com/design/human-interface-guidelines (materials, sheets,
buttons, sliders, layout, color, typography, accessibility, motion, haptics,
maps) and "Adopting Liquid Glass":

### Layers and Liquid Glass
- Two layers: content (the map, the storm panel's body) and a functional
  layer of controls and navigation that floats above it in Liquid Glass.
- No Liquid Glass in the content layer. The one exception is a transient
  control (a slider's or toggle's knob) while it is being touched. In the
  content layer, use standard materials (ultraThin … thick) and vibrant
  semantic colours (`label`, `secondaryLabel`, `fill`, `secondaryFill`, …).
- Use glass sparingly, only on the most important controls. Don't stack
  glass on glass or crowd glass elements together.
- Prefer system components and styles, which adopt glass automatically:
  bars, sheets, popovers, menus, `Slider`, `Toggle`, `Picker`,
  `.buttonStyle(.glass)` / `.glassProminent`, `glassEffect(_:in:)`,
  `GlassEffectContainer`. Remove custom backgrounds from bars, sheets and
  popovers; they fight the system's glass and scroll-edge effects.
- Regular glass by default, especially over busy backgrounds or with a lot
  of text. Clear glass only over visually rich media. Over bright content it
  needs a dark dimming layer of about 35 %.
- Colour on glass is for emphasis only: a primary action or a status. Glass
  takes its colour from the content behind it.
- Rounded shapes are concentric with their container and the hardware
  (`ConcentricRectangle`, `containerShape`). Don't hard-code control
  metrics the system already provides.
- Respect the system's glass settings: Reduce Transparency, Increase
  Contrast, and the iOS 27 Liquid Glass opacity preference. Custom glass
  must look right under each.

### Sheets and panels
- On iPhone, a resizable sheet has a grabber, medium and large detents for
  progressive disclosure, and swipe to dismiss. It also has a Close button,
  because a gesture needs an onscreen alternative.
- Show one sheet at a time. Keep the selected thing on the map visible while
  its sheet or card is up.
- Half sheets are inset and let the map peek through. Keep content clear of
  the rounder corners. On iPad, prefer form or page sheets, or a floating
  panel.

### Controls
- Prefer system controls. Customise a control only when it adds value, as
  the cut dial does (an angle has no ends). A custom control still needs a
  press state, VoiceOver support and familiar directions.
- Hit regions are at least 44×44 pt. Leave about 12 pt around bezelled
  controls and about 24 pt around unbezelled ones.
- Mark the preferred choice with style (prominent vs. bordered), not size.
  Use SF Symbols for common actions, each with an accessibility label.
  Don't mix text and icons within one group.
- Use segmented controls for mutually exclusive modes and menus for longer
  lists. Toolbars group related items.

### Type, colour, layout
- Use system text styles (`.body`, `.subheadline`, `.footnote`, …) so
  Dynamic Type works, and check the largest accessibility sizes. Avoid fixed
  point sizes for text people read. Section headers use title-style
  capitalisation, never all caps.
- Use system and semantic colours, with light, dark and increased-contrast
  variants. Meet contrast minimums (WCAG/APCA) in both appearances, and
  don't convey anything by colour alone.
- Lay out by size class, not device type, and use safe areas and layout
  guides. Order content by importance, group related items, and use
  progressive disclosure.

### Motion and haptics
- Motion should be purposeful, brief and cancellable, and should follow the
  finger. Avoid animating frequent interactions. Honour Reduce Motion: a
  still alternative, never a broken one.
- Use system haptic patterns for their documented meaning, such as
  selection for detents and success or error for outcomes. Use them
  sparingly and always together with something visible.

### Maps
- The map stays interactive (pan, zoom, rotate). Mark the selected element
  clearly, and cluster overlapping annotations.
- Keep Apple's logo and legal link visible, padded from custom controls, and
  not moving with the interface.
- Make sure custom controls contrast enough with the map below them.

### Accessibility, always
- VoiceOver labels, values and adjustable actions on every custom control.
  Every gesture has an onscreen alternative. Support Voice Control, Switch
  Control and keyboard navigation through standard controls.

### In this codebase
- `chromeGlass(_:in:interactive:)` (ChromeTheme.swift) is the map's glass
  chrome: system Liquid Glass on iOS 26 and later, with a solid fill under
  Reduce Transparency. Pass `interactive: true` on buttons.
- `hitTarget()` gives a smaller control its 44 pt hit region without changing
  its look.
- `scaledFont(_:weight:relativeTo:digits:)` keeps a custom point size but
  scales it with Dynamic Type. Use it, or a text style, for every font. A
  `Canvas` drawing's labels are the exception and stay fixed.
- `chromeTypeSize()` caps the controls over the map at xxxLarge. Sheets and
  panels scale fully; switch layouts at accessibility sizes, as the storm
  panel's readings do.
- `sheetFill(dark:)` and `panelFill(dark:)` draw the phone sheets and wide
  panels: the system's glass sheet with a standard material for text-heavy
  content, regular glass for floating panels, and core's fill before iOS 26.
