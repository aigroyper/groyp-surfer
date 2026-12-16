import SwiftUI
import AppKit

/// Native assistant column, laid out like a browser sidecar: a header with thread controls,
/// the thread (or the history list), and a composer pinned to the bottom.
///
/// The pieces live in their own files: `PanelBackendPicker` (choosing a backend),
/// `PanelTranscriptView` (the conversation), `PanelComposer` (the message box),
/// `ComposerField` (the AppKit text view behind it) and `PanelStyles` (shared controls).
struct AssistantPanel: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    @ObservedObject private var panel: AssistantSession

    /// True while Settings covers the page. The column steps aside so Settings gets the full width.
    var hidden = false
    /// The history list replaces the thread while this is on.
    @State private var showingHistory = false
    /// Commands and files replace the thread while this is on (PanelActivityView).
    @State private var showingActivity = false

    /// The width the column has to live in. A window narrower than the saved width plus its gaps
    /// shrinks the card to fit instead of pushing it past the frame's edge.
    var available: CGFloat = .infinity

    init(store: TabStore, tab: BrowserTab, hidden: Bool = false, available: CGFloat = .infinity) {
        self.store = store
        self.tab = tab
        self.hidden = hidden
        self.available = available
        self.panel = store.assistant
    }

    private var open: Bool { store.assistantPanelOpen && !hidden }
    private var connected: Bool { !panel.connectedName.isEmpty }

    /// Gap between the card and the page, the toolbar and the frame's edge. Matches the
    /// window bezel around the frame, so the column reads as its own floating card.
    static let inset: CGFloat = Theme.frameInset
    /// How far the resize grab area reaches into the card past the gap.
    private static let grabOverlap: CGFloat = 6

    /// The space the column takes: the card plus its gaps. BrowserWindowView uses this to
    /// decide whether to dock or float.
    static func outerWidth(_ settings: BrowserSettings) -> CGFloat {
        CGFloat(settings.assistantPanelWidth) + inset * 2
    }

    private var cardWidth: CGFloat {
        max(0, min(CGFloat(store.settings.assistantPanelWidth), available - Self.inset * 2))
    }
    private var outerWidth: CGFloat { cardWidth + Self.inset * 2 }

    /// The pointer is over the resize edge, or a drag on it is running. Shows the grip.
    @State private var edgeHovered = false
    @State private var edgeDragging = false

    var body: some View {
        // Laid out at full size, then clipped. Only the visible width animates,
        // so the column slides in from the right instead of squashing its content.
        card
            .padding(Self.inset)
            .frame(width: outerWidth, alignment: .top)
            .fixedSize(horizontal: true, vertical: false)
            .frame(width: open ? outerWidth : 0, alignment: .trailing)
            .clipped()
            .overlay(alignment: .leading) { if open { resizeHandle } }
            // The column is laid out at full width and only clipped when closed. On macOS that
            // overflow still receives clicks, so the invisible column would cover the page.
            .allowsHitTesting(open)
            .animation(.easeOut(duration: 0.18), value: open)
            .onChange(of: open, initial: true) { _, isOpen in panel.setPanelWatch(isOpen) }
            .onDisappear { if !open { panel.setPanelWatch(false) } }
            // A question placed from the address bar or a menu lands back on the thread.
            .onChange(of: panel.composerFocusToken) { _, _ in showingHistory = false; showingActivity = false }
    }

    /// The column as a rounded card, following the theme's corner radius.
    private var card: some View {
        column
            // Pinned to the card's width, so no row inside can push the card past its edge.
            .frame(width: cardWidth)
            .clipShape(theme.panelShape)
            .overlay(theme.panelShape.strokeBorder(edgeDragging ? theme.strokeStrong : theme.stroke)
                .allowsHitTesting(false))
    }

    /// The whole gap left of the card plus a few points of the card's edge. Dragging it resizes the
    /// column (the width is saved); double-clicking puts the default width back. AppKit handles the
    /// events, so the cursor holds for the whole drag and the first click works in a background window.
    private var resizeHandle: some View {
        DividerHandle(
            onHover: { edgeHovered = $0 },
            onDrag: { delta in
                edgeDragging = true
                let range = BrowserSettings.assistantPanelWidths
                let next = store.settings.assistantPanelWidth - Double(delta)
                store.settings.assistantPanelWidth = min(max(next, range.lowerBound), range.upperBound)
            },
            onEnd: { edgeDragging = false },
            onDoubleClick: { store.settings.assistantPanelWidth = BrowserSettings.defaultAssistantPanelWidth }
        )
        .frame(width: Self.inset + Self.grabOverlap)
        .padding(.vertical, Self.inset)
        .overlay(alignment: .leading) {
            // A short grip centered in the gap, shown while the edge is hovered or dragged.
            Capsule()
                .fill(edgeDragging ? theme.accentInk : theme.textSecondary.opacity(0.55))
                .frame(width: 4, height: 36)
                .offset(x: (Self.inset - 4) / 2)
                .opacity(edgeHovered || edgeDragging ? 1 : 0)
                .animation(.easeOut(duration: 0.12), value: edgeHovered || edgeDragging)
                .allowsHitTesting(false)
        }
        .accessibilityElement()
        .accessibilityLabel("Assistant column edge")
        .accessibilityHint("Drag to resize the assistant column. Double-click for the default width.")
    }

    private var column: some View {
        VStack(spacing: 0) {
            header
            if !showingHistory {
                PanelTaskList(store: store)
                PanelWatchList(store: store)
            }
            if !connected {
                PanelBackendPicker(panel: panel, settings: store.settings)
            } else if showingHistory {
                PanelHistoryView(settings: store.settings, panel: panel) { showingHistory = false }
            } else {
                if showingActivity {
                    PanelActivityView(panel: panel)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    conversation
                }
                PanelComposer(store: store, settings: store.settings, panel: panel, tab: tab, open: open)
                    .padding(.horizontal, theme.space.l)
                    .padding(.bottom, theme.space.l)
                    .padding(.top, theme.space.s)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(theme.chrome)
        .onChange(of: showingHistory) { _, _ in panel.openMenu = nil }
        .onChange(of: open) { _, isOpen in if !isOpen { panel.openMenu = nil } }
    }

    // MARK: Header

    /// Comet keeps the top of the column bare: threads (⋯) on the right, and here a new-thread
    /// button once there is a thread to leave. The toolbar's Assistant button closes the column.
    private var header: some View {
        HStack(spacing: theme.space.xs) {
            if showingActivity && !showingHistory {
                Button { showingActivity = false } label: {
                    HStack(spacing: 6) {
                        Icon(.chevronLeft, size: 16)
                        Text("Commands and files")
                            .font(theme.ui(TypeScale.callout, .medium))
                    }
                    .foregroundStyle(theme.textSecondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Back to thread")
            }
            if showingHistory {
                Button { showingHistory = false } label: {
                    HStack(spacing: 6) {
                        Icon(.chevronLeft, size: 16)
                        Text("Threads")
                            .font(theme.ui(TypeScale.callout, .medium))
                    }
                    .foregroundStyle(theme.textSecondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Back to thread")
            }
            Spacer(minLength: theme.space.s)
            if connected {
                if !showingHistory {
                    PanelActivityButton(panel: panel, active: showingActivity) { showingActivity.toggle() }
                }
                ChromeButton(symbol: .maximize, help: "Open the assistant in a tab", size: 36) {
                    store.openAssistantPage()
                }
                if !panel.transcript.items.isEmpty || showingHistory {
                    ChromeButton(symbol: .squarePen, help: "New thread", size: 36) {
                        showingHistory = false
                        showingActivity = false
                        store.newAssistantThread()
                    }
                }
                PanelSessionsButton(settings: store.settings, panel: panel,
                                    showAll: { showingHistory = true },
                                    copyThread: hasReplies ? { copyThread() } : nil)
            }
        }
        .padding(.leading, theme.space.l)
        .padding(.trailing, theme.space.m)
        .padding(.top, theme.space.s)
        .frame(height: 56)
    }

    private var hasReplies: Bool {
        panel.transcript.turns().contains { !$0.responseText.isEmpty }
    }

    private func copyThread() {
        let text = panel.transcript.turns().compactMap { turn -> String? in
            let answer = turn.responseText
            guard let question = turn.user?.text, !answer.isEmpty else { return nil }
            return "## \(question)\n\n\(answer)"
        }.joined(separator: "\n\n---\n\n")
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: Thread

    /// A new thread is an empty column, as in Comet: the composer and the tab line say what to do.
    private var conversation: some View {
        Group {
            if panel.transcript.items.isEmpty {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { panel.openMenu = nil }
            } else {
                PanelTranscriptView(store: store, panel: panel)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Saved threads, newest first. Replaces the thread until one is opened (⋯ ▸ View all).
private struct PanelHistoryView: View {
    @Environment(\.theme) private var theme
    @ObservedObject var settings: BrowserSettings
    @ObservedObject var panel: AssistantSession
    let close: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                if settings.assistantChats.isEmpty {
                    Text("Threads you have with the assistant show up here.")
                        .font(theme.ui(TypeScale.body))
                        .foregroundStyle(theme.textTertiary)
                        .padding(.horizontal, 12)
                        .padding(.top, theme.space.s)
                }
                ForEach(settings.assistantChats) { chat in
                    PanelChatRow(chat: chat) {
                        panel.openChat(chat.id)
                        close()
                    }
                    .contextMenu {
                        Button("Open") { panel.openChat(chat.id); close() }
                        Button("Remove from History") { settings.forgetChat(chat.id) }
                    }
                }
            }
            .padding(.horizontal, theme.space.s)
            .padding(.vertical, theme.space.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// An uppercase label, a hairline to the edge, and an optional two-digit count — the start page's section voice.
struct PanelSectionRule: View {
    @Environment(\.theme) private var theme
    let title: String
    var count: Int?

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .spaceLabel(9.5, tracking: 2.2)
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
                .fixedSize()
            Rectangle().fill(theme.stroke).frame(height: 1)
            if let count {
                Text(String(format: "%02d", count))
                    .font(theme.dataMono(9.5))
                    .foregroundStyle(theme.textTertiary)
            }
        }
    }
}

/// A saved thread: its title, then which assistant and when.
private struct PanelChatRow: View {
    @Environment(\.theme) private var theme
    let chat: AssistantChat
    let action: () -> Void
    @State private var hovering = false

    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f
    }()

    private var backendName: String {
        PanelBackendPicker.backends.first { $0.id == chat.backend }?.name ?? chat.backend
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                Text(chat.title)
                    .font(theme.ui(TypeScale.callout))
                    .foregroundStyle(theme.text)
                    .lineLimit(1)
                Text("\(backendName) · \(Self.relative.localizedString(for: chat.updated, relativeTo: Date()))")
                    .font(theme.ui(TypeScale.footnote))
                    .foregroundStyle(theme.textTertiary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.cardShape.fill(hovering ? theme.surfaceHover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Open this thread")
    }
}

/// The header's terminal button: commands and files this task made. A dot while a command runs.
struct PanelActivityButton: View {
    @Environment(\.theme) private var theme
    @ObservedObject var panel: AssistantSession
    let active: Bool
    let action: () -> Void

    var body: some View {
        ChromeButton(symbol: .terminal, help: help, size: 36, action: action)
            .overlay(alignment: .topTrailing) {
                if !panel.activity.isEmpty {
                    Text("\(panel.activity.count)")
                        .font(theme.dataMono(8.5))
                        .foregroundStyle(theme.window)
                        .padding(.horizontal, 3)
                        .frame(minWidth: 13, minHeight: 13)
                        .background(Rectangle().fill(panel.runningCommands > 0 ? theme.warning : theme.text))
                        .offset(x: -3, y: 4)
                        .allowsHitTesting(false)
                }
            }
            .background(active ? theme.controlShape.fill(theme.surfaceHover) : nil)
    }

    private var help: String {
        let running = panel.runningCommands
        if running > 0 { return "Commands and files · \(running) running" }
        return panel.activity.isEmpty ? "Commands and files" : "Commands and files · \(panel.activity.count)"
    }
}
