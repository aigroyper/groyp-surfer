import SwiftUI

/// The assistant toggle at the right end of the toolbar: a message icon and the word Assistant,
/// which turns into × Assistant while the column is open. A neutral mark: the column may be
/// Grok Build, Claude Code, or a local model.
struct AskButton: View {
    @ObservedObject var store: TabStore
    @State private var hovering = false

    private var open: Bool { store.settings.assistantPanelOpen }

    var body: some View {
        Button { store.toggleAssistantPanel() } label: {
            HStack(spacing: 6) {
                Icon(open ? .x : .messageSquareMore, size: 15)
                Text("Assistant")
                    .font(.ui(TypeScale.body, .semibold))
            }
            .foregroundStyle(open || hovering ? Theme.text : Theme.textSecondary)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Theme.controlShape.fill(hovering ? Theme.surfaceHover : .clear))
            .contentShape(Theme.controlShape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(open ? "Close assistant (⌥⌘G)" : "Ask the assistant (⌥⌘G)")
        .fixedSize()
        .accessibilityLabel(open ? "Close assistant" : "Assistant")
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}
