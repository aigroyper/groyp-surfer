import SwiftUI
import CoreText

/// Browser chrome palette. Applies to Parallax's own UI only — web content is never recolored.
enum Theme {
    // Monochrome "void" palette inspired by darkweather.ai: near-black surfaces, off-white ink,
    // hairline white strokes, square corners everywhere.
    static let window = Color(hex: 0x050505)
    static let chrome = Color(hex: 0x0A0A0A)
    static let surface = Color(hex: 0x121212)
    static let surfaceRaised = Color(hex: 0x1C1C1C)
    static let surfaceHover = Color(hex: 0x171717)
    static let stroke = Color.white.opacity(0.10)
    static let strokeStrong = Color.white.opacity(0.20)

    static let text = Color(hex: 0xFEFEFF)
    static let textSecondary = Color(hex: 0xA1A1A1)
    static let textTertiary = Color(hex: 0x737373)

    // Accent "glow" is now off-white fading to grey, matching darkweather's white-on-void buttons.
    static let glowViolet = Color(hex: 0xFEFEFF)
    static let glowCyan = Color(hex: 0xCFD0D4)
    static let danger = Color(hex: 0xFF6568)
    static let success = Color(hex: 0x5EE6A8)
    static let warning = Color(hex: 0xF99C00)

    static let glow = LinearGradient(colors: [glowViolet, glowCyan], startPoint: .leading, endPoint: .trailing)
    static let glowDiagonal = LinearGradient(colors: [glowViolet, glowCyan], startPoint: .topLeading, endPoint: .bottomTrailing)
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
    let symbol: String
    var help: String = ""
    var isEnabled: Bool = true
    var size: CGFloat = 28
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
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
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}
