import SwiftUI
import AppKit
import CoreText

/// Browser chrome tokens. Applies to Parallax's own UI only — web content is never recolored.
/// Every value comes from the active theme (`ThemeManager`, Settings ▸ Appearance) and every color
/// adapts to the effective appearance (dark or light). Reading a token inside a view's body
/// subscribes that view to theme changes.
enum Theme {
    static var tokens: ThemeTokens { ThemeManager.current.tokens }
    static var spec: ThemeSpec { tokens.spec }

    static var window: Color { tokens.color(.window) }
    static var chrome: Color { tokens.color(.chrome) }
    static var surface: Color { tokens.color(.surface) }
    static var surfaceRaised: Color { tokens.color(.surfaceRaised) }
    static var surfaceHover: Color { tokens.color(.surfaceHover) }
    static var stroke: Color { tokens.color(.stroke) }
    static var strokeStrong: Color { tokens.color(.strokeStrong) }

    /// New-tab shortcut cards and the assistant column's cards.
    static var card: Color { tokens.color(.card) }
    static var cardHover: Color { tokens.color(.cardHover) }
    static var cardStroke: Color { tokens.color(.cardStroke) }

    static var text: Color { tokens.color(.text) }
    static var textSecondary: Color { tokens.color(.textSecondary) }
    /// Muted text. The built-in themes keep it about 4.5:1 or better on `surface`.
    static var textTertiary: Color { tokens.color(.textTertiary) }

    /// Accent: ink fading to grey in the default theme; any color in a custom one.
    static var accentInk: Color { tokens.color(.accent) }
    static var accentInkMuted: Color { tokens.color(.accentMuted) }
    static var danger: Color { tokens.color(.danger) }
    static var success: Color { tokens.color(.success) }
    /// Rim drawn around the page while an assistant acts on it.
    static var agentGlow: Color { tokens.color(.agentGlow) }
    static var warning: Color { tokens.color(.warning) }

    static var glow: LinearGradient { LinearGradient(colors: [accentInk, accentInkMuted], startPoint: .leading, endPoint: .trailing) }
    static var glowDiagonal: LinearGradient { LinearGradient(colors: [accentInk, accentInkMuted], startPoint: .topLeading, endPoint: .bottomTrailing) }

    /// Dims the page behind a modal surface (Settings, History, Tab Search).
    static let scrim = Color.black.opacity(0.45)
    /// Drop shadow under a floating surface.
    static let shadow = ShadowToken(color: .black.opacity(0.4), radius: 20, y: 8)
    /// A lighter shadow for small floating pieces (a dragged tab, a search field).
    static let shadowSmall = ShadowToken(color: .black.opacity(0.25), radius: 12, y: 6)

    struct ShadowToken {
        var color: Color
        var radius: CGFloat
        var y: CGFloat
    }

    /// Corner radii, from the theme's base radius. 0 (the default) is the square Parallax look.
    enum Radius {
        static var base: CGFloat { CGFloat(Theme.spec.cornerRadius) }
        /// Fields, chips, buttons, row highlights.
        static var control: CGFloat { (base * 0.6).rounded() }
        /// Cards, menus and bubbles.
        static var card: CGFloat { base }
        /// Large floating surfaces: popups, sheets, the assistant column.
        static var panel: CGFloat { (base * 1.25).rounded() }
    }

    static var controlShape: RoundedRectangle { RoundedRectangle(cornerRadius: Radius.control, style: .continuous) }
    static var cardShape: RoundedRectangle { RoundedRectangle(cornerRadius: Radius.card, style: .continuous) }
    static var panelShape: RoundedRectangle { RoundedRectangle(cornerRadius: Radius.panel, style: .continuous) }
    /// Large soft surfaces: the window frame and the assistant composer.
    static var largeShape: RoundedRectangle { RoundedRectangle(cornerRadius: (Radius.base * 1.6).rounded(), style: .continuous) }
    /// The rounded frame holding the toolbar, page and assistant column.
    static var frameShape: RoundedRectangle { RoundedRectangle(cornerRadius: Radius.panel, style: .continuous) }
    /// Gap between the window edge and that frame.
    static let frameInset: CGFloat = 8

    /// Spacing scale, multiplied by the theme's density.
    enum Space {
        private static var k: CGFloat { Theme.spec.density.scale }
        static var xxs: CGFloat { 2 * k }
        static var xs: CGFloat { 4 * k }
        static var s: CGFloat { 8 * k }
        static var m: CGFloat { 12 * k }
        static var l: CGFloat { 16 * k }
        static var xl: CGFloat { 24 * k }
    }

