import Foundation

/// The themes that ship with Parallax. Presets are read-only; editing one saves a custom copy.
enum ThemePresets {
    static let defaultID = "parallax"

    // The original "launch control" palette (true-black / paper, hairline strokes).
    static let parallaxDark = ThemePalette([
        .window: RGBA(0x000000), .chrome: RGBA(0x000000), .surface: RGBA(0x0B0B0C),
        .surfaceRaised: RGBA(0x18181A), .surfaceHover: RGBA(0x121214),
        .stroke: RGBA(0xFFFFFF, alpha: 0.11), .strokeStrong: RGBA(0xFFFFFF, alpha: 0.26),
        .card: RGBA(0xFFFFFF, alpha: 0.035), .cardHover: RGBA(0xFFFFFF, alpha: 0.06),
        .cardStroke: RGBA(0xFFFFFF, alpha: 0.075),
        .text: RGBA(0xFEFEFF), .textSecondary: RGBA(0xA1A1A1), .textTertiary: RGBA(0x858585),
        .accent: RGBA(0xFEFEFF), .accentMuted: RGBA(0xCFD0D4),
        .danger: RGBA(0xFF6568), .success: RGBA(0x5EE6A8), .warning: RGBA(0xF99C00), .agentGlow: RGBA(0xFFFFFF),
    ])

