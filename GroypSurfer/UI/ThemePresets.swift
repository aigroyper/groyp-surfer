import Foundation

/// The themes that ship with Groyp Surfer: the default (named Groyp Surfer; it was called Parallax, and
/// Orbit before that) and a gallery of presets. Presets are read-only; editing one saves a custom copy.
enum ThemePresets {
    /// Still "parallax": a profile's active theme is saved with its id, so the default keeps the id it
    /// had before the app was renamed.
    static let defaultID = "parallax"
    /// The default theme's name before the rename. A saved default theme with it takes the new name.
    static let legacyDefaultName = "Parallax"
    /// The default theme's old id. A saved active theme with it moves to Groyp Surfer, keeping its non-color edits.
    static let legacyDefaultID = "orbit"

    /// Ids of presets that no longer ship; a saved active theme with one of these falls back to Groyp Surfer.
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

    /// True black chrome with a lavender accent, medium corners, system type and serif replies.
    static let groypSurfer: ThemeSpec = {
        var fonts = ThemeFonts()
        fonts.display = .system
        fonts.body = .system
        fonts.mono = .system
        fonts.reading = .systemSerif
        fonts.uppercaseLabels = false
        var dark = palette(dark: true, window: 0x000000, chrome: 0x000000, surface: 0x0C0C0C, raised: 0x181818, hover: 0x1C1C1C,
                           text: 0xECECEA, secondary: 0xA6A6A3, tertiary: 0x8C8C89, accent: 0xB5A5FF, accentMuted: 0x9584E6,
                           strokeAlpha: 0.08, strongAlpha: 0.16)
        dark[.card] = RGBA(0xFFFFFF, alpha: 0.04)
        dark[.cardHover] = RGBA(0xFFFFFF, alpha: 0.07)
        dark[.agentGlow] = RGBA(0xB5A5FF)
        var light = palette(dark: false, window: 0xE9E9E6, chrome: 0xFBFBFA, surface: 0xFBFBFA, raised: 0xEDEDEA, hover: 0xF2F2EF,
                            text: 0x1A1A19, secondary: 0x5B5B58, tertiary: 0x6E6E6A, accent: 0x5B47C9, accentMuted: 0x6A57D6,
                            strokeAlpha: 0.08, strongAlpha: 0.16)
        light[.agentGlow] = RGBA(0x5B47C9)
        return ThemeSpec(id: defaultID, name: "Groyp Surfer", dark: dark, light: light,
                         cornerRadius: CornerStyle.medium.radius, fonts: fonts)
    }()

    // MARK: Gallery
    //
    // Curated looks inspired by other browsers. Each has a dark and a light palette that pass the
    // readability checks in ThemeTests. Square corners unless the look it's modeled on is rounded.
    // Ids must never reuse one in `retiredIDs`, or a saved copy of the old theme would come back
    // as the new one.

    /// Modern system type with serif assistant replies and no uppercase labels: the Comet-like voice.
    private static var modernFonts: ThemeFonts {
        var f = ThemeFonts()
        f.display = .system
        f.body = .system
        f.mono = .system
        f.reading = .systemSerif
        f.uppercaseLabels = false
        return f
    }

    /// Like `modernFonts`, but replies stay in the interface face.
    private static var plainFonts: ThemeFonts {
        var f = modernFonts
        f.reading = nil
        return f
    }

    /// Turquoise on warm off-black, paper white in light mode. Inspired by Perplexity Comet.
    static let tidepool: ThemeSpec = {
        var dark = palette(dark: true, window: 0x191A1A, chrome: 0x202222, surface: 0x202222, raised: 0x2D2F2F, hover: 0x282A2A,
                           text: 0xE8E8E6, secondary: 0xB0B2B1, tertiary: 0x9A9C9B, accent: 0x3CB6C4, accentMuted: 0x20808D,
                           strokeAlpha: 0.08, strongAlpha: 0.16)
        dark[.card] = RGBA(0xFFFFFF, alpha: 0.04)
        dark[.cardHover] = RGBA(0xFFFFFF, alpha: 0.07)
        let light = palette(dark: false, window: 0xFCFCF9, chrome: 0xF3F3EE, surface: 0xFFFFFF, raised: 0xEBEBE5, hover: 0xF1F1EC,
                            text: 0x13343B, secondary: 0x3F575C, tertiary: 0x5E6B6E, accent: 0x1A6E79, accentMuted: 0x20808D,
                            ink: 0x13343B, strokeAlpha: 0.09, strongAlpha: 0.18)
        return ThemeSpec(id: "tidepool", name: "Tidepool", dark: dark, light: light, cornerRadius: 10, fonts: modernFonts)
    }()

    /// Pure black and pure white, square corners and the uppercase console type: the original Groyp Surfer look.
    static let monolith = ThemeSpec(id: "monolith", name: "Monolith", dark: baseDark, light: baseLight, cornerRadius: 0)

