import SwiftUI
import AppKit
import CoreText

/// Browser chrome palette. Applies to Parallax's own UI only — web content is never recolored.
/// Every color adapts to the effective appearance (Settings ▸ General ▸ Appearance).
enum Theme {
    // Dark: monochrome "void" palette inspired by darkweather.ai — near-black surfaces,
    // off-white ink, hairline white strokes, square corners everywhere.
    // Light: the same idea inverted — paper surfaces, near-black ink, hairline black strokes.
    static let window = adaptive(dark: 0x050505, light: 0xF6F6F6)
    static let chrome = adaptive(dark: 0x0A0A0A, light: 0xEFEFEF)
    static let surface = adaptive(dark: 0x121212, light: 0xFFFFFF)
    static let surfaceRaised = adaptive(dark: 0x1C1C1C, light: 0xE6E6E6)
    static let surfaceHover = adaptive(dark: 0x171717, light: 0xEBEBEB)
    static let stroke = adaptive(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.10, lightAlpha: 0.10)
    static let strokeStrong = adaptive(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.20, lightAlpha: 0.22)

    /// New-tab shortcut cards, matched to the Umbra extension's surface fills.
    /// Corners stay square; the extension's radius is not used.
    static let card = adaptive(dark: 0xFFFFFF, light: 0xFFFFFF, darkAlpha: 0.035, lightAlpha: 0.72)
    static let cardHover = adaptive(dark: 0xFFFFFF, light: 0xFFFFFF, darkAlpha: 0.06, lightAlpha: 0.92)
    static let cardStroke = adaptive(dark: 0xFFFFFF, light: 0x14141E, darkAlpha: 0.075, lightAlpha: 0.08)

    static let text = adaptive(dark: 0xFEFEFF, light: 0x0A0A0A)
    static let textSecondary = adaptive(dark: 0xA1A1A1, light: 0x4F4F4F)
    static let textTertiary = adaptive(dark: 0x737373, light: 0x858585)

    // Accent "glow": ink fading to grey (white-on-void in dark, black-on-paper in light).
    static let glowViolet = adaptive(dark: 0xFEFEFF, light: 0x0A0A0A)
    static let glowCyan = adaptive(dark: 0xCFD0D4, light: 0x404040)
    static let danger = adaptive(dark: 0xFF6568, light: 0xD62C30)
    static let success = adaptive(dark: 0x5EE6A8, light: 0x12915A)
    /// Rim drawn around the page while an assistant acts on it. White on dark, ink on the light paper.
    static let agentGlow = adaptive(dark: 0xFFFFFF, light: 0x0A0A0A)
    static let warning = adaptive(dark: 0xF99C00, light: 0xB86E00)

    static let glow = LinearGradient(colors: [glowViolet, glowCyan], startPoint: .leading, endPoint: .trailing)
    static let glowDiagonal = LinearGradient(colors: [glowViolet, glowCyan], startPoint: .topLeading, endPoint: .bottomTrailing)

    /// AppKit version of `window`, for the NSWindow background behind the SwiftUI content.
    static let windowNS = adaptiveNS(dark: 0x050505, light: 0xF6F6F6)
    /// AppKit version of `text`, for the assistant field's insertion point and glyphs.
    static let textNS = adaptiveNS(dark: 0xFEFEFF, light: 0x0A0A0A)
    static let textSecondaryNS = adaptiveNS(dark: 0xA1A1A1, light: 0x4F4F4F)
    static let textTertiaryNS = adaptiveNS(dark: 0x737373, light: 0x858585)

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

extension Font {
    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .custom(Typeface.body, fixedSize: size).weight(weight)
    }
    static func display(_ size: CGFloat) -> Font { .custom(Typeface.display, fixedSize: size) }
    static func wordmark(_ size: CGFloat) -> Font { .custom(Typeface.display, fixedSize: size) }
    static func dataMono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .custom(Typeface.mono, fixedSize: size).weight(weight)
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

/// A small square icon button used in the toolbar.
struct ChromeButton: View {
    private let symbol: String
    /// Draws the Grok mark instead of `symbol`.
    private let grokMark: Bool
    var help: String = ""
    var isEnabled: Bool = true
    var size: CGFloat = 28
    let action: () -> Void
    @State private var hovering = false

    init(symbol: String = "", grokMark: Bool = false, help: String = "", isEnabled: Bool = true, size: CGFloat = 28, action: @escaping () -> Void) {
        self.symbol = symbol
        self.grokMark = grokMark
        self.help = help
        self.isEnabled = isEnabled
        self.size = size
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Group {
                if grokMark {
                    Image("GrokMark")
                        .resizable()
                        .renderingMode(.template)
                        .scaledToFit()
                        .frame(width: 15, height: 15)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: 13, weight: .semibold))
                }
            }
            .foregroundStyle(isEnabled ? (hovering ? Theme.text : Theme.textSecondary) : Theme.textTertiary.opacity(0.6))
            .frame(width: size, height: size)
            .background(
                Rectangle()
                    .fill(hovering && isEnabled ? Theme.surfaceRaised : .clear)
            )
            .contentShape(Rectangle())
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
