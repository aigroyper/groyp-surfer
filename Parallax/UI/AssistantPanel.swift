import SwiftUI
import AppKit

/// Native assistant column, laid out like a browser sidecar: a header with thread controls,
/// the thread (or the history list), and a composer pinned to the bottom.
///
/// The pieces live in their own files: `PanelBackendPicker` (choosing a backend),
/// `PanelTranscriptView` (the conversation), `PanelComposer` (the message box),
/// `ComposerField` (the AppKit text view behind it) and `PanelStyles` (shared controls).
struct AssistantPanel: View {
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    @ObservedObject private var panel: AssistantSession

    /// True while Settings covers the page. The column steps aside so Settings gets the full width.
    var hidden = false
    /// The width when the drag on the left edge started.
    @State private var dragStartWidth: Double?
    /// The history list replaces the thread while this is on.
    @State private var showingHistory = false

    init(store: TabStore, tab: BrowserTab, hidden: Bool = false) {
        self.store = store
        self.tab = tab
        self.hidden = hidden
        self.panel = store.assistant
    }

    private var open: Bool { store.settings.assistantPanelOpen && !hidden }
    private var connected: Bool { !panel.connectedName.isEmpty }

    /// The card plus its 12pt gutters. BrowserWindowView uses this to decide whether to dock or float.
    static func outerWidth(_ settings: BrowserSettings) -> CGFloat {
        CGFloat(settings.assistantPanelWidth) + 24
    }

    private var cardWidth: CGFloat { CGFloat(store.settings.assistantPanelWidth) }

    var body: some View {
        // Laid out at full size, then clipped. Only the window width animates,
        // so the card slides in from the right instead of squashing its content.
        HStack(spacing: 0) {
            resizeHandle
            column
                .frame(width: cardWidth, alignment: .top)
                .padding(.top, 10)
                .padding(.bottom, Theme.Space.m)
                .padding(.trailing, Theme.Space.m)
        }
        .frame(width: cardWidth + 24, alignment: .trailing)
        .fixedSize(horizontal: true, vertical: false)
        .frame(width: open ? cardWidth + 24 : 0, alignment: .trailing)
        .clipped()
        // The card is laid out at full width and only clipped when closed. On macOS that
        // overflow still receives clicks, so the invisible column covers the right side of
        // the page (the America First tile sits there).
        .allowsHitTesting(open)
        .animation(.easeOut(duration: 0.18), value: open)
        .onChange(of: open, initial: true) { _, isOpen in panel.setPanelWatch(isOpen) }
        .onDisappear { if !open { panel.setPanelWatch(false) } }
        // A question placed from the address bar or a menu lands back on the thread.
        .onChange(of: panel.composerFocusToken) { _, _ in showingHistory = false }
    }

