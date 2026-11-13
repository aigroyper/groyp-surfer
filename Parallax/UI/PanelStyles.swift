import SwiftUI

/// Small rounded button used in the assistant column ("Connect", "Check", "Retry").
/// Icon buttons in the column use `ChromeButton(round: true)`.
struct PanelPillStyle: ButtonStyle {
    var filled: Bool

    func makeBody(configuration: Configuration) -> some View {
        PanelPillBody(configuration: configuration, filled: filled)
    }

    private struct PanelPillBody: View {
        let configuration: ButtonStyleConfiguration
        let filled: Bool
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .spaceLabel(10, tracking: 1.6)
                .foregroundStyle(filled && isEnabled ? Theme.window : (isEnabled ? Theme.text : Theme.textTertiary))
                .padding(.horizontal, Theme.Space.m)
                .frame(height: 28)
                .background(
                    Rectangle()
                        .fill(filled && isEnabled ? Theme.text : Color.clear)
                )
                .overlay(Rectangle().strokeBorder(filled && isEnabled ? Color.clear : Theme.strokeStrong))
                .opacity(configuration.isPressed ? 0.75 : 1)
        }
    }
}

/// The tiny × buttons inside the share chip.
struct PanelChipButton: View {
    let symbol: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}
