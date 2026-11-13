import SwiftUI
import AppKit

/// Native assistant column. A floating card with a gutter between it and the page.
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

    init(store: TabStore, tab: BrowserTab, hidden: Bool = false) {
        self.store = store
        self.tab = tab
        self.hidden = hidden
        self.panel = store.assistant
    }

    private var open: Bool { store.settings.assistantPanelOpen && !hidden }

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
            if panel.connectedName.isEmpty {
                PanelBackendPicker(panel: panel, settings: store.settings)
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

    private var header: some View {
        HStack(spacing: Theme.Space.xs) {
            Text(panel.connectedName.isEmpty ? "Assistant" : panel.connectedName)
                .spaceLabel(10.5, tracking: 2.2)
                .foregroundStyle(Theme.text)
            if PanelLaunch.hasMenus(store.settings.assistantBackend) {
                let backend = store.settings.assistantBackend
                launchMenu(
                    label: PanelLaunch.modelLabel(backend, panel.launchModel),
                    help: backend == "grok"
                        ? "Model. A different model starts a new chat."
                        : "Model for the next message.",
                    choices: PanelLaunch.models(backend),
                    selected: panel.launchModel,
                    choose: panel.setModel
                )
                launchMenu(
                    label: "Effort: \(PanelLaunch.effortLabel(backend, panel.launchEffort))",
                    help: "Reasoning effort for the next message.",
                    choices: PanelLaunch.efforts(backend),
                    selected: panel.launchEffort,
                    choose: panel.setEffort
                )
            }
            Spacer(minLength: Theme.Space.s)
            if !panel.connectedName.isEmpty {
                newChatControl
            }
            ChromeButton(symbol: "xmark", help: "Close assistant", round: true) { store.setAssistantPanelOpen(false) }
        }
        .padding(.leading, Theme.Space.l)
        .padding(.trailing, 10)
        .padding(.top, 10)
        .padding(.bottom, Theme.Space.xxs)
    }

    private var conversation: some View {
        Group {
            if panel.transcript.items.isEmpty {
                emptyConversation
            } else {
                PanelTranscriptView(store: store, panel: panel)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var newChatControl: some View {
        let chats = store.settings.assistantChats
        if chats.isEmpty {
            ChromeButton(symbol: "square.and.pencil", help: "New chat", round: true) { panel.newChat() }
        } else {
            Menu {
                Button("New chat") { panel.newChat() }
                Divider()
                ForEach(chats) { chat in
                    Button(chat.title) { panel.openChat(chat.id) }
                }
            } label: {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("New chat")
            .accessibilityLabel("New chat")
        }
    }

    private var emptyConversation: some View {
        VStack(spacing: 0) {
            if !store.settings.assistantChats.isEmpty {
                recentChats
                    .padding(.horizontal, Theme.Space.l)
                    .padding(.top, Theme.Space.m)
            }
            Spacer(minLength: Theme.Space.m)
            if panel.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    suggestion("sparkle", "What can you do?")
                    suggestion("text.magnifyingglass", "Summarize this tab")
                    suggestion("lightbulb", "Help me think through this page")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(.horizontal, Theme.Space.l)
                .padding(.bottom, Theme.Space.s)
                .disabled(panel.busy)
            }
        }
    }

    private func suggestion(_ symbol: String, _ title: String) -> some View {
        Button {
            panel.stageTyped(title)
            store.sendPanelDraft()
        } label: {
            HStack(spacing: Theme.Space.s) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                Text(title)
                    .font(.ui(TypeScale.callout))
                    .lineLimit(1)
            }
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(Theme.surfaceRaised))
        }
        .buttonStyle(.plain)
    }

    private var recentChats: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text("Recent")
                .font(.ui(TypeScale.footnote))
                .foregroundStyle(Theme.textTertiary)
            ForEach(store.settings.assistantChats.prefix(5)) { chat in
                Button {
                    panel.openChat(chat.id)
                } label: {
                    Text(chat.title)
                        .font(.ui(TypeScale.callout))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .background(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(Theme.surfaceRaised))
                }
                .buttonStyle(.plain)
                .help("Open this chat")
            }
        }
    }

    private func launchMenu(
        label: String,
        help: String,
        choices: [GrokLaunch.Choice],
        selected: String,
        choose: @escaping (String) -> Void
    ) -> some View {
        Menu {
            ForEach(choices) { choice in
                Button {
                    choose(choice.id)
                } label: {
                    if choice.id == selected {
                        Label(choice.label, systemImage: "checkmark")
                    } else {
                        Text(choice.label)
                    }
                }
            }
        } label: {
            HStack(spacing: Theme.Space.xs) {
                Text(label)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
            }
            .font(.ui(TypeScale.footnote, .medium))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, Theme.Space.s)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous).fill(Theme.chrome))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(help)
        .accessibilityLabel(help)
    }
}