    /// Google blue on neutral greys, rounded. Inspired by Chrome.
    static let cobalt: ThemeSpec = {
        let dark = palette(dark: true, window: 0x1F1F1F, chrome: 0x282A2C, surface: 0x282A2C, raised: 0x37393B, hover: 0x323436,
                           text: 0xE3E3E3, secondary: 0xBDC1C6, tertiary: 0x9AA0A6, accent: 0xA8C7FA, accentMuted: 0x7CACF8,
                           strokeAlpha: 0.10, strongAlpha: 0.20)
        let light = palette(dark: false, window: 0xFFFFFF, chrome: 0xF0F4F9, surface: 0xFFFFFF, raised: 0xE9EEF6, hover: 0xF0F4F9,
                            text: 0x1F1F1F, secondary: 0x444746, tertiary: 0x5F6368, accent: 0x0B57D0, accentMuted: 0x4C8DF6,
                            strokeAlpha: 0.10, strongAlpha: 0.20)
        return ThemeSpec(id: "cobalt", name: "Cobalt", dark: dark, light: light, cornerRadius: 8, fonts: plainFonts)
    }()

    /// System blue on aluminum greys, softly rounded. Inspired by Safari.
    static let aluminum: ThemeSpec = {
        let dark = palette(dark: true, window: 0x1E1E1E, chrome: 0x2A2A2A, surface: 0x2A2A2A, raised: 0x3A3A3C, hover: 0x323234,
                           text: 0xF2F2F2, secondary: 0xC7C7CC, tertiary: 0x9A9A9F, accent: 0x4BA3FF, accentMuted: 0x0A84FF,
                           strokeAlpha: 0.10, strongAlpha: 0.20)
        let light = palette(dark: false, window: 0xFFFFFF, chrome: 0xF5F5F7, surface: 0xFFFFFF, raised: 0xE8E8ED, hover: 0xF0F0F2,
                            text: 0x1D1D1F, secondary: 0x48484A, tertiary: 0x6E6E73, accent: 0x0066CC, accentMuted: 0x007AFF,
                            strokeAlpha: 0.10, strongAlpha: 0.20)
        return ThemeSpec(id: "aluminum", name: "Aluminum", dark: dark, light: light, cornerRadius: 8, fonts: plainFonts)
    }()

    /// Violet-tinted greys with a cyan (dark) or blue (light) accent and small corners. Inspired by Firefox.
    static let foxfire: ThemeSpec = {
        let dark = palette(dark: true, window: 0x1C1B22, chrome: 0x2B2A33, surface: 0x2B2A33, raised: 0x42414D, hover: 0x35343F,
                           text: 0xFBFBFE, secondary: 0xCFCFD8, tertiary: 0xA3A2AD, accent: 0x00DDFF, accentMuted: 0x80EBFF,
                           strokeAlpha: 0.10, strongAlpha: 0.22)
        let light = palette(dark: false, window: 0xF9F9FB, chrome: 0xF0F0F4, surface: 0xFFFFFF, raised: 0xE0E0E6, hover: 0xEAEAEF,
                            text: 0x15141A, secondary: 0x3A3944, tertiary: 0x5B5B66, accent: 0x0061E0, accentMuted: 0x0250BB,
                            strokeAlpha: 0.10, strongAlpha: 0.22)
        return ThemeSpec(id: "foxfire", name: "Foxfire", dark: dark, light: light, cornerRadius: 4, fonts: plainFonts)
    }()

    /// Lion orange on blue-black, square. Inspired by Brave.
    static let cinder: ThemeSpec = {
        let dark = palette(dark: true, window: 0x0F1013, chrome: 0x1A1B21, surface: 0x1A1B21, raised: 0x2A2C35, hover: 0x22242B,
                           text: 0xF0F1F2, secondary: 0xC2C4CC, tertiary: 0x9A9CA5, accent: 0xFB542B, accentMuted: 0xFF7654)
        let light = palette(dark: false, window: 0xFFFFFF, chrome: 0xF6F7F9, surface: 0xFFFFFF, raised: 0xE9EAEE, hover: 0xF0F1F4,
                            text: 0x1D1F25, secondary: 0x3F4250, tertiary: 0x5E6170, accent: 0xC2380F, accentMuted: 0xE5481F)
        return ThemeSpec(id: "cinder", name: "Cinder", dark: dark, light: light, cornerRadius: 0, fonts: plainFonts)
    }()

