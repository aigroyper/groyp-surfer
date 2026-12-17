import SwiftUI

/// The assistant toggle at the right end of the toolbar: an outlined button with a message icon
/// and the word Assistant. It takes the accent on hover and while the column is open. A neutral
/// mark: the column may be Grok Build, Claude Code, or a local model.
struct AskButton: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @State private var hovering = false

    private var open: Bool { store.assistantPanelOpen }
    private var lit: Bool { open || hovering }

    var body: some View {
        Button { store.toggleAssistantPanel() } label: {
            HStack(spacing: 7) {
                Icon(.messageSquare, size: 14)
                Text("Assistant")
                    .font(theme.ui(TypeScale.body, .medium))
            }
            .foregroundStyle(lit ? theme.accentInk : theme.textSecondary)
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background(theme.controlShape.fill(lit ? theme.accentInk.opacity(open ? 0.12 : 0.07) : .clear))
            .overlay(theme.controlShape.strokeBorder(lit ? theme.accentInk.opacity(0.55) : theme.strokeStrong, lineWidth: 1))
            .shadow(color: open ? theme.accentInk.opacity(0.25) : .clear, radius: 6)
            .contentShape(theme.controlShape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(open ? "Close assistant (⌥⌘G)" : "Ask the assistant (⌥⌘G)")
        .fixedSize()
        .accessibilityLabel(open ? "Close assistant" : "Assistant")
        .accessibilityAddTraits(open ? .isSelected : [])
        .animation(.easeOut(duration: 0.14), value: hovering)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: open)
    }
}

/// The side panel's toggle, just left of Assistant: a panel icon and the panel's site ("grok.com"),
/// with × while the panel is open in this window. Right-click for saved pages. Settings can hide it.
struct SidePanelButton: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject private var panel = SidePanel.shared
    @ObservedObject private var prefs = SidePanelPrefs.shared
    @State private var hovering = false

    private var open: Bool { panel.isShown(in: store) }

    var body: some View {
        Button { panel.toggle(in: store) } label: {
            HStack(spacing: 6) {
                Icon(open ? .x : .panelRight, size: 15)
                Text(prefs.siteLabel)
                    .font(theme.ui(TypeScale.body))
                    .lineLimit(1)
            }
            .foregroundStyle(open || hovering ? theme.text : theme.textSecondary)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(theme.controlShape.fill(hovering ? theme.surfaceHover : .clear))
            .contentShape(theme.controlShape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(Self.help(open: open, site: prefs.siteLabel, shortcut: prefs.enabled ? prefs.hotKey.label : nil))
        .fixedSize()
        .accessibilityLabel(open ? "Close side panel, \(prefs.siteLabel)" : "Side panel, \(prefs.siteLabel)")
        .animation(.easeOut(duration: 0.12), value: hovering)
        .contextMenu { menu }
    }

    static func help(open: Bool, site: String, shortcut: String?) -> String {
        let key = shortcut.map { " (\($0))" } ?? ""
        return open ? "Close the side panel\(key)" : "Open \(site) in the side panel\(key). Right-click for saved pages."
    }

    /// Saved pages, and what the removed header used to hold.
    @ViewBuilder private var menu: some View {
        let saved = prefs.siteBots
        ForEach(saved) { bot in
            Button(bot.name) {
                if !open { panel.show(in: store) }
                panel.open(bot.url)
            }
        }
        if !saved.isEmpty { Divider() }
        Button("Save This Page") { panel.saveCurrent() }
            .disabled(panel.pageURL == nil || prefs.isSaved(panel.pageURL) || !prefs.isOnSite(panel.pageURL))
        Button("Go to \(prefs.siteLabel)") {
            if !open { panel.show(in: store) }
            panel.goHome()
        }
        Button("Add Page Link to Side Panel") {
            if !open { panel.show(in: store) }
            panel.add(.link, from: store)
        }
        .disabled(store.selectedTab?.url == nil)
        Divider()
        Button("Open Side Panel Page in a Tab") { panel.openInTab() }
            .disabled(panel.pageURL == nil)
        Button("Side Panel Settings…") { store.showSettings(.assistant) }
    }
}
