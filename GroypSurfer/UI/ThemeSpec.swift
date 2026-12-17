import Foundation
import AppKit

/// One color slot in the chrome palette. Raw values are the keys used in theme files.
enum ColorRole: String, CaseIterable, Codable, Identifiable {
    case window, chrome, surface, surfaceRaised, surfaceHover, stroke, strokeStrong
    case card, cardHover, cardStroke
    case text, textSecondary, textTertiary
    case accent, accentMuted, danger, success, warning, agentGlow

    var id: String { rawValue }

    var label: String {
        switch self {
        case .window: "Window"
        case .chrome: "Sidebars"
        case .surface: "Surface"
        case .surfaceRaised: "Raised surface"
        case .surfaceHover: "Hover"
        case .stroke: "Hairline"
        case .strokeStrong: "Border"
        case .card: "Card"
        case .cardHover: "Card hover"
        case .cardStroke: "Card border"
        case .text: "Text"
        case .textSecondary: "Secondary text"
        case .textTertiary: "Muted text"
        case .accent: "Accent"
        case .accentMuted: "Accent fade"
        case .danger: "Danger"
        case .success: "Success"
        case .warning: "Warning"
        case .agentGlow: "Assistant rim"
        }
    }

    /// Roles shown first in the editor; the rest sit under "All colors".
    static let essentials: [ColorRole] = [.window, .surface, .text, .accent]
}

/// An sRGB color with alpha, written as `#RRGGBB` or `#RRGGBBAA` in theme files.
struct RGBA: Equatable, Hashable, Codable {
    var r: Double, g: Double, b: Double, a: Double

    /// Components are kept at 8-bit precision, so a color survives a trip through a hex string unchanged.
    init(r: Double, g: Double, b: Double, a: Double = 1) {
        func q(_ v: Double) -> Double { (min(max(v.isFinite ? v : 0, 0), 1) * 255).rounded() / 255 }
        self.r = q(r); self.g = q(g); self.b = q(b); self.a = q(a)
    }

    init(_ hex: UInt32, alpha: Double = 1) {
        self.init(r: Double((hex >> 16) & 0xFF) / 255, g: Double((hex >> 8) & 0xFF) / 255,
                  b: Double(hex & 0xFF) / 255, a: alpha)
    }

    init?(hex string: String) {
        var s = string.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6 || s.count == 8, let value = UInt64(s, radix: 16) else { return nil }
        if s.count == 6 {
            self.init(UInt32(value))
        } else {
            self.init(UInt32(value >> 8), alpha: Double(value & 0xFF) / 255)
        }
    }

    init(_ color: NSColor) {
        let c = color.usingColorSpace(.sRGB) ?? NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        self.init(r: Double(c.redComponent), g: Double(c.greenComponent), b: Double(c.blueComponent),
                  a: Double(c.alphaComponent))
    }

    var hex: String {
        func byte(_ v: Double) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        let base = String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
        return a >= 0.999 ? base : base + String(format: "%02X", byte(a))
    }

    var ns: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }

    /// Relative luminance (WCAG), for contrast checks and picking ink on a fill.
    var luminance: Double {
        func lin(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    func contrast(with other: RGBA) -> Double {
        let l1 = luminance, l2 = other.luminance
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    func withAlpha(_ a: Double) -> RGBA { RGBA(r: r, g: g, b: b, a: a) }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(hex)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let s = try c.decode(String.self)
        guard let v = RGBA(hex: s) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Not a hex color: \(s)")
        }
        self = v
    }
}

/// Every role's color for one appearance (dark or light). Missing roles fall back to `base`.
struct ThemePalette: Equatable, Codable {
    var colors: [ColorRole: RGBA]

    subscript(role: ColorRole) -> RGBA {
        get { colors[role] ?? .black }
        set { colors[role] = newValue }
    }

    init(_ colors: [ColorRole: RGBA]) { self.colors = colors }

    /// Fills any missing role from `fallback`.
    func completed(with fallback: ThemePalette) -> ThemePalette {
        var out = colors
        for role in ColorRole.allCases where out[role] == nil { out[role] = fallback.colors[role] }
        return ThemePalette(out)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        var dict: [String: String] = [:]
        for (k, v) in colors { dict[k.rawValue] = v.hex }
        try c.encode(dict)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let dict = try c.decode([String: String].self)
        var out: [ColorRole: RGBA] = [:]
        // Unknown keys and unreadable values are skipped, not fatal: a file from a newer build still loads.
        for (k, v) in dict { if let role = ColorRole(rawValue: k), let rgba = RGBA(hex: v) { out[role] = rgba } }
        colors = out
    }
}

