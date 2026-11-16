import SwiftUI

/// The assistant toggle at the top right of the window, in the tab strip. It shows
/// "message-square-more" and the word Ask. A neutral mark: the column may be Grok Build,
/// Claude Code, or a local model.
struct AskButton: View {
    @ObservedObject var store: TabStore
    @State private var hovering = false

    private var open: Bool { store.settings.assistantPanelOpen }

    var body: some View {
        HStack(spacing: 5) {
            Icon(.messageSquareMore, size: 14)
            Text("Ask")
                .spaceLabel(10.5, tracking: 1.1, weight: .semibold)
        }
        .foregroundStyle(open || hovering ? Theme.text : Theme.textSecondary)
        .padding(.horizontal, 9)
        .frame(height: 26)
        .background(Theme.controlShape.fill(open ? Theme.surface : .clear))
        .overlay(Theme.controlShape.strokeBorder(hovering ? Theme.strokeStrong : .clear))
        .overlay(alignment: .bottom) {
            if open { Rectangle().fill(Theme.glow).frame(width: 14, height: 2) }
        }
        // The strip sits in the title bar. An AppKit control takes the click there; a SwiftUI
        // button loses its first click to the window drag.
        .background {
            TitlebarButton(help: open ? "Collapse assistant (⌥⌘G)" : "Ask the assistant (⌥⌘G)",
                           onHover: { hovering = $0 }) { store.toggleAssistantPanel() }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Ask")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { store.toggleAssistantPanel() }
    }
}
