import SwiftUI
import AppKit

/// What Return does in the assistant composer. Shift+Return inserts a line break.
enum ComposerCommand: Equatable {
    case send
    case insertNewline
    case passthrough

    static func decide(selector: Selector, shift: Bool) -> ComposerCommand {
        let name = NSStringFromSelector(selector)
        if name == "insertNewline:" || name == "insertLineBreak:" {
            return shift ? .insertNewline : .send
        }
        return .passthrough
    }
}

/// Native assistant column. A floating card with a gutter between it and the page.
struct GrokPanel: View {
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    @ObservedObject private var panel: GrokPanelSession
    /// Explicit open or closed choice for a turn's action list. Absent follows whether that turn is still running.
    @State private var actionsOpen: [String: Bool] = [:]
    @State private var copiedTurnID: String?
    @State private var copyGeneration = 0

    /// True while Settings covers the page. The column steps aside so Settings gets the full width.
    var hidden = false
    /// The width when the drag on the left edge started.
    @State private var dragStartWidth: Double?

    init(store: TabStore, tab: BrowserTab, hidden: Bool = false) {
        self.store = store
        self.tab = tab
        self.hidden = hidden
        self.panel = store.grokPanel
    }

    private var open: Bool { store.settings.grokPanelOpen && !hidden }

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
                .padding(.bottom, 12)
                .padding(.trailing, 12)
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
            .frame(width: 12)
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
                picker
            } else {
                conversation
                composer
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var header: some View {
        HStack(spacing: 4) {
            Text(panel.connectedName.isEmpty ? "Assistant" : panel.connectedName)
                .font(.ui(13, .medium))
                .foregroundStyle(Theme.textSecondary)
            if PanelLaunch.hasMenus(store.settings.assistantBackend) {
                let backend = store.settings.assistantBackend
                grokMenu(
                    label: PanelLaunch.modelLabel(backend, panel.launchModel),
                    help: backend == "grok"
                        ? "Model. A different model starts a new chat."
                        : "Model for the next message.",
                    choices: PanelLaunch.models(backend),
                    selected: panel.launchModel,
                    choose: panel.setModel
                )
                grokMenu(
                    label: "Effort: \(PanelLaunch.effortLabel(backend, panel.launchEffort))",
                    help: "Reasoning effort for the next message.",
                    choices: PanelLaunch.efforts(backend),
                    selected: panel.launchEffort,
                    choose: panel.setEffort
                )
            }
            Spacer(minLength: 8)
            if !panel.connectedName.isEmpty {
                newChatControl
            }
            PanelIconButton(symbol: "xmark", help: "Close") { store.setGrokPanelOpen(false) }
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.top, 10)
        .padding(.bottom, 2)
    }

    private var picker: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if panel.status.hookMissing {
                    Text(panel.status.detail)
                        .font(.ui(13))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                backendCard(name: "Grok Build", backend: "grok", path: panel.status.grokPath)
                backendCard(name: "Claude Code", backend: "claude", path: panel.status.claudePath)
                localCard
            }
            .padding(16)
        }
    }

    private func backendCard(name: String, backend: String, path: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.ui(14, .medium)).foregroundStyle(Theme.text)
                    Text(path.isEmpty ? "Not found" : "Found")
                        .font(.ui(12))
                        .foregroundStyle(path.isEmpty ? Theme.textTertiary : Theme.success)
                }
                Spacer(minLength: 8)
                Button("Connect") { panel.connect(backend) }
                    .buttonStyle(PanelPillStyle(filled: !path.isEmpty))
                    .disabled(path.isEmpty)
            }
            if !path.isEmpty {
                Text(shortPath(path))
                    .font(.dataMono(11))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.surfaceRaised))
    }

    private var localCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Local model").font(.ui(14, .medium)).foregroundStyle(Theme.text)
                    Text(panel.localChecked && !panel.localFound ? panel.localStatusText : panel.localBadge)
                        .font(.ui(12))
                        .foregroundStyle(panel.localFound ? Theme.success : Theme.textTertiary)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                Button("Check") { panel.checkLocal() }
                    .buttonStyle(PanelPillStyle(filled: true))
                Button("Connect") { panel.connect("local") }
                    .buttonStyle(PanelPillStyle(filled: panel.localReady))
                    .disabled(!panel.localReady)
            }
            localField("http://127.0.0.1:11434/v1", text: localURL, mono: true)
            localField("Model name", text: localModel, mono: true)
            localField("API key, if the server asks", text: localKey, secure: true)
            if panel.localFound && !panel.status.localModels.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(panel.status.localModels, id: \.self) { name in
                            Button(name) { store.settings.assistantLocalModel = name }
                                .buttonStyle(.plain)
                                .font(.dataMono(11))
                                .foregroundStyle(store.settings.assistantLocalModel == name ? Theme.text : Theme.textTertiary)
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.surfaceRaised))
    }

    private var localURL: Binding<String> {
        Binding(get: { store.settings.assistantLocalURL }, set: { store.settings.assistantLocalURL = $0 })
    }

    private var localModel: Binding<String> {
        Binding(get: { store.settings.assistantLocalModel }, set: { store.settings.assistantLocalModel = $0 })
    }

    private var localKey: Binding<String> {
        Binding(get: { store.settings.assistantLocalKey }, set: { store.settings.assistantLocalKey = $0 })
    }

    private func localField(_ placeholder: String, text: Binding<String>, mono: Bool = false, secure: Bool = false) -> some View {
        Group {
            if secure {
                SecureField("", text: text, prompt: Text(placeholder).foregroundStyle(Theme.textTertiary))
            } else {
                TextField("", text: text, prompt: Text(placeholder).foregroundStyle(Theme.textTertiary))
            }
        }
        .textFieldStyle(.plain)
        .font(mono ? .dataMono(12) : .ui(13))
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.window))
    }

    private var conversation: some View {
        Group {
            if panel.transcript.items.isEmpty {
                emptyConversation
            } else {
                transcript
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var newChatControl: some View {
        let chats = store.settings.assistantChats
        if chats.isEmpty {
            return AnyView(PanelIconButton(symbol: "square.and.pencil", help: "New chat") { panel.newChat() })
        }
        return AnyView(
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
        )
    }

    private var emptyConversation: some View {
        VStack(spacing: 0) {
            if !store.settings.assistantChats.isEmpty {
                recentChats
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
            }
            Spacer(minLength: 12)
            if panel.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    suggestion("sparkle", "What can you do?")
                    suggestion("text.magnifyingglass", "Summarize this tab")
                    suggestion("lightbulb", "Help me think through this page")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .disabled(panel.busy)
            }
        }
    }

    private func suggestion(_ symbol: String, _ title: String) -> some View {
        Button {
            panel.stageTyped(title)
            store.sendPanelDraft()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                Text(title)
                    .font(.ui(13.5))
                    .lineLimit(1)
            }
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .background(Capsule().fill(Theme.surfaceRaised))
        }
        .buttonStyle(.plain)
    }

    private var recentChats: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Recent")
                .font(.ui(12))
                .foregroundStyle(Theme.textTertiary)
            ForEach(store.settings.assistantChats.prefix(5)) { chat in
                Button {
                    panel.openChat(chat.id)
                } label: {
                    Text(chat.title)
                        .font(.ui(13.5))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .background(Capsule().fill(Theme.surfaceRaised))
                }
                .buttonStyle(.plain)
                .help("Open this chat")
            }
        }
    }

    private var transcript: some View {
        let turns = panel.transcript.turns()
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(turns) { turn in
                        turnBlock(turn, working: panel.busy && turn.id == turns.last?.id)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .onChange(of: panel.transcript) { _, transcript in
                guard let last = transcript.turns().last else { return }
                withAnimation(.easeOut(duration: 0.12)) {
                    proxy.scrollTo(scrollAnchor(last), anchor: .bottom)
                }
            }
            .onChange(of: panel.busy) { _, busy in
                guard busy, let last = panel.transcript.turns().last else { return }
                withAnimation(.easeOut(duration: 0.12)) {
                    proxy.scrollTo(scrollAnchor(last), anchor: .bottom)
                }
            }
        }
    }

    private func turnBlock(_ turn: PanelTranscript.Turn, working: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let user = turn.user {
                userBubble(user)
            }
            if working || turn.hasActions || turn.hasThoughts {
                workSection(turn, working: working)
            }
            ForEach(turn.messages) { message in
                PanelMessage(source: message.text, onOpenLink: openPanelLink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, 8)
                    .id(message.id)
            }
            if !turn.responseText.isEmpty && !working {
                replyFooter(turn)
            }
        }
    }

    private func userBubble(_ item: PanelTranscript.Item) -> some View {
        HStack {
            Spacer(minLength: 36)
            SelectableText(
                attributed: PanelMarkdown.rendered(item.text, size: 14.5, color: Theme.textNS, markdown: false),
                fillsWidth: false,
                onOpenLink: openPanelLink
            )
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.surfaceRaised))
        }
        .id(item.id)
    }

    /// Opens an assistant link in this window. Command-click opens a new tab.
    private func openPanelLink(_ url: URL, command: Bool) {
        guard let tab = store.selectedTab ?? store.tabs.first else {
            NSWorkspace.shared.open(url)
            return
        }
        if command {
            store.openInNewTab(url, from: tab, select: true)
        } else {
            store.navigateSelected(to: url)
        }
    }

    /// While a turn is running: the face and “Working for 3s”. Reasoning and browser actions fold under it.
    private func workSection(_ turn: PanelTranscript.Turn, working: Bool) -> some View {
        let expandable = turn.hasActions || turn.hasThoughts
        let open = actionsOpen[turn.id] ?? (working || turn.hasThoughts)
        return VStack(alignment: .leading, spacing: 8) {
            if expandable {
                Button {
                    withAnimation(.easeOut(duration: 0.15)) {
                        actionsOpen[turn.id] = !open
                    }
                } label: {
                    workHeading(turn, working: working, open: open, showsChevron: true)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(open ? "Hide what the assistant did" : "Show what the assistant did")
                .accessibilityLabel(open ? "Hide what the assistant did" : "Show what the assistant did")
            } else {
                workHeading(turn, working: working, open: false, showsChevron: false)
                    .accessibilityLabel("Working")
            }
            if open && expandable {
                if turn.hasThoughts {
                    PanelMessage(source: turn.thoughtText, size: 13, color: Theme.textTertiaryNS, onOpenLink: openPanelLink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.trailing, 8)
                }
                ForEach(turn.tools) { tool in
                    toolCapsule(tool)
                }
            }
        }
        .id("\(turn.id)-work")
    }

    @ViewBuilder
    private func workHeading(_ turn: PanelTranscript.Turn, working: Bool, open: Bool, showsChevron: Bool) -> some View {
        HStack(spacing: 8) {
            if working {
                WorkingMark()
            }
            if working, let started = turn.started {
                TimelineView(.periodic(from: started, by: 1)) { context in
                    Text(PanelWorkLabel.phrase(started: started, ended: nil, now: context.date, working: true))
                }
            } else {
                Text(PanelWorkLabel.phrase(started: turn.started, ended: turn.ended, now: Date(), working: working))
            }
            if showsChevron {
                Image(systemName: open ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
            }
        }
        .font(.ui(15))
        .foregroundStyle(Theme.textSecondary)
    }

    private func toolCapsule(_ item: PanelTranscript.Item) -> some View {
        Text(item.toolState == "denied" ? "Denied" : item.line)
            .font(.dataMono(11.5))
            .foregroundStyle(item.toolState == "denied" ? Theme.danger : Theme.textSecondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .textSelection(.enabled)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Capsule().fill(Theme.surfaceRaised))
    }

    private func replyFooter(_ turn: PanelTranscript.Turn) -> some View {
        HStack(spacing: 8) {
            if PanelLaunch.hasMenus(store.settings.assistantBackend), let label = turn.launchLabel {
                Text(label)
                    .font(.ui(12))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if PanelLaunch.hasMenus(store.settings.assistantBackend) {
                Menu {
                    Section("Model") {
                        ForEach(PanelLaunch.models(store.settings.assistantBackend)) { choice in
                            Button(choice.label) {
                                store.rerunPanel(turn.id, model: choice.id, effort: panel.launchEffort)
                            }
                        }
                    }
                    Section("Effort") {
                        ForEach(PanelLaunch.efforts(store.settings.assistantBackend)) { choice in
                            Button(choice.label) {
                                store.rerunPanel(turn.id, model: panel.launchModel, effort: choice.id)
                            }
                        }
                    }
                } label: {
                    Text("Run again")
                        .font(.ui(12, .medium))
                        .foregroundStyle(Theme.textSecondary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(panel.busy)
                .help("Send this question again. A different model starts a new session and keeps this transcript.")
                .accessibilityLabel("Run again")
            }
            copyButton(turn)
        }
    }

    private func copyButton(_ turn: PanelTranscript.Turn) -> some View {
        let copied = copiedTurnID == turn.id
        return Button {
            copyResponse(turn)
        } label: {
            Image(systemName: copied ? "checkmark" : "square.on.square")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(copied ? Theme.text : Theme.textTertiary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(copied ? "Copied" : "Copy response")
        .accessibilityLabel(copied ? "Copied" : "Copy response")
    }

    private func copyResponse(_ turn: PanelTranscript.Turn) {
        let text = turn.responseText
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copyGeneration += 1
        let generation = copyGeneration
        copiedTurnID = turn.id
        Task {
            try? await Task.sleep(for: .seconds(1.4))
            if copyGeneration == generation { copiedTurnID = nil }
        }
    }

    private func scrollAnchor(_ turn: PanelTranscript.Turn) -> String {
        if let message = turn.messages.last { return message.id }
        if panel.busy || turn.hasActions || turn.hasThoughts { return "\(turn.id)-work" }
        return turn.user?.id ?? turn.id
    }

    private var composer: some View {
        ComposerBox(store: store, panel: panel, tab: tab)
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
            .padding(.top, 4)
    }

    private func grokMenu(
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
            HStack(spacing: 4) {
                Text(label)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
            }
            .font(.ui(12, .medium))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(Capsule().fill(Theme.chrome))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(help)
        .accessibilityLabel(help)
    }

    private func shortPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) { return "~" + path.dropFirst(home.count) }
        return path
    }
}

/// The working face: a light circle with two eyes, beside “Working for 1s”.
private struct WorkingMark: View {
    var body: some View {
        Circle()
            .fill(Theme.text)
            .frame(width: 18, height: 18)
            .overlay {
                HStack(spacing: 3) {
                    Capsule().frame(width: 2.2, height: 5.5)
                    Capsule().frame(width: 2.2, height: 5.5)
                }
                .foregroundStyle(Theme.window)
                .offset(y: -0.4)
            }
            .accessibilityHidden(true)
    }
}

private struct ComposerBox: View {
    @ObservedObject var store: TabStore
    @ObservedObject var panel: GrokPanelSession
    @ObservedObject var tab: BrowserTab
    @State private var fieldHeight: CGFloat = 28

    private var canSend: Bool {
        !panel.busy && !panel.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var placeholder: String {
        shared ? "Ask about this page" : "Message"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            sharing
            HStack(alignment: fieldHeight > 40 ? .bottom : .center, spacing: 8) {
                ZStack(alignment: .topLeading) {
                    if panel.draft.isEmpty {
                        Text(placeholder)
                            .font(.ui(14.5))
                            .foregroundStyle(Theme.textTertiary)
                            .padding(.leading, 2)
                            .allowsHitTesting(false)
                    }
                    ComposerField(
                        text: $panel.draft,
                        focusToken: panel.composerFocusToken,
                        isOpen: store.settings.grokPanelOpen,
                        reportedHeight: fieldHeight,
                        onHeight: { fieldHeight = $0 },
                        onSubmit: { store.sendPanelDraft() }
                    )
                    .frame(height: max(28, fieldHeight))
                }
                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)

                Button(action: panel.busy ? panel.stop : { store.sendPanelDraft() }) {
                    Image(systemName: panel.busy ? "stop.fill" : "arrow.up")
                        .font(.system(size: panel.busy ? 10 : 13, weight: .bold))
                        .foregroundStyle(canSend || panel.busy ? Theme.window : Theme.textTertiary)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(canSend || panel.busy ? Theme.text : Theme.surface))
                }
                .buttonStyle(.plain)
                .disabled(!panel.busy && !canSend)
                .help(panel.busy ? "Stop" : "Send")
                .accessibilityLabel(panel.busy ? "Stop" : "Send")
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Theme.surfaceRaised)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Theme.stroke)
        )
        .task(id: tab.id) { _ = await store.pageSelection() }
        .onChange(of: tab.url) { _, _ in Task { _ = await store.pageSelection() } }
        .onChange(of: store.settings.grokPanelOpen) { _, open in
            if open { Task { _ = await store.pageSelection() } }
        }
    }

    private var shared: Bool { panel.isSharing(tab) }

    /// The context chip and where messages go. Page content is sent only while the chip is on.
    private var sharing: some View {
        HStack(spacing: 6) {
            if !tab.isStartPage {
                if shared { sharedChip } else { shareButton }
            }
            Spacer(minLength: 0)
            destinationBadge
        }
    }

    private var shareButton: some View {
        Button { panel.shareTab(tab) } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus")
                    .font(.system(size: 10, weight: .bold))
                Text("Share “\(tab.displayTitle)”")
                    .font(.ui(12.5))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Theme.stroke, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Send this page’s text, selection, and a screenshot with your next message")
        .accessibilityLabel("Share this tab with the assistant")
    }

    private var sharedChip: some View {
        HStack(spacing: 6) {
            Image(systemName: "globe")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
            Text(sharingTitle)
                .font(.ui(12.5))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .truncationMode(.tail)
            if !quotedSnippet.isEmpty {
                chipButton(symbol: "text.badge.xmark", help: "Remove selection", action: tab.clearQuotedSelection)
            }
            chipButton(symbol: "xmark", help: "Stop sharing this tab", action: panel.stopSharing)
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.chrome))
    }

    private func chipButton(symbol: String, help: String, action: @escaping () -> Void) -> some View {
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

    @ViewBuilder
    private var destinationBadge: some View {
        if let destination = panel.destination {
            HStack(spacing: 4) {
                Image(systemName: destination.onDevice ? "lock.laptopcomputer" : "cloud")
                    .font(.system(size: 10, weight: .semibold))
                Text(destination.label)
                    .font(.ui(11.5, .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(destination.onDevice ? Theme.success : Theme.textSecondary)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Capsule().fill(Theme.chrome))
            .fixedSize()
            .help(destination.onDevice
                  ? "Messages go to the model server on this Mac."
                  : "Messages, and any page you share, are sent to \(destination.label.replacingOccurrences(of: "Cloud: ", with: "")).")
        }
    }

    private var quotedSnippet: String {
        guard !tab.isStartPage else { return "" }
        return tab.quotedSelection.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var sharingTitle: String {
        let title = "Sharing “\(tab.displayTitle)”"
        guard !quotedSnippet.isEmpty else { return title }
        let short = quotedSnippet.count > 42 ? String(quotedSnippet.prefix(42)) + "…" : quotedSnippet
        return "\(title) · “\(short)”"
    }
}

/// Return sends. Shift+Return inserts a newline. The SwiftUI text editor cannot make that split.
private struct ComposerField: NSViewRepresentable {
    @Binding var text: String
    var focusToken: Int
    var isOpen: Bool
    var reportedHeight: CGFloat
    var onHeight: (CGFloat) -> Void
    var onSubmit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> ComposerScroll {
        let textView = ComposerTextView()
        textView.isRichText = false
        textView.importsGraphics = false
        textView.isEditable = true
        textView.isSelectable = true
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.focusRingType = .none
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.textContainerInset = NSSize(width: 0, height: 1)
        textView.textContainer?.lineFragmentPadding = 2
        textView.textContainer?.widthTracksTextView = true
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.delegate = context.coordinator
        textView.font = context.coordinator.font
        textView.textColor = Theme.textNS
        textView.insertionPointColor = Theme.textNS
        textView.typingAttributes = context.coordinator.typingAttributes

        let scroll = ComposerScroll()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = textView
        context.coordinator.textView = textView
        return scroll
    }

    func updateNSView(_ scroll: ComposerScroll, context: Context) {
        context.coordinator.parent = self
        guard let textView = scroll.documentView as? ComposerTextView else { return }
        textView.onSend = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onSubmit()
        }
        scroll.onLayout = { [weak coordinator = context.coordinator] in
            guard let textView = coordinator?.textView else { return }
            coordinator?.publishHeight(textView)
        }
        textView.font = context.coordinator.font
        textView.textColor = Theme.textNS
        textView.insertionPointColor = Theme.textNS
        textView.typingAttributes = context.coordinator.typingAttributes
        if textView.string != text {
            context.coordinator.updating = true
            textView.string = text
            context.coordinator.updating = false
            context.coordinator.publishHeight(textView)
        }
        let width = scroll.contentSize.width
        if width > 1, abs(textView.frame.width - width) > 0.5 {
            textView.frame.size.width = width
        }
        if context.coordinator.appliedFocus < 0 {
            context.coordinator.appliedFocus = focusToken
        } else if focusToken != context.coordinator.appliedFocus {
            context.coordinator.appliedFocus = focusToken
            guard isOpen else { return }
            DispatchQueue.main.async {
                scroll.window?.makeFirstResponder(textView)
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerField
        weak var textView: ComposerTextView?
        var appliedFocus = -1
        var updating = false
        let font = NSFont(name: Typeface.body, size: 14.5) ?? .systemFont(ofSize: 14.5)

        init(_ parent: ComposerField) { self.parent = parent }

        var typingAttributes: [NSAttributedString.Key: Any] {
            [.font: font, .foregroundColor: Theme.textNS]
        }

        func textDidChange(_ notification: Notification) {
            guard !updating, let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
            publishHeight(textView)
        }

        func publishHeight(_ textView: NSTextView) {
            guard let container = textView.textContainer, let manager = textView.layoutManager else { return }
            manager.ensureLayout(for: container)
            let measured = manager.usedRect(for: container).height + textView.textContainerInset.height * 2
            let height = min(128, max(28, ceil(measured)))
            guard abs(height - parent.reportedHeight) > 0.5 else { return }
            let report = parent.onHeight
            DispatchQueue.main.async { report(height) }
        }
    }
}

private final class ComposerScroll: NSScrollView {
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        guard let textView = documentView as? NSTextView else { return }
        let width = contentSize.width
        guard width > 1 else { return }
        guard abs(textView.frame.width - width) > 0.5 else { return }
        textView.frame.size.width = width
        onLayout?()
    }
}

private final class ComposerTextView: NSTextView {
    var onSend: (() -> Void)?

    override func doCommand(by selector: Selector) {
        let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
        switch ComposerCommand.decide(selector: selector, shift: shift) {
        case .send:
            onSend?()
        case .insertNewline:
            insertText("\n", replacementRange: selectedRange())
        case .passthrough:
            super.doCommand(by: selector)
        }
    }
}

private struct PanelIconButton: View {
    let symbol: String
    var help: String = ""
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(hovering ? Theme.text : Theme.textSecondary)
                .frame(width: 28, height: 28)
                .background(Circle().fill(hovering ? Theme.surfaceRaised : .clear))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

private struct PanelPillStyle: ButtonStyle {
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
                .font(.ui(12.5, .medium))
                .foregroundStyle(filled && isEnabled ? Theme.window : Theme.textTertiary)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(Capsule().fill(filled && isEnabled ? Theme.text : Theme.surface))
                .opacity(configuration.isPressed ? 0.75 : 1)
        }
    }
}