    /// Toolbar row and address field heights for the theme's density.
    static var toolbarHeight: CGFloat { spec.density.toolbarHeight }
    static var fieldHeight: CGFloat { spec.density.fieldHeight }

    /// Uppercase for the "console" label voice, or nil when the theme turns it off.
    static var labelCase: Text.Case? { spec.fonts.uppercaseLabels ? .uppercase : nil }

    /// AppKit twins, for views that set colors on NSView/NSWindow. They adapt to appearance;
    /// views holding them should re-read them on `ThemeManager.didChange`.
    static var windowNS: NSColor { tokens.nsColor(.window) }
    static var textNS: NSColor { tokens.nsColor(.text) }
    static var textSecondaryNS: NSColor { tokens.nsColor(.textSecondary) }
    static var textTertiaryNS: NSColor { tokens.nsColor(.textTertiary) }
    static var surfaceRaisedNS: NSColor { tokens.nsColor(.surfaceRaised) }
}

/// Fonts. The default theme uses the bundled typefaces (SIL OFL, see Resources/Fonts), mirroring
/// darkweather.ai: Aldrich for the wordmark, headings and buttons, Open Sans for body/UI text,
/// Geist Mono for URLs and data. Themes may pick system or installed families instead.
enum Typeface {
    static let aldrich = "Aldrich-Regular"
    static let openSans = "OpenSans-Regular"
    static let geistMono = "GeistMono-Regular"

    /// Registers the bundled fonts for this process. Call once, before any UI is built.
    static func registerBundledFonts() {
        let urls = Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? []
        CTFontManagerRegisterFontURLs(urls as CFArray, .process, true, nil)
    }

    /// The body font at a variable weight (400 regular, 600 semibold), scaled by the theme.
    static func uiFont(size: CGFloat, weight: CGFloat = 400) -> NSFont {
        nsFont(Theme.spec.fonts.body, size: size * CGFloat(Theme.spec.fonts.scale), weight: weight)
    }

    /// The face assistant replies are read in: the theme's reading font, else the body font.
    static func readingFont(size: CGFloat, weight: CGFloat = 400) -> NSFont {
        let fonts = Theme.spec.fonts
        return nsFont(fonts.reading ?? fonts.body, size: size * CGFloat(fonts.scale), weight: weight)
    }

    static func monoFont(size: CGFloat) -> NSFont {
        nsFont(Theme.spec.fonts.mono, size: size * CGFloat(Theme.spec.fonts.scale), weight: 400, mono: true)
    }

    static func nsFont(_ choice: FontChoice, size: CGFloat, weight: CGFloat, mono: Bool = false) -> NSFont {
        let nsWeight: NSFont.Weight = weight >= 650 ? .bold : weight >= 550 ? .semibold : weight >= 450 ? .medium : .regular
        func system(_ design: NSFontDescriptor.SystemDesign) -> NSFont {
            let base = NSFont.systemFont(ofSize: size, weight: nsWeight)
            guard let d = base.fontDescriptor.withDesign(design) else { return base }
            return NSFont(descriptor: d, size: size) ?? base
        }
        let fallback = mono ? NSFont.monospacedSystemFont(ofSize: size, weight: nsWeight) : NSFont.systemFont(ofSize: size, weight: nsWeight)
        switch choice {
        case .bundled(let name):
            return variableFont(named: name, size: size, weight: weight) ?? fallback
        case .family(let family):
            return NSFontManager.shared.font(withFamily: family, traits: weight >= 550 ? .boldFontMask : [], weight: 5, size: size) ?? fallback
        case .system: return .systemFont(ofSize: size, weight: nsWeight)
        case .systemRounded: return system(.rounded)
        case .systemSerif: return system(.serif)
        case .systemMono: return .monospacedSystemFont(ofSize: size, weight: nsWeight)
        }
    }

    private static func variableFont(named name: String, size: CGFloat, weight: CGFloat) -> NSFont? {
        guard let base = NSFont(name: name, size: size) else { return nil }
        guard abs(weight - 400) > 0.5 else { return base }
        let descriptor = CTFontDescriptorCreateCopyWithVariation(
            base.fontDescriptor as CTFontDescriptor,
            NSNumber(value: 0x77676874),
            weight
        )
        return NSFont(descriptor: descriptor as NSFontDescriptor, size: size)
    }

    /// Installed font families, for the editor's pickers.
    static var installedFamilies: [String] { NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") } }
}

/// Type scale. Sizes are the defaults; each scales with its text style when the system text size changes.
enum TypeScale {
    static let caption: CGFloat = 11
    static let footnote: CGFloat = 12
    static let body: CGFloat = 13
    static let callout: CGFloat = 14
    static let title: CGFloat = 15
    static let headline: CGFloat = 17
    static let display: CGFloat = 22