    static let parallaxLight = ThemePalette([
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
        let base = dark ? parallaxDark : parallaxLight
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

    static let parallax = ThemeSpec(id: defaultID, name: "Parallax", dark: parallaxDark, light: parallaxLight)

    static let parallaxSoft: ThemeSpec = {
        var fonts = ThemeFonts()
        fonts.uppercaseLabels = false
        return ThemeSpec(id: "parallax-soft", name: "Parallax Soft", dark: parallaxDark, light: parallaxLight,
                         cornerRadius: 8, fonts: fonts)
    }()

    static let midnight: ThemeSpec = {
        var fonts = ThemeFonts()
        fonts.display = .system
        fonts.body = .system
        fonts.mono = .systemMono
        fonts.uppercaseLabels = false
        var bg = ThemeBackground()
        bg.kind = .gradient
        bg.color = RGBA(0x0B1020)
        bg.gradientEnd = RGBA(0x1D2B5C)
        bg.dim = 0
        return ThemeSpec(
            id: "midnight", name: "Midnight",
            dark: palette(dark: true, window: 0x0B1020, surface: 0x121A2E, raised: 0x1C2742, hover: 0x162038,
                          text: 0xE8ECF8, secondary: 0x9AA6C4, tertiary: 0x7D89A8, accent: 0x6EA8FF, accentMuted: 0x9B7BFF),
            light: palette(dark: false, window: 0xEEF2FA, surface: 0xFFFFFF, raised: 0xDDE4F2, hover: 0xE5EAF5,
                           text: 0x0D1530, secondary: 0x3D4A6B, tertiary: 0x5A6684, accent: 0x2558BA, accentMuted: 0x6A4BD8,
                           ink: 0x0D1530),
            cornerRadius: 6, fonts: fonts, background: bg)
    }()

    static let ember = ThemeSpec(
        id: "ember", name: "Ember",
        dark: palette(dark: true, window: 0x120C0A, surface: 0x1A1210, raised: 0x2A1D18, hover: 0x221713,
                      text: 0xF8EDE6, secondary: 0xC2A89A, tertiary: 0x9F8678, accent: 0xFF8A3D, accentMuted: 0xFF4D6D),
        light: palette(dark: false, window: 0xFBF5EF, surface: 0xFFFFFF, raised: 0xF0E4D8, hover: 0xF5EBE1,
                       text: 0x2A1A12, secondary: 0x5E4436, tertiary: 0x7A6052, accent: 0xA4460A, accentMuted: 0xC2304F,
                       ink: 0x2A1A12),
        cornerRadius: 4)

    static let forest: ThemeSpec = {
        var fonts = ThemeFonts()
        fonts.body = .systemRounded
        fonts.display = .systemRounded
        fonts.uppercaseLabels = false
        return ThemeSpec(
            id: "forest", name: "Forest",
            dark: palette(dark: true, window: 0x0A120E, surface: 0x0F1A14, raised: 0x1A2A21, hover: 0x14221A,
                          text: 0xE6F2EA, secondary: 0x9CB8A6, tertiary: 0x7F9B89, accent: 0x5EE6A8, accentMuted: 0x3FB6C9),
            light: palette(dark: false, window: 0xF1F5F0, surface: 0xFFFFFF, raised: 0xDDE8DE, hover: 0xE6EFE6,
                           text: 0x0E1F15, secondary: 0x3C5446, tertiary: 0x56705F, accent: 0x1A7F4F, accentMuted: 0x137C8C,
                           ink: 0x0E1F15),
            cornerRadius: 10, density: .comfortable, fonts: fonts)
    }()

    static let lavender: ThemeSpec = {
        var fonts = ThemeFonts()
        fonts.display = .systemRounded
        fonts.body = .systemRounded
        fonts.uppercaseLabels = false
        var bg = ThemeBackground()
        bg.kind = .gradient
        bg.color = RGBA(0x2A1F4A)
        bg.gradientEnd = RGBA(0x4A1F3D)
        bg.dim = 0.1
        return ThemeSpec(
            id: "lavender", name: "Lavender",
            dark: palette(dark: true, window: 0x14121C, surface: 0x1C1927, raised: 0x2A2638, hover: 0x231F31,
                          text: 0xF1EEFA, secondary: 0xB3ACC9, tertiary: 0x938CAA, accent: 0xB79CFF, accentMuted: 0xFF9CD6),
            light: palette(dark: false, window: 0xF5F2FB, surface: 0xFFFFFF, raised: 0xE6E0F3, hover: 0xEEE9F8,
                           text: 0x1E1830, secondary: 0x4C4466, tertiary: 0x665E80, accent: 0x6B4BD8, accentMuted: 0xC2489A,
                           ink: 0x1E1830),
            cornerRadius: 14, density: .comfortable, fonts: fonts, background: bg)
    }()

    static let paper: ThemeSpec = {
        var fonts = ThemeFonts()
        fonts.display = .systemSerif
        fonts.body = .systemSerif
        fonts.mono = .systemMono
        fonts.uppercaseLabels = false
        fonts.scale = 1.05
        return ThemeSpec(
            id: "paper", name: "Paper",
            dark: palette(dark: true, window: 0x1B1A17, surface: 0x22211D, raised: 0x302E29, hover: 0x2A2824,
                          text: 0xEDE8DC, secondary: 0xB5AE9E, tertiary: 0x979080, accent: 0xE0B15A, accentMuted: 0xC77D4A),
            light: palette(dark: false, window: 0xF3EEE3, chrome: 0xEDE7DA, surface: 0xFBF8F1, raised: 0xE5DED0,
                           hover: 0xEBE5D8, text: 0x23201A, secondary: 0x544D40, tertiary: 0x6B6353, accent: 0x7A4E0E,
                           accentMuted: 0xA2471F, ink: 0x23201A),
            cornerRadius: 3, fonts: fonts)
    }()

    static let terminal: ThemeSpec = {
        var fonts = ThemeFonts()
        fonts.display = .bundled(Typeface.geistMono)
        fonts.body = .bundled(Typeface.geistMono)
        fonts.mono = .bundled(Typeface.geistMono)
        fonts.scale = 0.95
        return ThemeSpec(
            id: "terminal", name: "Terminal",
            dark: palette(dark: true, window: 0x000000, surface: 0x050805, raised: 0x0E160E, hover: 0x0A120A,
                          text: 0x7CFF9B, secondary: 0x4FC46E, tertiary: 0x3E9E58, accent: 0x33FF66, accentMuted: 0x1FAF4A,
                          ink: 0x33FF66, strokeAlpha: 0.16, strongAlpha: 0.34),
            light: palette(dark: false, window: 0xF2F7F2, surface: 0xFFFFFF, raised: 0xDCE9DC, hover: 0xE6F0E6,
                           text: 0x0A2A12, secondary: 0x1E5A2E, tertiary: 0x2E6E3E, accent: 0x117A2D, accentMuted: 0x0E6B27,
                           ink: 0x0A2A12, strokeAlpha: 0.16, strongAlpha: 0.34),
            cornerRadius: 0, density: .compact, fonts: fonts)
    }()

    static let highContrast = ThemeSpec(
        id: "high-contrast", name: "High Contrast",
        dark: palette(dark: true, window: 0x000000, surface: 0x000000, raised: 0x1F1F1F, hover: 0x141414,
                      text: 0xFFFFFF, secondary: 0xE6E6E6, tertiary: 0xC8C8C8, accent: 0xFFD400, accentMuted: 0xFFB000,
                      strokeAlpha: 0.4, strongAlpha: 0.75),
        light: palette(dark: false, window: 0xFFFFFF, surface: 0xFFFFFF, raised: 0xE0E0E0, hover: 0xEDEDED,
                       text: 0x000000, secondary: 0x1F1F1F, tertiary: 0x383838, accent: 0x0033CC, accentMuted: 0x5A00B0,
                       strokeAlpha: 0.45, strongAlpha: 0.85),
        cornerRadius: 2)

    static let all: [ThemeSpec] = [parallax, parallaxSoft, midnight, ember, forest, lavender, paper, terminal, highContrast]

    static func preset(id: String) -> ThemeSpec? { all.first { $0.id == id } }
}
