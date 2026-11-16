import Foundation

/// The theme that ships with Parallax (named Parallax; it was called Orbit before). Presets are read-only; editing one saves a custom copy.
enum ThemePresets {
    static let defaultID = "parallax"
    /// The default theme's old id. A saved active theme with it moves to Parallax, keeping its non-color edits.
    static let legacyDefaultID = "orbit"

    /// Ids of presets that no longer ship; a saved active theme with one of these falls back to Parallax.
    static let retiredIDs: Set<String> = ["parallax-soft", "midnight", "ember", "forest", "lavender",
                                          "paper", "terminal", "high-contrast"]

    // Base palettes: fill roles a theme leaves out, and the starting point for `palette(...)`.
    static let baseDark = ThemePalette([
        .window: RGBA(0x000000), .chrome: RGBA(0x000000), .surface: RGBA(0x0B0B0C),
        .surfaceRaised: RGBA(0x18181A), .surfaceHover: RGBA(0x121214),
        .stroke: RGBA(0xFFFFFF, alpha: 0.11), .strokeStrong: RGBA(0xFFFFFF, alpha: 0.26),
        .card: RGBA(0xFFFFFF, alpha: 0.035), .cardHover: RGBA(0xFFFFFF, alpha: 0.06),
        .cardStroke: RGBA(0xFFFFFF, alpha: 0.075),
        .text: RGBA(0xFEFEFF), .textSecondary: RGBA(0xA1A1A1), .textTertiary: RGBA(0x858585),
        .accent: RGBA(0xFEFEFF), .accentMuted: RGBA(0xCFD0D4),
        .danger: RGBA(0xFF6568), .success: RGBA(0x5EE6A8), .warning: RGBA(0xF99C00), .agentGlow: RGBA(0xFFFFFF),
    ])

    static let baseLight = ThemePalette([
        .window: RGBA(0xFFFFFF), .chrome: RGBA(0xFFFFFF), .surface: RGBA(0xFFFFFF),
        .surfaceRaised: RGBA(0xE6E6E4), .surfaceHover: RGBA(0xEBEBE9),
        .stroke: RGBA(0x000000, alpha: 0.11), .strokeStrong: RGBA(0x000000, alpha: 0.26),
        .card: RGBA(0xFFFFFF, alpha: 0.72), .cardHover: RGBA(0xFFFFFF, alpha: 0.92),
        .cardStroke: RGBA(0x14141E, alpha: 0.08),
        .text: RGBA(0x000000), .textSecondary: RGBA(0x4F4F4F), .textTertiary: RGBA(0x666666),
        .accent: RGBA(0x000000), .accentMuted: RGBA(0x404040),
        .danger: RGBA(0xD62C30), .success: RGBA(0x12915A), .warning: RGBA(0xB86E00), .agentGlow: RGBA(0x000000),
    ])

    /// Builds a full palette from the handful of colors that define a look.
    static func palette(dark: Bool, window: UInt32, chrome: UInt32? = nil, surface: UInt32, raised: UInt32, hover: UInt32,
                        text: UInt32, secondary: UInt32, tertiary: UInt32, accent: UInt32, accentMuted: UInt32,
                        ink: UInt32? = nil, strokeAlpha: Double = 0.11, strongAlpha: Double = 0.26) -> ThemePalette {
        let line = ink ?? (dark ? 0xFFFFFF : 0x000000)
        let base = dark ? baseDark : baseLight
        var p = base
        p[.window] = RGBA(window)
        p[.chrome] = RGBA(chrome ?? window)
        p[.surface] = RGBA(surface)
        p[.surfaceRaised] = RGBA(raised)
        p[.surfaceHover] = RGBA(hover)
        p[.stroke] = RGBA(line, alpha: strokeAlpha)
        p[.strokeStrong] = RGBA(line, alpha: strongAlpha)
        p[.cardStroke] = RGBA(line, alpha: strokeAlpha * 0.7)
        p[.text] = RGBA(text)
        p[.textSecondary] = RGBA(secondary)
        p[.textTertiary] = RGBA(tertiary)
        p[.accent] = RGBA(accent)
        p[.accentMuted] = RGBA(accentMuted)
        p[.agentGlow] = RGBA(accent)
        return p
    }

    /// Soft graphite chrome with a lavender accent, rounded corners, system type and serif replies:
    /// the inset-frame "AI browser" look.
    static let parallax: ThemeSpec = {
        var fonts = ThemeFonts()
        fonts.display = .system
        fonts.body = .system
        fonts.mono = .system
        fonts.reading = .systemSerif
        fonts.uppercaseLabels = false
        var dark = palette(dark: true, window: 0x161616, chrome: 0x202020, surface: 0x202020, raised: 0x2C2C2C, hover: 0x282828,
                           text: 0xECECEA, secondary: 0xA6A6A3, tertiary: 0x8C8C89, accent: 0xB5A5FF, accentMuted: 0x9584E6,
                           strokeAlpha: 0.08, strongAlpha: 0.16)
        dark[.card] = RGBA(0xFFFFFF, alpha: 0.04)
        dark[.cardHover] = RGBA(0xFFFFFF, alpha: 0.07)
        dark[.agentGlow] = RGBA(0xB5A5FF)
        var light = palette(dark: false, window: 0xE9E9E6, chrome: 0xFBFBFA, surface: 0xFBFBFA, raised: 0xEDEDEA, hover: 0xF2F2EF,
                            text: 0x1A1A19, secondary: 0x5B5B58, tertiary: 0x6E6E6A, accent: 0x5B47C9, accentMuted: 0x6A57D6,
                            strokeAlpha: 0.08, strongAlpha: 0.16)
        light[.agentGlow] = RGBA(0x5B47C9)
        return ThemeSpec(id: defaultID, name: "Parallax", dark: dark, light: light, cornerRadius: 10, fonts: fonts)
    }()

    static let all: [ThemeSpec] = [parallax]

    static func preset(id: String) -> ThemeSpec? { all.first { $0.id == id } }
}
