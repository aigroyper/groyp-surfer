import SwiftUI

// Settings ▸ Appearance's simple choices: the handful of look settings most people want, each a row
// of small picture cards. They write the same values as the first-run questions (`LookPresets.swift`)
// and apply live. The theme gallery and editor sit under them for anyone who wants more.

/// What the simple choices offer and do, kept apart from the views so it can be tested.
enum LookChoices {
    /// Light, Dark, then Auto (follow macOS), as the cards are laid out.
    static let modes: [AppAppearance] = [.light, .dark, .system]

    static func label(_ mode: AppAppearance) -> String { mode == .system ? "Auto" : mode.label }

    /// Shows the first-run questions again. The first-run screen watches this flag.
    @MainActor static func runSetupAgain(_ settings: BrowserSettings) { settings.finishedFirstRun = false }
}

struct LookChoicesSection: View {
    @Environment(\.theme) private var theme
    @ObservedObject var settings: BrowserSettings
    let themes: ThemeManager

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            group("Mode") {
                ForEach(LookChoices.modes) { mode in
                    LookChoiceCard(title: LookChoices.label(mode), isSelected: settings.appearance == mode) {
                        settings.appearance = mode
                    } preview: {
                        ModePreview(mode: mode)
                    }
                }
            }
            group("Tabs") {
                ForEach(TabPlacement.allCases) { placement in
                    LookChoiceCard(title: placement.label, isSelected: settings.tabPlacement == placement,
                                   help: placement.detail) {
                        settings.tabPlacement = placement
                    } preview: {
                        TabPlacementPreview(placement: placement)
                    }
                }
            }
            group("Corners") {
                ForEach(CornerStyle.allCases) { style in
                    // A radius set in the theme editor that isn't a preset selects none of them.
                    LookChoiceCard(title: style.label, isSelected: themes.cornerStyle == style) {
                        themes.setCornerStyle(style)
                    } preview: {
                        CornerPreview(style: style)
                    }
                }
            }
            group("Title font") {
                ForEach(TitleFontPreset.allCases) { preset in
                    LookChoiceCard(title: preset.label, isSelected: themes.titleFont == preset) {
                        themes.setTitleFont(preset)
                    } preview: {
                        FontPreview(font: preset.font, size: 28)
                    }
                }
            }
            group("Body font") {
                ForEach(BodyFontPreset.allCases) { preset in
                    LookChoiceCard(title: preset.label, isSelected: themes.bodyFont == preset) {
                        themes.setBodyFont(preset)
                    } preview: {
                        FontPreview(font: preset.font, size: 24)
                    }
                }
            }
            RunSetupAgainButton { LookChoices.runSetupAgain(settings) }
        }
        .padding(.bottom, 4)
    }

    private func group<Content: View>(_ title: String, @ViewBuilder _ cards: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsSectionHeader(title: title)
            HStack(spacing: 12) { cards() }
        }
    }
}

/// One choice: a small picture over its name. The picked one has an accent outline and a soft glow.
struct LookChoiceCard<Preview: View>: View {
    @Environment(\.theme) private var theme
    let title: String
    let isSelected: Bool
    var help: String? = nil
    let action: () -> Void
    @ViewBuilder var preview: Preview
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                preview
                    .frame(width: 132, height: 76)
                    .background(theme.surface)
                    .clipShape(theme.cardShape)
                    .overlay(theme.cardShape.strokeBorder(outline, lineWidth: isSelected ? 1.5 : 1))
                    .shadow(color: isSelected ? theme.accentInk.opacity(0.32) : .clear, radius: 10)
                Text(title)
                    .font(theme.ui(TypeScale.body, isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected || hovering ? theme.text : theme.textSecondary)
                    .padding(.leading, 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressDownStyle())
        .onHover { hovering = $0 }
        .help(help ?? "")
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .animation(.easeOut(duration: 0.12), value: hovering)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: isSelected)
    }

    private var outline: Color {
        if isSelected { return theme.accentInk }
        return hovering ? theme.strokeStrong : theme.stroke
    }
}

/// Presses in a touch, springs back.
private struct PressDownStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: configuration.isPressed)
    }
}

