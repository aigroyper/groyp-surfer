import SwiftUI
import AppKit
import CoreText

/// Browser chrome palette. Applies to Parallax's own UI only — web content is never recolored.
/// Every color adapts to the effective appearance (Settings ▸ General ▸ Appearance).
enum Theme {
    // Dark: "launch control" palette — true-black surfaces, off-white ink, hairline white strokes,
    // square corners, uppercase tracked labels. Light: the same idea on paper.
    static let window = adaptive(dark: 0x000000, light: 0xF4F4F2)
    static let chrome = adaptive(dark: 0x000000, light: 0xF4F4F2)
    static let surface = adaptive(dark: 0x0B0B0C, light: 0xFFFFFF)
    static let surfaceRaised = adaptive(dark: 0x18181A, light: 0xE6E6E4)
    static let surfaceHover = adaptive(dark: 0x121214, light: 0xEBEBE9)
    static let stroke = adaptive(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.11, lightAlpha: 0.11)
    static let strokeStrong = adaptive(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.26, lightAlpha: 0.26)

    /// New-tab shortcut cards, matched to the Umbra extension's surface fills.
    /// Corners stay square; the extension's radius is not used.
    static let card = adaptive(dark: 0xFFFFFF, light: 0xFFFFFF, darkAlpha: 0.035, lightAlpha: 0.72)
    static let cardHover = adaptive(dark: 0xFFFFFF, light: 0xFFFFFF, darkAlpha: 0.06, lightAlpha: 0.92)
    static let cardStroke = adaptive(dark: 0xFFFFFF, light: 0x14141E, darkAlpha: 0.075, lightAlpha: 0.08)

    static let text = adaptive(dark: 0xFEFEFF, light: 0x0A0A0A)
    static let textSecondary = adaptive(dark: 0xA1A1A1, light: 0x4F4F4F)
    /// About 4.5:1 or better on `surface` in both modes (5.1:1 dark, 5.7:1 light).
    static let textTertiary = adaptive(dark: 0x858585, light: 0x666666)

    // Accent: ink fading to grey (white-on-void in dark, black-on-paper in light).
    static let accentInk = adaptive(dark: 0xFEFEFF, light: 0x0A0A0A)
    static let accentInkMuted = adaptive(dark: 0xCFD0D4, light: 0x404040)
    static let danger = adaptive(dark: 0xFF6568, light: 0xD62C30)
    static let success = adaptive(dark: 0x5EE6A8, light: 0x12915A)
    /// Rim drawn around the page while an assistant acts on it. White on dark, ink on the light paper.
    static let agentGlow = adaptive(dark: 0xFFFFFF, light: 0x0A0A0A)
    static let warning = adaptive(dark: 0xF99C00, light: 0xB86E00)

    static let glow = LinearGradient(colors: [accentInk, accentInkMuted], startPoint: .leading, endPoint: .trailing)
    static let glowDiagonal = LinearGradient(colors: [accentInk, accentInkMuted], startPoint: .topLeading, endPoint: .bottomTrailing)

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

    /// Corner radii. Everything is near-square: hardware edges, not soft bubbles.
    enum Radius {
        /// Fields, chips, small pills.
        static let control: CGFloat = 2
        /// Cards and bubbles inside the column.
        static let card: CGFloat = 2
        /// The column itself and the composer.
        static let panel: CGFloat = 3
    }

    /// Spacing scale.
    enum Space {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
    }

    /// AppKit version of `window`, for the NSWindow background behind the SwiftUI content.
    static let windowNS = adaptiveNS(dark: 0x000000, light: 0xF4F4F2)
    /// AppKit version of `text`, for the assistant field's insertion point and glyphs.
    static let textNS = adaptiveNS(dark: 0xFEFEFF, light: 0x0A0A0A)
    static let textSecondaryNS = adaptiveNS(dark: 0xA1A1A1, light: 0x4F4F4F)
    static let textTertiaryNS = adaptiveNS(dark: 0x858585, light: 0x666666)
    static let surfaceRaisedNS = adaptiveNS(dark: 0x18181A, light: 0xE6E6E4)

    private static func adaptive(dark: UInt32, light: UInt32, darkAlpha: CGFloat = 1, lightAlpha: CGFloat = 1) -> Color {
        Color(nsColor: adaptiveNS(dark: dark, light: light, darkAlpha: darkAlpha, lightAlpha: lightAlpha))
    }

    private static func adaptiveNS(dark: UInt32, light: UInt32, darkAlpha: CGFloat = 1, lightAlpha: CGFloat = 1) -> NSColor {
        func ns(_ hex: UInt32, _ a: CGFloat) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: a)
        }
        let d = ns(dark, darkAlpha), l = ns(light, lightAlpha)
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? d : l
        }
    }
}

/// Bundled typefaces (SIL OFL, see Resources/Fonts), mirroring darkweather.ai:
/// Aldrich for the wordmark, headings and buttons,
/// Open Sans for body/UI text, Geist Mono for URLs and data.
enum Typeface {
    static let display = "Aldrich-Regular"
    static let body = "OpenSans-Regular"
    static let mono = "GeistMono-Regular"

    /// Registers the bundled fonts for this process. Call once, before any UI is built.
    static func registerBundledFonts() {
        let urls = Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? []
        CTFontManagerRegisterFontURLs(urls as CFArray, .process, true, nil)
    }

    /// Open Sans at a variable weight (`wght` 400 regular, 600 semibold). Falls back to the system font.
    static func uiFont(size: CGFloat, weight: CGFloat = 400) -> NSFont {
        variableFont(named: body, size: size, weight: weight) ?? .systemFont(ofSize: size)
    }

    static func monoFont(size: CGFloat) -> NSFont {
        variableFont(named: mono, size: size, weight: 400) ?? .monospacedSystemFont(ofSize: size, weight: .regular)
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
    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .custom(Typeface.body, size: size, relativeTo: TypeScale.style(for: size)).weight(weight)
    }
    /// Aldrich. For the wordmark and headings at 13pt or more; small labels use `ui`.
    static func display(_ size: CGFloat) -> Font {
        .custom(Typeface.display, size: size, relativeTo: TypeScale.style(for: size))
    }
    static func wordmark(_ size: CGFloat) -> Font { .custom(Typeface.display, size: size, relativeTo: .largeTitle) }
    static func dataMono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .custom(Typeface.mono, size: size, relativeTo: TypeScale.style(for: size)).weight(weight)
    }
}

extension View {
    /// Uppercase, widely tracked label: the console-readout voice used across the chrome.
    func spaceLabel(_ size: CGFloat = TypeScale.caption, tracking: CGFloat = 1.6, weight: Font.Weight = .semibold) -> some View {
        font(.ui(size, weight)).textCase(.uppercase).tracking(tracking)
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
    private let symbol: String
    /// Draws the Grok mark instead of `symbol`.
    private let assistantMark: Bool
    var help: String = ""
    var isEnabled: Bool = true
    var size: CGFloat = 28
    var round = false
    let action: () -> Void
    @State private var hovering = false

    init(symbol: String = "", assistantMark: Bool = false, help: String = "", isEnabled: Bool = true, size: CGFloat = 28,
         round: Bool = false, action: @escaping () -> Void) {
        self.symbol = symbol
        self.assistantMark = assistantMark
        self.help = help
        self.isEnabled = isEnabled
        self.size = size
        self.round = round
        self.action = action
    }

    private var shape: AnyShape { round ? AnyShape(Circle()) : AnyShape(Rectangle()) }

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
                    Image(systemName: symbol)
                        .font(.system(size: round ? 12 : 13, weight: .semibold))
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
