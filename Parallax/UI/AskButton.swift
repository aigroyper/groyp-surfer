import SwiftUI

/// The assistant toggle at the right end of the toolbar: a message icon and the word Assistant,
/// which turns into × Assistant while the column is open. A neutral mark: the column may be
/// Grok Build, Claude Code, or a local model.
struct AskButton: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @State private var hovering = false

    private var open: Bool { store.assistantPanelOpen }

    var body: some View {
        Button { store.toggleAssistantPanel() } label: {
            HStack(spacing: 6) {
                Icon(open ? .x : .messageSquareMore, size: 15)
                Text("Assistant")
                    .font(theme.ui(TypeScale.body, .semibold))
            }
            .foregroundStyle(open || hovering ? theme.text : theme.textSecondary)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(theme.controlShape.fill(hovering ? theme.surfaceHover : .clear))
            .contentShape(theme.controlShape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(open ? "Close assistant (⌥⌘G)" : "Ask the assistant (⌥⌘G)")
        .fixedSize()
        .accessibilityLabel(open ? "Close assistant" : "Assistant")
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// The Grok column's toggle, just left of Assistant: Grok's mark and "Grok", which turns into
/// × Grok while the column is open in this window. Right-click for saved bots and chats.
struct GrokButton: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject private var grok = GrokOverlay.shared
    @ObservedObject private var prefs = GrokOverlayPrefs.shared
    @State private var hovering = false

    private var open: Bool { grok.isShown(in: store) }

    var body: some View {
        Button { grok.toggle(in: store) } label: {
            HStack(spacing: 6) {
                if open {
                    Icon(.x, size: 15)
                } else {
                    Image("GrokMark").resizable().renderingMode(.template).scaledToFit().frame(width: 14, height: 14)
                }
                Text("Grok")
                    .font(theme.ui(TypeScale.body, .semibold))
            }
            .foregroundStyle(open || hovering ? theme.text : theme.textSecondary)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(theme.controlShape.fill(hovering ? theme.surfaceHover : .clear))
            .contentShape(theme.controlShape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(open ? "Close Grok (\(prefs.hotKey.label))" : "Open Grok (\(prefs.hotKey.label)). Right-click for saved bots.")
        .fixedSize()
        .accessibilityLabel(open ? "Close Grok" : "Grok")
        .animation(.easeOut(duration: 0.12), value: hovering)
        .contextMenu { menu }
    }

    /// Saved bots and chats, and what the removed header used to hold.
    @ViewBuilder private var menu: some View {
        ForEach(prefs.bots) { bot in
            Button(bot.name) {
                if !open { grok.show(in: store) }
                grok.open(bot.url)
            }
        }
        if !prefs.bots.isEmpty { Divider() }
        Button("Save This Chat") { grok.saveCurrent() }
            .disabled(grok.pageURL == nil || prefs.isSaved(grok.pageURL))
        Button("New Chat") {
            if !open { grok.show(in: store) }
            grok.newChat()
        }
        Button("Add Page Link to Chat") {
            if !open { grok.show(in: store) }
            grok.add(.link, from: store)
        }
        .disabled(store.selectedTab?.url == nil)
        Divider()
        Button("Open Grok in a Tab") { grok.openInTab() }
            .disabled(grok.pageURL == nil)
        Button("Grok Settings…") { store.showSettings(.general) }
    }
}