extension RGBA {
    static let black = RGBA(0x000000)
    static let white = RGBA(0xFFFFFF)
}

enum ThemeDensity: String, Codable, CaseIterable, Identifiable {
    case compact, standard, comfortable
    var id: String { rawValue }
    var label: String {
        switch self {
        case .compact: "Compact"
        case .standard: "Standard"
        case .comfortable: "Roomy"
        }
    }
    /// Multiplier for the spacing scale.
    var scale: CGFloat {
        switch self {
        case .compact: 0.75
        case .standard: 1
        case .comfortable: 1.25
        }
    }
    var toolbarHeight: CGFloat {
        switch self {
        case .compact: 38
        case .standard: 44
        case .comfortable: 50
        }
    }
    var fieldHeight: CGFloat {
        switch self {
        case .compact: 26
        case .standard: 30
        case .comfortable: 34
        }
    }
}

/// A font choice. `system`, `systemRounded`, `systemSerif` and `systemMono` use the macOS faces;
/// `bundled` names one of the fonts shipped in Resources/Fonts; `family` is any installed family name.
enum FontChoice: Codable, Hashable, Identifiable {
    case bundled(String)
    case system, systemRounded, systemSerif, systemMono
    case family(String)

    var id: String { key }

    var key: String {
        switch self {
        case .bundled(let n): "bundled:\(n)"
        case .system: "system"
        case .systemRounded: "system-rounded"
        case .systemSerif: "system-serif"
        case .systemMono: "system-mono"
        case .family(let n): "family:\(n)"
        }
    }

    init(key: String) {
        switch key {
        case "system": self = .system
        case "system-rounded": self = .systemRounded
        case "system-serif": self = .systemSerif
        case "system-mono": self = .systemMono
        default:
            if key.hasPrefix("bundled:") { self = .bundled(String(key.dropFirst(8))) }
            else if key.hasPrefix("family:") { self = .family(String(key.dropFirst(7))) }
            else { self = .family(key) }
        }
    }

    var label: String {
        switch self {
        case .bundled(let n):
            switch n {
            case Typeface.aldrich: "Aldrich"
            case Typeface.openSans: "Open Sans"
            case Typeface.geistMono: "Geist Mono"
            case Typeface.chakraPetch: "Chakra Petch"
            case Typeface.geist: "Geist"
            default: n
            }
        case .system: "System (SF Pro)"
        case .systemRounded: "System Rounded"
        case .systemSerif: "System Serif (New York)"
        case .systemMono: "System Mono (SF Mono)"
        case .family(let n): n
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(key)
    }

    init(from decoder: Decoder) throws {
        self.init(key: try decoder.singleValueContainer().decode(String.self))
    }

    /// The choices offered in the editor's pickers before installed families.
    static let builtIn: [FontChoice] = [
        .bundled(Typeface.aldrich), .bundled(Typeface.chakraPetch), .bundled(Typeface.geist),
        .bundled(Typeface.openSans), .bundled(Typeface.geistMono),
        .system, .systemRounded, .systemSerif, .systemMono,
    ]
}

struct ThemeFonts: Equatable, Codable {
    var display: FontChoice = .bundled(Typeface.aldrich)
    var body: FontChoice = .bundled(Typeface.openSans)
    var mono: FontChoice = .bundled(Typeface.geistMono)
    /// Assistant replies. Nil reads them in the body face.
    var reading: FontChoice?
    /// Multiplies every chrome font size (0.85–1.3).
    var scale: Double = 1
    /// The uppercase, tracked "console" voice on labels and buttons.
    var uppercaseLabels = true

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ThemeFonts()
        display = (try? c.decodeIfPresent(FontChoice.self, forKey: .display)) ?? d.display
        body = (try? c.decodeIfPresent(FontChoice.self, forKey: .body)) ?? d.body
        mono = (try? c.decodeIfPresent(FontChoice.self, forKey: .mono)) ?? d.mono
        reading = try? c.decodeIfPresent(FontChoice.self, forKey: .reading)
        scale = min(max((try? c.decodeIfPresent(Double.self, forKey: .scale)) ?? 1, 0.85), 1.3)
        uppercaseLabels = (try? c.decodeIfPresent(Bool.self, forKey: .uppercaseLabels)) ?? true
    }
}

