# Theming

Parallax themes restyle the browser's own chrome (tabs, toolbar, menus, popups, settings, the
assistant column and the new-tab page). Web content is never recolored.

## Where styling lived before

- **Colors**: `Theme` (UI/Theme.swift) held every chrome color as a `static let` pair of
  dark/light hex values. About 600 call sites read them (`Theme.text`, `Theme.surface`, …).
  A few AppKit views read `NSColor` twins (`Theme.textNS`, `Theme.windowNS`).
- **Radii**: `Theme.Radius` existed (2–3 pt) but almost nothing used it. About 120 views
  hard-coded `Rectangle()` for backgrounds, borders and clips, which is what made the UI square.
- **Fonts**: `Typeface` named three bundled faces (Aldrich, Open Sans, Geist Mono) and the
  `Font.ui / .display / .dataMono` helpers built every SwiftUI font from them.
- **Spacing**: `Theme.Space` (used mostly by the assistant column) plus literal paddings.
- **Labels**: the uppercase "console" voice came from `.textCase(.uppercase)` at ~30 sites.

So colors and fonts were already centralized; shapes, density and label case were not.

## Design

- `ThemeSpec` (UI/ThemeSpec.swift) is a Codable value: a name, a dark and a light palette
  (one hex color per `ColorRole`), corner radius, density, fonts (display/body/mono family,
  size scale, uppercase labels) and a new-tab background (none, color, gradient, image with dim).
  Missing keys decode to the default theme, so older or hand-written files still load.
- `ThemeManager` (UI/ThemeManager.swift) is an `@Observable` singleton holding the active spec
  and a resolved token set. `Theme.text` and friends became computed properties that read it, so
  every call site stayed the same and SwiftUI's observation re-renders any view whose body read a
  token when the theme changes. AppKit consumers listen for `ThemeManager.didChange`.
- Shapes go through `Theme.controlShape / cardShape / panelShape` (`RoundedRectangle` with the
  theme's radius). With radius 0 they are exactly the old rectangles. Hairline dividers, accent
  bars and hit-test shapes stay `Rectangle()`.
- Density scales `Theme.Space`, the toolbar and address field heights.
- `.textCase(Theme.labelCase)` replaces the hard-coded uppercase.
- Built-in presets live in `ThemePresets`. Custom themes are saved app-wide. Import/export uses a
  `.parallaxtheme` JSON file; an image background is embedded as base64 so the file is self-contained.
- Editor: Settings ▸ Appearance (`parallax://settings/appearance`). Edits apply live to every
  window (the window is the preview) plus a mini preview card; "Revert" restores the theme that
  was active when you opened the page.

## App-wide vs per-profile

Themes are **app-wide** for now, like the light/dark setting. Per-profile themes (Chrome's model)
would need each window to read colors from its own environment instead of the static `Theme`
tokens: changing ~600 call sites plus helpers typed as `Color`, so two windows of different
profiles could show different themes side by side. The data model is ready for it (a spec per
profile id would slot into `ThemeManager`); the cost is the view refactor.
