import SwiftUI
import AppKit

/// `parallax://assistant`: the window's assistant full width, laid out like a chat app. Threads and
/// background tasks are on the left; the open task's thread, with its composer, fills the rest.
///
/// It shows the same task as the column (`store.assistant`), so a thread moves between the two
/// without a restart. While this tab is selected the column steps aside (BrowserWindowView), and a
/// turn started here works in a tab of its own instead of this one (`startingTabForTask`).
struct AssistantPage: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject private var panel: AssistantSession
    @ObservedObject private var settings: BrowserSettings
    @State private var showingActivity = false
    @State private var search = ""

    /// The reading column's width, as chat apps keep long lines readable on a wide window.
    static let threadWidth: CGFloat = 820

    init(store: TabStore) {
        self.store = store
        self.panel = store.assistant
        self.settings = store.settings
    }

    private var connected: Bool { !panel.connectedName.isEmpty }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 280)
                .background(theme.chrome)
            Rectangle().fill(theme.stroke).frame(width: 1)
            main
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.window)
        }
        .onAppear { panel.setPageWatch(true) }
        .onDisappear { panel.setPageWatch(false) }
        .onChange(of: panel.composerFocusToken) { _, _ in showingActivity = false }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: theme.space.xs) {
                Text("Assistant")
                    .font(theme.display(15))
                    .labelCase(tracking: 2.2)
                    .foregroundStyle(theme.text)
                Spacer(minLength: theme.space.s)
                ChromeButton(symbol: .panelRight, help: "Back to the side column", size: 32) {
                    store.closeAssistantPage()
                }
            }
            .padding(.horizontal, theme.space.l)
            .frame(height: 56)

            Button { newThread() } label: {
                HStack(spacing: 10) {
                    Icon(.squarePen, size: 16)
                    Text("New thread")
                        .font(theme.ui(TypeScale.callout, .medium))
                    Spacer()
                }
                .foregroundStyle(theme.text)
                .padding(.horizontal, 12)
                .frame(height: 38)
                .background(theme.cardShape.fill(theme.surfaceRaised))
                .overlay(theme.cardShape.strokeBorder(theme.stroke))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, theme.space.m)
            .help("Start a new thread. A reply still running keeps going as a task.")

            searchField
                .padding(.horizontal, theme.space.m)
                .padding(.top, theme.space.s)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    PanelTaskList(store: store)
                        .padding(.top, theme.space.s)
                    PanelWatchList(store: store)
                    if !panel.transcript.items.isEmpty {
                        PanelSectionRule(title: "Open")
                            .padding(.horizontal, 12)
                            .padding(.top, theme.space.s)
                            .padding(.bottom, 4)
                        AssistantPageRow(title: panel.taskTitle, detail: panel.busy ? "Working" : "Open now",
                                         selected: true, action: {})
                    }
                    PanelSectionRule(title: "Threads", count: chats.count)
                        .padding(.horizontal, 12)
                        .padding(.top, theme.space.m)
                        .padding(.bottom, 4)
                    if chats.isEmpty {
                        Text(search.isEmpty ? "Threads you have with the assistant show up here." : "No threads match.")
                            .font(theme.ui(TypeScale.footnote))
                            .foregroundStyle(theme.textTertiary)
                            .padding(.horizontal, 12)
                    }
                    ForEach(chats) { chat in
                        AssistantPageRow(title: chat.title, detail: detail(chat),
                                         selected: chat.id == openChatID) {
                            store.openAssistantChat(chat.id)
                        }
                        .contextMenu {
                            Button("Open") { store.openAssistantChat(chat.id) }
                            Button("Remove from History") { settings.forgetChat(chat.id) }
                        }
                    }
                }
                .padding(.horizontal, theme.space.s)
                .padding(.bottom, theme.space.l)
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Icon(.search, size: 14).foregroundStyle(theme.textTertiary)
            TextField("", text: $search, prompt: Text("Search threads").foregroundStyle(theme.textTertiary))
                .textFieldStyle(.plain)
                .font(theme.ui(TypeScale.callout))
                .foregroundStyle(theme.text)
            if !search.isEmpty {
                PanelChipButton(symbol: .x, help: "Clear") { search = "" }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(theme.controlShape.fill(theme.window))
        .overlay(theme.controlShape.strokeBorder(theme.stroke))
    }

    private var chats: [AssistantChat] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return settings.assistantChats }
        return settings.assistantChats.filter { chat in
            chat.title.lowercased().contains(query)
                || chat.turns.contains { $0.question.lowercased().contains(query) }
        }
    }

    /// The saved thread on screen, if it is one.
    private var openChatID: String {
        let session = panel.sessionID.isEmpty ? panel.transcript.sessionID : panel.sessionID
        return session.isEmpty ? panel.transcript.archiveID : session
    }

    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    private func detail(_ chat: AssistantChat) -> String {
        let name = AssistantCLI.info(chat.backend)?.short ?? (chat.backend == "local" ? "Local" : chat.backend)
        return "\(name) · \(Self.relative.localizedString(for: chat.updated, relativeTo: Date()))"
    }

    private func newThread() {
        showingActivity = false
        store.newAssistantThread()
    }

    // MARK: Thread

    private var main: some View {
        VStack(spacing: 0) {
            topBar
            Rectangle().fill(theme.stroke).frame(height: 1)
            if !connected {
                PanelBackendPicker(panel: panel, settings: settings)
                    .frame(maxWidth: 560)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Group {
                    if showingActivity {
                        PanelActivityView(panel: panel)
                    } else if panel.transcript.items.isEmpty {
                        emptyState
                    } else {
                        PanelTranscriptView(store: store, panel: panel)
                    }
                }
                .frame(maxWidth: Self.threadWidth)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let tab = store.selectedTab {
                    PanelComposer(store: store, settings: settings, panel: panel, tab: tab, open: true, showsTabLine: false)
                        .frame(maxWidth: Self.threadWidth)
                        .padding(.horizontal, theme.space.xl)
                        .padding(.bottom, theme.space.l)
                        .padding(.top, theme.space.s)
                        .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: theme.space.xs) {
            Text(panel.transcript.items.isEmpty ? "New thread" : panel.taskTitle)
                .font(theme.ui(TypeScale.callout, .medium))
                .foregroundStyle(theme.text)
                .lineLimit(1)
                .truncationMode(.tail)
            if let destination = panel.destination {
                Text(destination.label)
                    .font(theme.ui(TypeScale.footnote))
                    .foregroundStyle(theme.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: theme.space.s)
            if connected {
                PanelActivityButton(panel: panel, active: showingActivity) { showingActivity.toggle() }
            }
        }
        .padding(.horizontal, theme.space.l)
        .frame(height: 56)
    }

    private var emptyState: some View {
        VStack(spacing: theme.space.s) {
            Icon(.sparkles, size: 28)
                .foregroundStyle(theme.textTertiary)
            Text("What can I help with?")
                .font(theme.display(18))
                .labelCase(tracking: 2.2)
                .foregroundStyle(theme.text)
            Text(panel.mode == .computer
                 ? "Computer mode: it can make files and run commands, and asks first."
                 : "Ask anything. Pages it opens go in tabs of their own.")
                .font(theme.ui(TypeScale.callout))
                .foregroundStyle(theme.textTertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { panel.openMenu = nil }
    }
}

private struct AssistantPageRow: View {
    @Environment(\.theme) private var theme
    let title: String
    let detail: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(theme.ui(TypeScale.callout, selected ? .medium : .regular))
                    .foregroundStyle(theme.text)
                    .lineLimit(1)
                Text(detail)
                    .font(theme.ui(TypeScale.footnote))
                    .foregroundStyle(theme.textTertiary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.cardShape.fill(selected ? theme.surfaceHover : (hovering ? theme.surface : .clear)))
            .overlay(alignment: .leading) {
                if selected { Rectangle().fill(theme.text).frame(width: 2) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(title)
    }
}