/// The new-tab page backdrop.
struct ThemeBackground: Equatable, Codable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case none, color, gradient, image
        var id: String { rawValue }
        var label: String {
            switch self {
            case .none: "Plain"
            case .color: "Color"
            case .gradient: "Gradient"
            case .image: "Image"
            }
        }
    }

    var kind: Kind = .none
    var color = RGBA(0x101018)
    var gradientEnd = RGBA(0x2A1A40)
    /// File name inside the themes folder (Application Support/Themes).
    var imageFile: String?
    /// Base64 image bytes; only present in exported files, moved to `imageFile` on import.
    var imageData: String?
    /// Darkens the backdrop so the prompt and tiles stay readable (0–0.8).
    var dim: Double = 0.35

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ThemeBackground()
        kind = (try? c.decodeIfPresent(Kind.self, forKey: .kind)) ?? d.kind
        color = (try? c.decodeIfPresent(RGBA.self, forKey: .color)) ?? d.color
        gradientEnd = (try? c.decodeIfPresent(RGBA.self, forKey: .gradientEnd)) ?? d.gradientEnd
        imageFile = try? c.decodeIfPresent(String.self, forKey: .imageFile)
        imageData = try? c.decodeIfPresent(String.self, forKey: .imageData)
        dim = min(max((try? c.decodeIfPresent(Double.self, forKey: .dim)) ?? d.dim, 0), 0.8)
    }
}

/// A complete theme. Codable as a `.groyptheme` JSON file.
struct ThemeSpec: Equatable, Codable, Identifiable {
    static let fileExtension = "groyptheme"
    /// Themes exported before the rename. Import still accepts them; the contents are the same.
    static let legacyFileExtension = "parallaxtheme"
    static let formatVersion = 1
    static let radiusRange: ClosedRange<Double> = 0...16

    var id: String
    var name: String
    var dark: ThemePalette
    var light: ThemePalette
    /// Base corner radius in points. 0 is the square Groyp Surfer look.
    var cornerRadius: Double = 0
    var density: ThemeDensity = .standard
    var fonts = ThemeFonts()
    var background = ThemeBackground()
    var version = ThemeSpec.formatVersion

    init(id: String, name: String, dark: ThemePalette, light: ThemePalette, cornerRadius: Double = 0,
         density: ThemeDensity = .standard, fonts: ThemeFonts = ThemeFonts(), background: ThemeBackground = ThemeBackground()) {
        self.id = id
        self.name = name
        self.dark = dark.completed(with: ThemePresets.baseDark)
        self.light = light.completed(with: ThemePresets.baseLight)
        self.cornerRadius = cornerRadius
        self.density = density
        self.fonts = fonts
        self.background = background
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString.lowercased()
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "Untitled"
        dark = ((try? c.decodeIfPresent(ThemePalette.self, forKey: .dark)) ?? ThemePresets.baseDark)
            .completed(with: ThemePresets.baseDark)
        light = ((try? c.decodeIfPresent(ThemePalette.self, forKey: .light)) ?? ThemePresets.baseLight)
            .completed(with: ThemePresets.baseLight)
        let radius = (try? c.decodeIfPresent(Double.self, forKey: .cornerRadius)) ?? 0
        cornerRadius = min(max(radius.isFinite ? radius : 0, Self.radiusRange.lowerBound), Self.radiusRange.upperBound)
        density = (try? c.decodeIfPresent(ThemeDensity.self, forKey: .density)) ?? .standard
        fonts = (try? c.decodeIfPresent(ThemeFonts.self, forKey: .fonts)) ?? ThemeFonts()
        background = (try? c.decodeIfPresent(ThemeBackground.self, forKey: .background)) ?? ThemeBackground()
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? Self.formatVersion
    }

    func palette(dark isDark: Bool) -> ThemePalette { isDark ? dark : light }

    /// Same look, new identity: for "Duplicate" and for saving an edited preset.
    func copy(named name: String) -> ThemeSpec {
        var c = self
        c.id = UUID().uuidString.lowercased()
        c.name = name
        return c
    }
}

extension ThemeSpec {
    static func decodeFile(_ data: Data) throws -> ThemeSpec {
        // Cap the size: an embedded wallpaper is fine, a runaway file is not.
        guard data.count < 40_000_000 else { throw ThemeFileError.tooLarge }
        do {
            return try JSONDecoder().decode(ThemeSpec.self, from: data)
        } catch {
            throw ThemeFileError.unreadable
        }
    }

    func encodedFile() throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(self)
    }
}

enum ThemeFileError: LocalizedError {
    case tooLarge, unreadable
    var errorDescription: String? {
        switch self {
        case .tooLarge: "That theme file is too large."
        case .unreadable: "That file isn’t a Groyp Surfer theme."
        }
    }
}