/// "Run setup again": quiet text until hovered.
private struct RunSetupAgainButton: View {
    @Environment(\.theme) private var theme
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Icon(.refreshCcwDot, size: 14)
                Text("Run setup again").font(theme.ui(TypeScale.body))
            }
            .foregroundStyle(hovering ? theme.text : theme.textSecondary)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(theme.controlShape.fill(hovering ? theme.surfaceRaised : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .padding(.leading, -10)
        .help("Answer the welcome questions again: tabs, corners and fonts.")
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

// MARK: - Pictures

/// A tiny window in light, dark, or half of each for Auto. Fixed colors, so each card shows its mode
/// whatever mode the window is in.
private struct ModePreview: View {
    let mode: AppAppearance

    var body: some View {
        switch mode {
        case .light: MiniWindow(dark: false)
        case .dark: MiniWindow(dark: true)
        case .system:
            ZStack {
                MiniWindow(dark: false)
                MiniWindow(dark: true)
                    .mask(HStack(spacing: 0) { Color.clear; Color.black })
            }
        }
    }

    private struct MiniWindow: View {
        @Environment(\.theme) private var theme
        let dark: Bool

        var body: some View {
            let bg = Color(hex: dark ? 0x000000 : 0xF7F7F5)
            let ink = Color(hex: dark ? 0xFFFFFF : 0x000000)
            let accent = Color(hex: dark ? 0xB5A5FF : 0x5B47C9)
            let r = theme.radius.control * 0.6
            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: r, style: .continuous)
                    .fill(ink.opacity(0.08))
                    .overlay(RoundedRectangle(cornerRadius: r, style: .continuous).strokeBorder(ink.opacity(0.12)))
                    .frame(height: 11)
                RoundedRectangle(cornerRadius: 1).fill(ink.opacity(0.55)).frame(width: 52, height: 4)
                RoundedRectangle(cornerRadius: 1).fill(ink.opacity(0.22)).frame(width: 76, height: 3)
                RoundedRectangle(cornerRadius: 1).fill(ink.opacity(0.22)).frame(width: 64, height: 3)
                Spacer(minLength: 0)
                RoundedRectangle(cornerRadius: r, style: .continuous).fill(accent).frame(width: 22, height: 7)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(bg)
        }
    }
}

/// A wireframe of the window with tabs across the top or down a rail on the left.
private struct TabPlacementPreview: View {
    @Environment(\.theme) private var theme
    let placement: TabPlacement

    var body: some View {
        let r = theme.radius.control * 0.5
        let line = theme.text.opacity(0.14)
        let picked = theme.text.opacity(0.32)
        let field = RoundedRectangle(cornerRadius: r, style: .continuous)
        Group {
            switch placement {
            case .top:
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 3) {
                        tab(picked, r).overlay(alignment: .bottom) { accentBar.frame(height: 1.5) }
                        tab(line, r)
                        tab(line, r)
                        Spacer(minLength: 0)
                    }
                    field.fill(line).frame(height: 7)
                    content(r)
                }
            case .side:
                HStack(alignment: .top, spacing: 6) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(0..<4, id: \.self) { i in
                            RoundedRectangle(cornerRadius: r, style: .continuous)
                                .fill(i == 0 ? picked : line)
                                .frame(width: 30, height: 7)
                                .overlay(alignment: .leading) { if i == 0 { accentBar.frame(width: 1.5) } }
                        }
                        Spacer(minLength: 0)
                    }
                    VStack(spacing: 5) {
                        field.fill(line).frame(height: 7)
                        content(r)
                    }
                }
            }
        }
        .padding(10)
    }

    private var accentBar: some View { Rectangle().fill(theme.glow) }

    private func tab(_ fill: Color, _ r: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: r, style: .continuous).fill(fill).frame(width: 26, height: 7)
    }

    private func content(_ r: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: r, style: .continuous)
            .fill(theme.text.opacity(0.04))
            .overlay(RoundedRectangle(cornerRadius: r, style: .continuous).strokeBorder(theme.text.opacity(0.08)))
    }
}

/// The corner of a window and a button drawn at the preset's radii, enlarged so the curve reads.
private struct CornerPreview: View {
    @Environment(\.theme) private var theme
    let style: CornerStyle

    var body: some View {
        let radius = CGFloat(style.radius) * 2
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(theme.text.opacity(0.04))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(theme.text.opacity(0.5), lineWidth: 1.5))
                .frame(width: 140, height: 90)
                .offset(x: 26, y: 20)
            // A real 28pt button's corner, scaled to this 14pt one, so Round never reads as a pill.
            RoundedRectangle(cornerRadius: CGFloat(style.radius) * 0.6 * 0.5, style: .continuous)
                .fill(theme.glowDiagonal)
                .frame(width: 40, height: 14)
                .offset(x: 40, y: 48)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
    }
}

/// "Aa" in a font.
private struct FontPreview: View {
    @Environment(\.theme) private var theme
    let font: FontChoice
    let size: CGFloat

    var body: some View {
        Text(verbatim: "Aa")
            .font(theme.font(font, size))
            .foregroundStyle(theme.text)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
