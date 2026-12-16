# Theming

Groyp Surfer themes restyle the browser's own chrome (tabs, toolbar, menus, popups, settings, the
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
- `ThemeManager` (UI/ThemeManager.swift) is an `@Observable` object, one per profile, holding the
  active spec and a resolved token set (`ThemeTokens`). Views get the tokens from the environment
  (see "Per profile"). AppKit consumers listen for `ThemeManager.didChange`.
- Shapes go through `theme.controlShape / cardShape / panelShape` (`RoundedRectangle` with the
  theme's radius). With radius 0 they are exactly the old rectangles. Hairline dividers, accent
  bars and hit-test shapes stay `Rectangle()`.
- Density scales `theme.space`, the toolbar and address field heights.
- `.labelCase(tracking:)` and `.spaceLabel()` replace the hard-coded uppercase.
- Built-in presets live in `ThemePresets`. Custom themes are saved app-wide. Import/export uses a
  `.groyptheme` JSON file (older `.parallaxtheme` files import too); an image background is embedded as base64 so the file is self-contained.
- Editor: Settings ▸ Appearance (`groyp://settings/appearance`). Edits apply live to the
  profile's windows (the window is the preview) plus a mini preview card; "Revert" restores the theme that
  was active when you opened the page.

## Per profile

Each profile has its own active theme and light/dark mode, as in Chrome. The saved-theme library
is shared, so a theme saved or imported in one profile can be picked in the others.

- `BrowserSettings.theme` is the profile's `ThemeManager`. Its active theme lives in the profile's
  settings suite (`theme.active`), the library in the app-wide store (`theme.custom`). Personal
  keeps both in `.standard`, where they always were.
- Light/dark is a window preference (`.preferredColorScheme`, `ProfileColorScheme`), not
  `NSApp.appearance`, so windows of different profiles differ.
- A window's views get its profile's theme from SwiftUI's environment. The window root applies
  `ProfileTheme(settings:)`, which sets `\.theme` to that profile's `ThemeTokens` and the window's
  `.preferredColorScheme`. Views read `@Environment(\.theme) private var theme` and use
  `theme.text`, `theme.cardShape`, `theme.ui(13)`, `theme.space.m` and so on. Because the value
  travels with the view tree, a view can only see its own window's theme, whenever SwiftUI
  updates it. (This replaced a global "current theme" that guessed the window from AppKit's
  layout passes and leaked one profile's theme onto another's window when both redrew at once.)
- Windows hosted outside a window's view tree (popups, the tab drag ghost) wrap their root in
  `ThemedRoot(manager:)` with the parent window's manager.
- AppKit and representable code with no `@Environment` names the theme: `context.environment.theme`
  inside a representable, `ThemeManager.forWindow(window).tokens` or `store.settings.theme` elsewhere.
  Static helpers take a `theme: ThemeTokens` parameter (see `PanelMarkdown`).
- Theme-independent constants stay static on `Theme`: `scrim`, `shadow`, `shadowSmall`, `frameInset`.
- Migration: a profile that existed before this change copies the app-wide theme, mode and reader
  text size once (`BrowserSettings.seed`); a new profile starts from the defaults.
- DEBUG automation: `use:<n>`, `profilewindow` and `themes`.
