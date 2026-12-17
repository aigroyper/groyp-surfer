import Foundation

// The few look choices the first-run questions and Settings ▸ Appearance offer. Corners and fonts
// are written into the profile's theme (`ThemeSpec.cornerRadius`, `ThemeSpec.fonts`), so the theme
// editor and saved themes keep working; tab placement and the new-tab sections are `BrowserSettings`.

/// Where the tabs live: a strip across the top, or a list in a rail down the left side.
enum TabPlacement: String, CaseIterable, Identifiable {
    case top, side
    var id: String { rawValue }
    var label: String {
        switch self {
        case .top: "Top"
        case .side: "Side"
        }
    }
    var detail: String {
        switch self {
        case .top: "A strip of tabs above the address bar."
        case .side: "A list down the left, each tab with its title and address."
        }
    }
}

/// How round the chrome is. Never rounder than `.round`, the app's original look, and never a pill.
enum CornerStyle: String, CaseIterable, Identifiable {
    case sharp, medium, round
    var id: String { rawValue }
    var label: String {
        switch self {
        case .sharp: "Sharp"
        case .medium: "Medium"
        case .round: "Round"
        }
    }
    /// The theme's base radius. Controls get 0.6 of it, cards all of it (`ThemeTokens.Radii`).
    var radius: Double {
        switch self {
        case .sharp: 0
        case .medium: 6
        case .round: 10
        }
    }
    /// The preset a theme's radius is, or nil for a radius set in the theme editor.
    static func of(radius: Double) -> CornerStyle? {
        allCases.first { abs($0.radius - radius) < 0.5 }
    }
}

/// The face for page titles, the new-tab clock and big headings.
enum TitleFontPreset: String, CaseIterable, Identifiable {
    case serif, tech, system
    var id: String { rawValue }
    var label: String {
        switch self {
        case .serif: "Serif"
        case .tech: "Tech"
        case .system: "System"
        }
    }
    var font: FontChoice {
        switch self {
        case .serif: .systemSerif
        case .tech: .bundled(Typeface.chakraPetch)
        case .system: .system
        }
    }
    static func of(_ font: FontChoice) -> TitleFontPreset? { allCases.first { $0.font == font } }
}

/// The face for everything else: labels, buttons, settings rows.
enum BodyFontPreset: String, CaseIterable, Identifiable {
    case system, geist, mono
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: "System"
        case .geist: "Geist"
        case .mono: "Mono"
        }
    }
    var font: FontChoice {
        switch self {
        case .system: .system
        case .geist: .bundled(Typeface.geist)
        case .mono: .bundled(Typeface.geistMono)
        }
    }
    static func of(_ font: FontChoice) -> BodyFontPreset? { allCases.first { $0.font == font } }
}

/// The size of the new-tab shortcut tiles.
enum ShortcutSize: String, CaseIterable, Identifiable {
    case small, medium, large
    var id: String { rawValue }
    var label: String {
        switch self {
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        }
    }
    /// Side of a tile's icon box in points.
    var tile: CGFloat {
        switch self {
        case .small: 44
        case .medium: 56
        case .large: 72
        }
    }
}

extension ThemeManager {
    var cornerStyle: CornerStyle? { CornerStyle.of(radius: spec.cornerRadius) }
    var titleFont: TitleFontPreset? { TitleFontPreset.of(spec.fonts.display) }
    var bodyFont: BodyFontPreset? { BodyFontPreset.of(spec.fonts.body) }

    func setCornerStyle(_ style: CornerStyle) { update { $0.cornerRadius = style.radius } }
    func setTitleFont(_ preset: TitleFontPreset) { update { $0.fonts.display = preset.font } }
    func setBodyFont(_ preset: BodyFontPreset) { update { $0.fonts.body = preset.font } }
}
