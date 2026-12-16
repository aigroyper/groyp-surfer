import SwiftUI
import AppKit

// How views get their window's theme.
//
// A theme belongs to a profile, and each browser window shows its own profile's theme. The window
// root hands that profile's tokens down through SwiftUI's environment (`ProfileTheme`), and views
// read them with
//
//     @Environment(\.theme) private var theme
//     ... .foregroundStyle(theme.text).font(theme.ui(13)).background(theme.cardShape.fill(theme.card))
//
// Because the value travels with the view tree, a view can only ever see the theme of the window
// it is in, however and whenever SwiftUI decides to update it. AppKit code that has no
// environment names its window's theme explicitly: `ThemeManager.forWindow(window).tokens`.

extension EnvironmentValues {
    /// The theme of the profile whose window this view is in.
    @Entry var theme: ThemeTokens = ThemeTokens.standard
}

extension ThemeTokens {
    /// The default theme, for views outside any window (previews, tests) and before a root sets one.
    static let standard = ThemeTokens(spec: ThemePresets.groypSurfer)

    // MARK: Colors

    var window: Color { color(.window) }
    var chrome: Color { color(.chrome) }
    var surface: Color { color(.surface) }
    var surfaceRaised: Color { color(.surfaceRaised) }
    var surfaceHover: Color { color(.surfaceHover) }
    var stroke: Color { color(.stroke) }
    var strokeStrong: Color { color(.strokeStrong) }

    /// New-tab shortcut cards and the assistant column's cards.
    var card: Color { color(.card) }
    var cardHover: Color { color(.cardHover) }
    var cardStroke: Color { color(.cardStroke) }

    var text: Color { color(.text) }
    var textSecondary: Color { color(.textSecondary) }
    /// Muted text. The built-in themes keep it about 4.5:1 or better on `surface`.
    var textTertiary: Color { color(.textTertiary) }

    /// Accent: ink fading to grey in the default theme; any color in a custom one.
    var accentInk: Color { color(.accent) }
    var accentInkMuted: Color { color(.accentMuted) }
    var danger: Color { color(.danger) }
    var success: Color { color(.success) }
    /// Rim drawn around the page while an assistant acts on it.
    var agentGlow: Color { color(.agentGlow) }
    var warning: Color { color(.warning) }

    var glow: LinearGradient { LinearGradient(colors: [accentInk, accentInkMuted], startPoint: .leading, endPoint: .trailing) }
    var glowDiagonal: LinearGradient { LinearGradient(colors: [accentInk, accentInkMuted], startPoint: .topLeading, endPoint: .bottomTrailing) }

    /// AppKit twins, for views that set colors on NSView/NSWindow. They adapt to appearance.
    var windowNS: NSColor { nsColor(.window) }
    var textNS: NSColor { nsColor(.text) }
    var textSecondaryNS: NSColor { nsColor(.textSecondary) }
    var textTertiaryNS: NSColor { nsColor(.textTertiary) }
    var surfaceRaisedNS: NSColor { nsColor(.surfaceRaised) }

    // MARK: Shapes

    /// Corner radii, from the theme's base radius. 0 (the default) is the square Groyp Surfer look.
    struct Radii {
        let base: CGFloat
        /// Fields, chips, buttons, row highlights.
        var control: CGFloat { (base * 0.6).rounded() }
        /// Cards, menus and bubbles.
        var card: CGFloat { base }
        /// Large floating surfaces: popups, sheets, the assistant column.
        var panel: CGFloat { (base * 1.25).rounded() }
        /// The window frame and the assistant composer.
        var large: CGFloat { (base * 1.6).rounded() }
    }

    var radius: Radii { Radii(base: CGFloat(spec.cornerRadius)) }

    var controlShape: RoundedRectangle { RoundedRectangle(cornerRadius: radius.control, style: .continuous) }
    var cardShape: RoundedRectangle { RoundedRectangle(cornerRadius: radius.card, style: .continuous) }
    var panelShape: RoundedRectangle { RoundedRectangle(cornerRadius: radius.panel, style: .continuous) }
    /// Large soft surfaces: the window frame and the assistant composer.
    var largeShape: RoundedRectangle { RoundedRectangle(cornerRadius: radius.large, style: .continuous) }
    /// The rounded frame holding the toolbar, page and assistant column.
    var frameShape: RoundedRectangle { RoundedRectangle(cornerRadius: radius.panel, style: .continuous) }

    // MARK: Density

    /// Spacing scale, multiplied by the theme's density.
    struct Spacing {
        let k: CGFloat
        var xxs: CGFloat { 2 * k }
        var xs: CGFloat { 4 * k }
        var s: CGFloat { 8 * k }
        var m: CGFloat { 12 * k }
        var l: CGFloat { 16 * k }
        var xl: CGFloat { 24 * k }
    }

    var space: Spacing { Spacing(k: spec.density.scale) }