    /// The 12pt gutter left of the card. Dragging it resizes the column; the width is saved.
    private var resizeHandle: some View {
        Color.clear
            .frame(width: Theme.Space.m)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let start = dragStartWidth ?? store.settings.assistantPanelWidth
                        dragStartWidth = start
                        let range = BrowserSettings.assistantPanelWidths
                        let next = start - Double(value.translation.width)
                        store.settings.assistantPanelWidth = min(max(next, range.lowerBound), range.upperBound)
                    }
                    .onEnded { _ in dragStartWidth = nil }
            )
            .accessibilityHidden(true)
    }

    private var column: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.stroke).frame(height: 1)
            if !connected {
                PanelBackendPicker(panel: panel, settings: store.settings)
            } else if showingHistory {
                PanelHistoryView(settings: store.settings, panel: panel) { showingHistory = false }
            } else {
                conversation
                PanelComposer(store: store, settings: store.settings, panel: panel, tab: tab)
                    .padding(.horizontal, Theme.Space.m)
                    .padding(.bottom, Theme.Space.m)
                    .padding(.top, Theme.Space.xs)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous).strokeBorder(Theme.stroke))
    }

    // MARK: Header

    /// Status and name on the left; new thread, history, more and close on the right.
    private var header: some View {
        HStack(spacing: 2) {
            HStack(spacing: 7) {
                Circle()
                    .fill(connected ? Theme.success : Theme.textTertiary)
                    .frame(width: 5, height: 5)
                    .shadow(color: connected ? Theme.success : .clear, radius: 3)
                    .accessibilityHidden(true)
                Text(showingHistory ? "History" : (connected ? panel.connectedName : "Assistant"))
                    .spaceLabel(10.5, tracking: 2.2)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                if panel.busy && !showingHistory {
                    Text("Working")
                        .spaceLabel(9, tracking: 1.6, weight: .medium)
                        .foregroundStyle(Theme.textTertiary)
                        .transition(.opacity)
                }
            }
            .padding(.leading, Theme.Space.xs)
            Spacer(minLength: Theme.Space.s)
            if connected {
                ChromeButton(symbol: "plus", help: "New thread", size: 26) {
                    showingHistory = false
                    panel.newChat()
                }
                ChromeButton(symbol: "clock.arrow.circlepath",
                             help: showingHistory ? "Back to thread" : "History",
                             size: 26) {
                    showingHistory.toggle()
                }
                .overlay(alignment: .bottom) {
                    if showingHistory {
                        Rectangle().fill(Theme.glow).frame(width: 12, height: 2)
                    }
                }
                moreMenu
            }
            ChromeButton(symbol: "xmark", help: "Close assistant (⌥⌘G)", size: 26) { store.setAssistantPanelOpen(false) }
        }
        .padding(.leading, Theme.Space.m)
        .padding(.trailing, Theme.Space.s)
        .frame(height: 42)
        .animation(.easeOut(duration: 0.15), value: panel.busy)
    }

    private var moreMenu: some View {
        Menu {
            Button("Copy Thread") { copyThread() }
                .disabled(panel.transcript.turns().allSatisfy { $0.responseText.isEmpty })
            Divider()
            Menu("Switch Assistant") {
                ForEach(PanelBackendPicker.backends, id: \.id) { backend in
                    Button {
                        showingHistory = false
                        panel.connect(backend.id)
                    } label: {
                        if backend.id == store.settings.assistantBackend {
                            Label(backend.name, systemImage: "checkmark")
                        } else {
                            Text(backend.name)
                        }
                    }
                }
            }
            Button("Assistant Settings…") { store.showSettings(.general) }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
        .accessibilityLabel("More")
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

    private var conversation: some View {
        Group {
            if panel.transcript.items.isEmpty {
                PanelEmptyState(store: store, panel: panel, tab: tab) { showingHistory = true }
            } else {
                PanelTranscriptView(store: store, panel: panel)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A new thread: a greeting, the page in view, prompts for it, and the latest threads.
private struct PanelEmptyState: View {
    let store: TabStore
    @ObservedObject var panel: AssistantSession
    @ObservedObject var tab: BrowserTab
    let showHistory: () -> Void

    private var onPage: Bool { !tab.isStartPage && tab.displayURL?.host() != nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                greeting
                if onPage {
                    pageCard
                        .padding(.top, Theme.Space.l)
                }
                if panel.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    PanelSectionRule(title: onPage ? "Ask about this page" : "Try asking")
                        .padding(.top, Theme.Space.xl)
                    VStack(spacing: 0) {
                        ForEach(suggestions, id: \.title) { item in
                            PanelSuggestionRow(symbol: item.symbol, title: item.title) { send(item.title) }
                        }
                    }
                    .padding(.top, Theme.Space.s)
                    .disabled(panel.busy)
                }
                let recent = Array(store.settings.assistantChats.prefix(3))
                if !recent.isEmpty {
                    PanelSectionRule(title: "Recent", count: store.settings.assistantChats.count)
                        .padding(.top, Theme.Space.xl)
                    VStack(spacing: 0) {
                        ForEach(recent) { chat in
                            PanelChatRow(chat: chat) { panel.openChat(chat.id) }
                        }
                    }
                    .padding(.top, Theme.Space.s)
                    if store.settings.assistantChats.count > recent.count {
                        Button("View all", action: showHistory)
                            .buttonStyle(.plain)
                            .spaceLabel(9.5, tracking: 1.6)
                            .foregroundStyle(Theme.textSecondary)
                            .padding(.top, Theme.Space.s)
                    }
                }
            }
            .padding(.horizontal, Theme.Space.l)
            .padding(.vertical, Theme.Space.l)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.bottom)
    }

    private var greeting: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text(onPage ? "How can I help?" : "Ask anything")
                .font(.display(20))
                .textCase(.uppercase)
                .tracking(3)
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(onPage ? "Questions · Summaries · Actions on this tab" : "Search · Explain · Browse for you")
                .spaceLabel(9.5, tracking: 1.8, weight: .medium)
                .foregroundStyle(Theme.textTertiary)
        }
    }

    /// The tab in view, with the same favicon and host the tab strip shows.
    private var pageCard: some View {
        HStack(spacing: 10) {
            Group {
                if let icon = tab.favicon {
                    Image(nsImage: icon).resizable().interpolation(.high).scaledToFit()
                } else {
                    Image(systemName: "globe").font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .frame(width: 16, height: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(tab.displayTitle)
                    .font(.ui(TypeScale.body, .medium))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text(tab.displayURL?.host() ?? "")
                    .font(.dataMono(TypeScale.caption))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if panel.isSharing(tab) {
                Text("Shared")
                    .spaceLabel(9, tracking: 1.4)
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .overlay(Rectangle().strokeBorder(Theme.strokeStrong))
            }
        }
        .padding(.horizontal, Theme.Space.m)
        .padding(.vertical, 10)
        .background(Rectangle().fill(Theme.card))
        .overlay(Rectangle().strokeBorder(Theme.cardStroke))
        .accessibilityElement(children: .combine)
    }

    private var suggestions: [(symbol: String, title: String)] {
        if onPage {
            return [
                ("text.alignleft", "Summarize this page"),
                ("list.bullet", "List the key takeaways"),
                ("lightbulb", "Explain this page simply"),
                ("questionmark.bubble", "What should I ask about this?"),
            ]
        }
        return [
            ("sparkle", "What can you do?"),
            ("magnifyingglass", "Find something on the web for me"),
            ("lightbulb", "Help me think through an idea"),
        ]
    }

    /// A page prompt is an explicit request about the page, so it shares the tab first,
    /// the same way History ▸ Send Page does.
    private func send(_ title: String) {
        if onPage { panel.shareTab(tab) }
        panel.stageTyped(title)
        store.sendPanelDraft()
    }
}

/// Saved threads, newest first. Replaces the thread until one is opened.
private struct PanelHistoryView: View {
    @ObservedObject var settings: BrowserSettings
    @ObservedObject var panel: AssistantSession
    let close: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PanelSectionRule(title: "Threads", count: settings.assistantChats.count)
                if settings.assistantChats.isEmpty {
                    Text("Threads you have with the assistant show up here.")
                        .font(.ui(TypeScale.body))
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.top, Theme.Space.m)
                } else {
                    VStack(spacing: 0) {
                        ForEach(settings.assistantChats) { chat in
                            PanelChatRow(chat: chat, detailed: true) {
                                panel.openChat(chat.id)
                                close()
                            }
                            .contextMenu {
                                Button("Open") { panel.openChat(chat.id); close() }
                                Button("Remove from History") { settings.forgetChat(chat.id) }
                            }
                        }
                    }
                    .padding(.top, Theme.Space.s)
                }
            }
            .padding(Theme.Space.l)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// An uppercase label, a hairline to the edge, and an optional two-digit count — the start page's section voice.
struct PanelSectionRule: View {
    let title: String
    var count: Int?

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .spaceLabel(9.5, tracking: 2.2)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .fixedSize()
            Rectangle().fill(Theme.stroke).frame(height: 1)
            if let count {
                Text(String(format: "%02d", count))
                    .font(.dataMono(9.5))
                    .foregroundStyle(Theme.textTertiary)
            }
        }
    }
}

