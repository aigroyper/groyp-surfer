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

    init(store: TabStore, tab: BrowserTab) {
        self.store = store
        self.tab = tab
        self.panel = store.grokPanel
    }

    private var open: Bool { store.settings.grokPanelOpen }

    var body: some View {
        // Laid out at full size, then clipped. Only the window width animates,
        // so the card slides in from the right instead of squashing its content.
        HStack(spacing: 0) {
            Color.clear.frame(width: 12)
            column
                .frame(width: 400, alignment: .top)
                .padding(.top, 10)
                .padding(.bottom, 12)
                .padding(.trailing, 12)
        }
        .frame(width: 424, alignment: .trailing)
        .fixedSize(horizontal: true, vertical: false)
        .frame(width: open ? 424 : 0, alignment: .trailing)
        .clipped()
        // The card is laid out at full width and only clipped when closed. On macOS that
        // overflow still receives clicks, so the invisible column covers the right side of
        // the page (the America First tile sits there).
        .allowsHitTesting(open)
        .animation(.easeOut(duration: 0.18), value: open)
        .onChange(of: open, initial: true) { _, isOpen in panel.setPanelWatch(isOpen) }
        .onDisappear { if !open { panel.setPanelWatch(false) } }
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
            if store.settings.assistantPaused {
                Text("Paused")
                    .font(.ui(11, .medium))
                    .foregroundStyle(Theme.textTertiary)
            }
            Spacer(minLength: 8)
            PanelIconButton(
                symbol: store.settings.assistantPaused ? "lock.fill" : "lock.open",
                help: store.settings.assistantPaused ? "Resume assistant" : "Pause assistant"
            ) {
                store.settings.assistantPaused.toggle()
            }
            if !panel.connectedName.isEmpty {
                PanelIconButton(symbol: "square.and.pencil", help: "New chat") { panel.newChat() }
            }
            PanelIconButton(symbol: "xmark", help: "Close") { store.settings.grokPanelOpen = false }
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.top, 10)
        .padding(.bottom, 2)
    }

    private var picker: some View {
        VStack(alignment: .leading, spacing: 10) {
            if panel.status.hookMissing {
                Text(panel.status.detail)
                    .font(.ui(13))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            backendCard(name: "Grok Build", backend: "grok", path: panel.status.grokPath)
            backendCard(name: "Claude Code", backend: "claude", path: panel.status.claudePath)
            Spacer(minLength: 0)
        }
        .padding(16)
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

    private var emptyConversation: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 12)
            VStack(spacing: 16) {
                Image("GrokMark")
                    .resizable()
                    .renderingMode(.template)
                    .scaledToFit()
                    .frame(width: 28, height: 28)
                    .foregroundStyle(Theme.text)
                Text(greeting)
                    .font(.ui(24))
                    .foregroundStyle(Theme.text)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 24)
            Spacer(minLength: 20)
            if panel.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    suggestion("sparkle", "What can you do?")
                    suggestion("text.magnifyingglass", "Summarize this tab")
                    suggestion("lightbulb", "Help me think through this page")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .disabled(panel.busy)
            }
        }
    }

    private var greeting: String {
        let full = NSFullUserName().trimmingCharacters(in: .whitespacesAndNewlines)
        let first = full.split(separator: " ").first.map(String.init) ?? ""
        let login = NSUserName()
        if first.count < 2 || first.caseInsensitiveCompare(login) == .orderedSame {
            return "Your move"
        }
        return "Your move, \(first)!"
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

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(panel.transcript.items) { item in
                        row(item).id(item.id)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .onChange(of: panel.transcript) { _, transcript in
                if let last = transcript.items.last {
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ item: PanelTranscript.Item) -> some View {
        switch item.role {
        case .user:
            HStack {
                Spacer(minLength: 36)
                messageBody(item.text)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.surfaceRaised))
            }
        case .assistant:
            messageBody(item.text)
                .lineSpacing(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 8)
        case .tool:
            Text(item.toolState == "denied" ? "Denied" : item.line)
                .font(.dataMono(11.5))
                .foregroundStyle(item.toolState == "denied" ? Theme.danger : Theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Capsule().fill(Theme.surfaceRaised))
        }
    }

    private func messageBody(_ raw: String) -> Text {
        let pattern = try? NSRegularExpression(pattern: "https?://\\S+")
        let ns = raw as NSString
        guard let pattern else { return Text(raw).font(.ui(14.5)).foregroundColor(Theme.text) }
        let matches = pattern.matches(in: raw, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return Text(raw).font(.ui(14.5)).foregroundColor(Theme.text) }
        var result = Text("")
        var cursor = 0
        for match in matches {
            if match.range.location > cursor {
                let piece = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                result = result + Text(piece).font(.ui(14.5))
            }
            result = result + Text(ns.substring(with: match.range)).font(.dataMono(12.5))
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length {
            result = result + Text(ns.substring(from: cursor)).font(.ui(14.5))
        }
        return result.foregroundColor(Theme.text)
    }

    private var composer: some View {
        ComposerBox(store: store, panel: panel, tab: tab)
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
            .padding(.top, 4)
    }

    private func shortPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) { return "~" + path.dropFirst(home.count) }
        return path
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
        tab.isStartPage ? "Message" : "Ask about this page"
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
    }

    private var sharing: some View {
        HStack(spacing: 8) {
            Image(systemName: tab.isStartPage ? "macwindow" : "globe")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
            Text("Sharing “\(tab.displayTitle)”")
                .font(.ui(13))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.chrome))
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