    /// Toolbar row and address field heights for the theme's density.
    var toolbarHeight: CGFloat { spec.density.toolbarHeight }
    var fieldHeight: CGFloat { spec.density.fieldHeight }

    // MARK: Type

    /// Uppercase for the "console" label voice, or nil when the theme turns it off.
    var labelCase: Text.Case? { spec.fonts.uppercaseLabels ? .uppercase : nil }

    /// A SwiftUI font for a theme font choice, scaled by the theme's size scale.
    func font(_ choice: FontChoice, _ size: CGFloat, _ weight: Font.Weight = .regular, relativeTo style: Font.TextStyle? = nil) -> Font {
        let s = size * CGFloat(spec.fonts.scale)
        let rel = style ?? TypeScale.style(for: size)
        switch choice {
        case .bundled(let name), .family(let name): return .custom(name, size: s, relativeTo: rel).weight(weight)
        case .system: return .system(size: s, weight: weight)
        case .systemRounded: return .system(size: s, weight: weight, design: .rounded)
        case .systemSerif: return .system(size: s, weight: weight, design: .serif)
        case .systemMono: return .system(size: s, weight: weight, design: .monospaced)
        }
    }

    /// The body face.
    func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { font(spec.fonts.body, size, weight) }
    /// The display face (Aldrich by default). For the wordmark and headings at 13pt or more; small labels use `ui`.
    func display(_ size: CGFloat) -> Font { font(spec.fonts.display, size) }
    func wordmark(_ size: CGFloat) -> Font { font(spec.fonts.display, size, relativeTo: .largeTitle) }
    func dataMono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { font(spec.fonts.mono, size, weight) }

    /// AppKit fonts. The body face at a variable weight (400 regular, 600 semibold), scaled by the theme.
    func uiFont(size: CGFloat, weight: CGFloat = 400) -> NSFont {
        Typeface.nsFont(spec.fonts.body, size: size * CGFloat(spec.fonts.scale), weight: weight)
    }

    /// The face assistant replies are read in: the theme's reading font, else the body font.
    func readingFont(size: CGFloat, weight: CGFloat = 400) -> NSFont {
        Typeface.nsFont(spec.fonts.reading ?? spec.fonts.body, size: size * CGFloat(spec.fonts.scale), weight: weight)
    }

    func monoFont(size: CGFloat) -> NSFont {
        Typeface.nsFont(spec.fonts.mono, size: size * CGFloat(spec.fonts.scale), weight: 400, mono: true)
    }
}

extension ThemeTokens: Equatable {
    /// Tokens are derived from the spec, so equal specs draw the same. Lets SwiftUI skip views whose
    /// theme didn't change.
    static func == (a: ThemeTokens, b: ThemeTokens) -> Bool { a.spec == b.spec }
}

/// Puts a profile's theme, and its light or dark mode, on a window's views. Applied at the root
/// of every browser window and of each popup window hosted outside the window's view tree.
struct ProfileTheme: ViewModifier {
    @ObservedObject var settings: BrowserSettings

    func body(content: Content) -> some View {
        content
            .environment(\.theme, settings.theme.tokens)
            .preferredColorScheme(settings.appearance.colorScheme)
    }
}

/// Hands a theme manager's tokens to a view hosted in its own window (a popup, a drag ghost),
/// following edits to that theme.
struct ThemedRoot<Content: View>: View {
    let manager: ThemeManager
    @ViewBuilder var content: Content

    var body: some View { content.environment(\.theme, manager.tokens) }
}

extension AppAppearance {
    /// The window's color scheme; nil follows macOS.
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

// MARK: Label voice

private struct LabelCaseModifier: ViewModifier {
    @Environment(\.theme) private var theme
    let tracking: CGFloat

    func body(content: Content) -> some View {
        content.textCase(theme.labelCase).tracking(theme.labelCase == nil ? 0 : tracking)
    }
}

private struct SpaceLabelModifier: ViewModifier {
    @Environment(\.theme) private var theme
    let size: CGFloat
    let tracking: CGFloat
    let weight: Font.Weight

    func body(content: Content) -> some View {
        content.font(theme.ui(size, weight)).modifier(LabelCaseModifier(tracking: tracking))
    }
}

extension View {
    /// Uppercase, widely tracked label: the console-readout voice used across the chrome.
    func spaceLabel(_ size: CGFloat = TypeScale.caption, tracking: CGFloat = 1.6, weight: Font.Weight = .semibold) -> some View {
        modifier(SpaceLabelModifier(size: size, tracking: tracking, weight: weight))
    }

    /// The theme's label case with tracking. Tracking only applies to uppercase labels;
    /// mixed-case text in a theme with uppercase labels off is left untracked.
    func labelCase(tracking: CGFloat) -> some View {
        modifier(LabelCaseModifier(tracking: tracking))
    }

    func themeShadow(_ token: Theme.ShadowToken = Theme.shadow) -> some View {
        shadow(color: token.color, radius: token.radius, y: token.y)
    }
}