    /// The text style a size scales with.
    static func style(for size: CGFloat) -> Font.TextStyle {
        switch size {
        case ..<11.5: .caption
        case ..<12.5: .footnote
        case ..<13.5: .body
        case ..<14.5: .callout
        case ..<16: .title3
        case ..<20: .title2
        default: .largeTitle
        }
    }
}

extension Font {
    /// A SwiftUI font for a theme font choice, scaled by the theme's size scale.
    static func themed(_ choice: FontChoice, _ size: CGFloat, _ weight: Font.Weight = .regular, relativeTo style: Font.TextStyle? = nil) -> Font {
        let s = size * CGFloat(Theme.spec.fonts.scale)
        let rel = style ?? TypeScale.style(for: size)
        switch choice {
        case .bundled(let name), .family(let name): return .custom(name, size: s, relativeTo: rel).weight(weight)
        case .system: return .system(size: s, weight: weight)
        case .systemRounded: return .system(size: s, weight: weight, design: .rounded)
        case .systemSerif: return .system(size: s, weight: weight, design: .serif)
        case .systemMono: return .system(size: s, weight: weight, design: .monospaced)
        }
    }

    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        themed(Theme.spec.fonts.body, size, weight)
    }
    /// The display face (Aldrich by default). For the wordmark and headings at 13pt or more; small labels use `ui`.
    static func display(_ size: CGFloat) -> Font {
        themed(Theme.spec.fonts.display, size)
    }
    static func wordmark(_ size: CGFloat) -> Font { themed(Theme.spec.fonts.display, size, relativeTo: .largeTitle) }
    static func dataMono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        themed(Theme.spec.fonts.mono, size, weight)
    }
}

extension View {
    /// Uppercase, widely tracked label: the console-readout voice used across the chrome.
    func spaceLabel(_ size: CGFloat = TypeScale.caption, tracking: CGFloat = 1.6, weight: Font.Weight = .semibold) -> some View {
        font(.ui(size, weight)).textCase(Theme.labelCase).tracking(Theme.labelCase == nil ? 0 : tracking)
    }

    /// The theme's label case with tracking. Tracking only applies to uppercase labels;
    /// mixed-case text in a theme with uppercase labels off is left untracked.
    func labelCase(tracking: CGFloat) -> some View {
        textCase(Theme.labelCase).tracking(Theme.labelCase == nil ? 0 : tracking)
    }

    func themeShadow(_ token: Theme.ShadowToken = Theme.shadow) -> some View {
        shadow(color: token.color, radius: token.radius, y: token.y)
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

/// A small icon button. Square in the toolbar; `round` gives the circular version the assistant column uses.
struct ChromeButton: View {
    private let symbol: Lucide
    /// Draws the Grok mark instead of `symbol`.
    private let assistantMark: Bool
    var help: String = ""
    var isEnabled: Bool = true
    var size: CGFloat = 28
    var round = false
    let action: () -> Void
    @State private var hovering = false

    init(symbol: Lucide = .sparkles, assistantMark: Bool = false, help: String = "", isEnabled: Bool = true, size: CGFloat = 28,
         round: Bool = false, action: @escaping () -> Void) {
        self.symbol = symbol
        self.assistantMark = assistantMark
        self.help = help
        self.isEnabled = isEnabled
        self.size = size
        self.round = round
        self.action = action
    }

    private var shape: AnyShape { round ? AnyShape(Circle()) : AnyShape(Theme.controlShape) }

    var body: some View {
        Button(action: action) {
            Group {
                if assistantMark {
                    Image("GrokMark")
                        .resizable()
                        .renderingMode(.template)
                        .scaledToFit()
                        .frame(width: 15, height: 15)
                } else {
                    Icon(symbol, size: round ? 14 : 16)
                }
            }
            .foregroundStyle(isEnabled ? (hovering ? Theme.text : Theme.textSecondary) : Theme.textTertiary.opacity(0.6))
            .frame(width: size, height: size)
            .background(
                shape
                    .fill(hovering && isEnabled ? Theme.surface : .clear)
            )
            .overlay(
                shape
                    .stroke(hovering && isEnabled ? Theme.strokeStrong : .clear, lineWidth: 1)
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .onHover { hovering = $0 }
        .help(help)
        // `.help` is only a tooltip. VoiceOver needs a label, or it reads the symbol name.
        .accessibilityLabel(help)
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}