/// A prompt row: icon, text, and an arrow that slides in on hover.
private struct PanelSuggestionRow: View {
    let symbol: String
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(hovering ? Theme.text : Theme.textTertiary)
                    .frame(width: 16)
                Text(title)
                    .font(.ui(TypeScale.body))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer(minLength: Theme.Space.s)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .opacity(hovering ? 1 : 0)
                    .offset(x: hovering ? 0 : -4, y: hovering ? 0 : 4)
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(Rectangle().fill(hovering ? Theme.cardHover : .clear))
            .overlay(alignment: .leading) {
                Rectangle().fill(Theme.text).frame(width: 2).opacity(hovering ? 1 : 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.18), value: hovering)
        .accessibilityLabel(title)
    }
}

/// A saved thread: its title, and in the history list which assistant and when.
private struct PanelChatRow: View {
    let chat: AssistantChat
    var detailed = false
    let action: () -> Void
    @State private var hovering = false

    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()

    private var backendName: String {
        PanelBackendPicker.backends.first { $0.id == chat.backend }?.name ?? chat.backend
    }

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "text.bubble")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(hovering ? Theme.text : Theme.textTertiary)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text(chat.title)
                        .font(.ui(TypeScale.body))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    if detailed {
                        Text("\(backendName.uppercased())  ·  \(chat.turns.count) \(chat.turns.count == 1 ? "TURN" : "TURNS")  ·  \(Self.relative.localizedString(for: chat.updated, relativeTo: Date()).uppercased())")
                            .font(.dataMono(9.5))
                            .tracking(0.6)
                            .foregroundStyle(Theme.textTertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, detailed ? 8 : 0)
            .frame(minHeight: 34)
            .background(Rectangle().fill(hovering ? Theme.cardHover : .clear))
            .overlay(alignment: .leading) {
                Rectangle().fill(Theme.text).frame(width: 2).opacity(hovering ? 1 : 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.18), value: hovering)
        .help("Open this thread")
    }
}