    /// Signal red on ink, square. Inspired by Opera.
    static let crimson: ThemeSpec = {
        let dark = palette(dark: true, window: 0x111218, chrome: 0x1B1C24, surface: 0x1B1C24, raised: 0x2B2C38, hover: 0x23242E,
                           text: 0xF2F2F5, secondary: 0xC4C5D0, tertiary: 0x9C9DAA, accent: 0xFF3B4A, accentMuted: 0xFF6B76)
        let light = palette(dark: false, window: 0xFFFFFF, chrome: 0xF5F5F8, surface: 0xFFFFFF, raised: 0xE8E8EE, hover: 0xF0F0F4,
                            text: 0x16171D, secondary: 0x3C3D48, tertiary: 0x5E5F6B, accent: 0xC8102E, accentMuted: 0xE0283F)
        return ThemeSpec(id: "crimson", name: "Crimson", dark: dark, light: light, cornerRadius: 0, fonts: plainFonts)
    }()

    /// Calm sage greens, roomy and round. Inspired by Zen.
    static let sage: ThemeSpec = {
        let dark = palette(dark: true, window: 0x1A1D1B, chrome: 0x232724, surface: 0x232724, raised: 0x313632, hover: 0x2A2F2B,
                           text: 0xE9EDE9, secondary: 0xB9C2BB, tertiary: 0x99A39C, accent: 0x9FD4B4, accentMuted: 0x76B892,
                           strokeAlpha: 0.08, strongAlpha: 0.16)
        let light = palette(dark: false, window: 0xF4F6F3, chrome: 0xEBEFEA, surface: 0xFBFCFA, raised: 0xE2E7E1, hover: 0xEEF1ED,
                            text: 0x1B241E, secondary: 0x3E4A42, tertiary: 0x5A675E, accent: 0x2E6B4A, accentMuted: 0x3F8A60,
                            ink: 0x1B241E, strokeAlpha: 0.08, strongAlpha: 0.16)
        return ThemeSpec(id: "sage", name: "Sage", dark: dark, light: light, cornerRadius: 12, density: .comfortable,
                         fonts: modernFonts)
    }()

    /// Rose on deep indigo, lilac paper in light mode, very round. Inspired by Arc.
    static let prism: ThemeSpec = {
        let dark = palette(dark: true, window: 0x1A1530, chrome: 0x241E3D, surface: 0x241E3D, raised: 0x342C55, hover: 0x2C2549,
                           text: 0xF3EFFF, secondary: 0xC9C2E3, tertiary: 0xA59DC4, accent: 0xFF7A93, accentMuted: 0xFF9DB0,
                           ink: 0xE8E0FF, strokeAlpha: 0.10, strongAlpha: 0.20)
        let light = palette(dark: false, window: 0xF5F1FF, chrome: 0xECE5FF, surface: 0xFFFFFF, raised: 0xE3DBFA, hover: 0xEEE8FF,
                            text: 0x1E1838, secondary: 0x463E64, tertiary: 0x645C80, accent: 0xC0264A, accentMuted: 0xE0446A,
                            ink: 0x1E1838, strokeAlpha: 0.10, strongAlpha: 0.20)
        return ThemeSpec(id: "prism", name: "Prism", dark: dark, light: light, cornerRadius: 14, fonts: modernFonts)
    }()

    /// Warm cream and amber with serif replies, square: a reading theme.
    static let parchment: ThemeSpec = {
        let dark = palette(dark: true, window: 0x1E1B16, chrome: 0x26221C, surface: 0x26221C, raised: 0x353027, hover: 0x2E2A22,
                           text: 0xEDE6D8, secondary: 0xC2B9A7, tertiary: 0xA39A8A, accent: 0xE0B36A, accentMuted: 0xC8964A,
                           ink: 0xF5E9D0, strokeAlpha: 0.10, strongAlpha: 0.20)
        let light = palette(dark: false, window: 0xFBF7EE, chrome: 0xF3EDE0, surface: 0xFFFDF8, raised: 0xEAE2D2, hover: 0xF1EBDE,
                            text: 0x2B2418, secondary: 0x4D4434, tertiary: 0x6B6150, accent: 0x8A5A14, accentMuted: 0xA8701E,
                            ink: 0x2B2418, strokeAlpha: 0.10, strongAlpha: 0.20)
        return ThemeSpec(id: "parchment", name: "Parchment", dark: dark, light: light, cornerRadius: 0, fonts: modernFonts)
    }()

    /// Every built-in theme, the default first, in the order the picker shows them.
    static let all: [ThemeSpec] = [groypSurfer, monolith, tidepool, cobalt, aluminum, foxfire, cinder, crimson, sage, prism, parchment]

    /// One line under each preset in the picker: what it looks like and what inspired it.
    static let blurbs: [String: String] = [
        defaultID: "Lavender on graphite",
        "monolith": "Pure black and white",
        "tidepool": "Inspired by Comet",
        "cobalt": "Inspired by Chrome",
        "aluminum": "Inspired by Safari",
        "foxfire": "Inspired by Firefox",
        "cinder": "Inspired by Brave",
        "crimson": "Inspired by Opera",
        "sage": "Inspired by Zen",
        "prism": "Inspired by Arc",
        "parchment": "Warm and bookish",
    ]

    static func preset(id: String) -> ThemeSpec? { all.first { $0.id == id } }
}
