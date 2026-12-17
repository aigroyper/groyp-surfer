import SwiftUI
import AppKit
import CoreText

/// The chrome's theme-independent constants. Everything a theme changes (colors, corners, density,
/// fonts) belongs to a profile and comes from the window's environment: `@Environment(\.theme)`,
/// see ThemeEnvironment.swift. Web content is never recolored.
enum Theme {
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

    /// Gap between the window edge and the frame holding the toolbar, page and assistant column.
    static let frameInset: CGFloat = 8
}

/// Fonts. The default theme uses the bundled typefaces (SIL OFL, see Resources/Fonts), mirroring
/// darkweather.ai: Aldrich for the wordmark, headings and buttons, Open Sans for body/UI text,
/// Geist Mono for URLs and data. Themes may pick system or installed families instead.
enum Typeface {
    static let aldrich = "Aldrich-Regular"
    static let openSans = "OpenSans-Regular"
    static let geistMono = "GeistMono-Regular"
    /// The "Tech" title face: squared, older-feeling tech lettering.
    static let chakraPetch = "ChakraPetch-SemiBold"
    static let geist = "Geist-Regular"

    /// Registers the bundled fonts for this process. Call once, before any UI is built.
    static func registerBundledFonts() {
        let urls = Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? []
        CTFontManagerRegisterFontURLs(urls as CFArray, .process, true, nil)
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
        // Static families (Geist, Chakra Petch) ship one file per weight: pick the family member.
        let hasWeightAxis = (CTFontCopyVariationAxes(base as CTFont) as? [[CFString: Any]])?
            .contains { ($0[kCTFontVariationAxisIdentifierKey] as? NSNumber)?.intValue == 0x77676874 } ?? false
        if !hasWeightAxis, let family = base.familyName {
            let managerWeight = weight >= 650 ? 9 : weight >= 550 ? 8 : weight >= 450 ? 6 : 5
            return NSFontManager.shared.font(withFamily: family, traits: [], weight: managerWeight, size: size) ?? base
        }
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
    @Environment(\.theme) private var theme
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

    private var shape: AnyShape { round ? AnyShape(Circle()) : AnyShape(theme.controlShape) }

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
            .foregroundStyle(isEnabled ? (hovering ? theme.text : theme.textSecondary) : theme.textTertiary.opacity(0.6))
            .frame(width: size, height: size)
            .background(
                shape
                    .fill(hovering && isEnabled ? theme.surface : .clear)
            )
            .overlay(
                shape
                    .stroke(hovering && isEnabled ? theme.strokeStrong : .clear, lineWidth: 1)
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
