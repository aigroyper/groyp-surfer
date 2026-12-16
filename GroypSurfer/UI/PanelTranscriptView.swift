import SwiftUI
import AppKit

/// The conversation in the assistant column: questions, what the assistant did, replies, and errors.
struct PanelTranscriptView: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var panel: AssistantSession
    /// An explicit open or closed choice for a turn's action list. Absent means open.
    @State private var actionsOpen: [String: Bool] = [:]
    /// Turns whose reasoning the user opened past the few-line preview.
    @State private var thoughtsOpen: [String: Bool] = [:]
    @State private var copiedTurnID: String?
    @State private var copyGeneration = 0

    var body: some View {
        // Built once per update. The scroll handlers below reuse this list instead of rebuilding it.
        let turns = panel.transcript.turns()
        let anchor = turns.last.map(scrollAnchor)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(turns) { turn in
                        if turn.id != turns.first?.id {
                            Rectangle().fill(theme.stroke).frame(height: 1)
                                .padding(.vertical, 20)
                        }
                        turnBlock(turn, working: panel.busy && turn.id == turns.last?.id)
                    }
                }
                .padding(.horizontal, theme.space.l)
                .padding(.vertical, 14)
            }
            .onChange(of: panel.transcript) { _, _ in scroll(proxy, to: anchor) }
            .onChange(of: panel.commandCards) { _, _ in scroll(proxy, to: anchor) }
            .onChange(of: panel.busy) { _, busy in
                if busy { scroll(proxy, to: anchor) }
            }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, to anchor: String?) {
        guard let anchor else { return }
        withAnimation(.easeOut(duration: 0.12)) {
            proxy.scrollTo(anchor, anchor: .bottom)
        }
    }

    private func turnBlock(_ turn: PanelTranscript.Turn, working: Bool) -> some View {
        let sources = Self.sources(turn)
        return VStack(alignment: .leading, spacing: 12) {
            if let user = turn.user {
                userBubble(user)
            }
            if working || turn.hasActions || turn.hasThoughts {
                workSection(turn, working: working)
            }
            // Commands get their own cards in the conversation: Run / Skip while asking, then the output.
            ForEach(panel.commandCards(turn: turn.id), id: \.card.id) { entry in
                PanelCommandCard(card: entry.card, run: entry.run, panel: panel)
            }
            if !sources.isEmpty {
                sourcesRow(sources)
            }
            if !turn.messages.isEmpty {
                HStack(spacing: 6) {
                    Icon(.sparkles, size: 11)
                    Text("Answer")
                        .spaceLabel(9.5, tracking: 2)
                }
                .foregroundStyle(theme.textSecondary)
                .accessibilityHidden(true)
                .padding(.bottom, -4)
            }
            // One text view for the whole reply, so a drag can select all of it.
            if let last = turn.messages.last {
                PanelMessage(source: turn.messages.map(\.text).joined(separator: "\n\n"), onOpenLink: openPanelLink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, theme.space.s)
                    .id(last.id)
            }
            ForEach(turn.errors) { error in
                errorCallout(error, turn: turn)
            }
            if !turn.responseText.isEmpty && !working {
                replyFooter(turn)
            }
        }
    }

    /// The question reads as the turn's title, with a hairline marker on the left.
    private func userBubble(_ item: PanelTranscript.Item) -> some View {
        VStack(alignment: .leading, spacing: theme.space.s) {
            if !item.text.isEmpty {
                SelectableText(
                    attributed: PanelMarkdown.rendered(item.text, size: TypeScale.headline, theme: theme, color: theme.textNS, markdown: false),
                    fillsWidth: true,
                    onOpenLink: openPanelLink
                )
            }
            if !item.thumbnails.isEmpty {
                sentImages(item.thumbnails)
            }
            if !item.attachments.isEmpty {
                attachmentChips(item.attachments)
            }
        }
        .padding(.leading, 10)
        .overlay(alignment: .leading) {
            Rectangle().fill(theme.text).frame(width: 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .id(item.id)
    }

    /// The pictures that went with the question, as square previews.
    private func sentImages(_ images: [PanelTranscript.SentImage]) -> some View {
        let shape = RoundedRectangle(cornerRadius: theme.radius.base, style: .continuous)
        return FlowRow(spacing: 6) {
            ForEach(Array(images.enumerated()), id: \.offset) { _, sent in
                Image(nsImage: sent.image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: 72, height: 72)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(theme.stroke))
                    .help(sent.name)
                    .accessibilityLabel("Image: \(sent.name)")
            }
        }
    }

    /// What went with the question: one chip per file (and per image without a preview), by name.
    private func attachmentChips(_ names: [String]) -> some View {
        FlowRow(spacing: 6) {
            ForEach(Array(names.enumerated()), id: \.offset) { _, name in
                HStack(spacing: 5) {
                    Icon(.paperclip, size: 12)
                    Text(name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .font(theme.ui(TypeScale.caption))
                .foregroundStyle(theme.textSecondary)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .frame(maxWidth: 220)
                .background(theme.controlShape.fill(theme.surfaceRaised))
            }
        }
    }

    /// A failure is not a reply. It gets its own callout with a way to retry or fix the setup.
    private func errorCallout(_ item: PanelTranscript.Item, turn: PanelTranscript.Turn) -> some View {
        VStack(alignment: .leading, spacing: theme.space.s) {
            HStack(alignment: .firstTextBaseline, spacing: theme.space.s) {
                Icon(.triangleAlert, size: 14.5)
                    .foregroundStyle(theme.danger)
                    .accessibilityHidden(true)
                Text(item.text.isEmpty ? "Something went wrong." : item.text)
                    .font(theme.ui(TypeScale.body))
                    .foregroundStyle(theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            HStack(spacing: theme.space.s) {
                if turn.user != nil {
                    Button("Retry") {
                        store.rerunPanel(turn.id, model: panel.launchModel, effort: panel.launchEffort)
                    }
                    .buttonStyle(PanelPillStyle(filled: true))
                    .disabled(panel.busy)
                }
                Button("Open Settings") { store.showSettings(.assistant) }
                    .buttonStyle(PanelPillStyle(filled: false))
            }
        }
        .padding(theme.space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            theme.cardShape
                .fill(theme.danger.opacity(0.10))
        )
        .overlay(
            theme.cardShape
                .strokeBorder(theme.danger.opacity(0.45))
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Error: \(item.text)")
        .id(item.id)
    }

    /// Opens an assistant link in this window. Command-click opens a new tab.
    private func openPanelLink(_ url: URL, command: Bool) {
        guard let tab = store.selectedTab ?? store.tabs.first else {
            NSWorkspace.shared.open(url)
            return
        }
        // A link in a reply always opens beside the page it was asked about. Command opens it in the background.
        store.openInNewTab(url, from: tab, select: !command)
    }

    /// “Working for 3s” / “Worked for 11s”, then the reasoning, each browser action, and the pages it opened.
    /// Steps show live while the turn runs and fold into the heading when it ends; a click reopens them.
    private func workSection(_ turn: PanelTranscript.Turn, working: Bool) -> some View {
        let expandable = turn.hasActions || turn.hasThoughts
        let open = actionsOpen[turn.id] ?? working
        return VStack(alignment: .leading, spacing: theme.space.s) {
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
                    PanelThoughts(
                        source: turn.thoughtText,
                        working: working,
                        expanded: Binding(
                            get: { thoughtsOpen[turn.id] ?? false },
                            set: { thoughtsOpen[turn.id] = $0 }
                        ),
                        onOpenLink: openPanelLink
                    )
                    .padding(.trailing, theme.space.s)
                }
                VStack(alignment: .leading, spacing: theme.space.xs) {
                    // A command's card already shows it, so its "Run …" line would say it twice.
                    let carded = panel.commandCards.contains { $0.turnID == turn.id }
                    ForEach(turn.tools.filter { !(carded && $0.toolName == "Run") }) { tool in
                        toolRow(tool)
                    }
                }
            }
        }
        .id("\(turn.id)-work")
    }

    @ViewBuilder
    private func workHeading(_ turn: PanelTranscript.Turn, working: Bool, open: Bool, showsChevron: Bool) -> some View {
        HStack(spacing: theme.space.s) {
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
                Icon(open ? .chevronDown : .chevronRight, size: 11)
            }
        }
        .font(theme.ui(TypeScale.body, .medium))
        .foregroundStyle(theme.textSecondary)
    }

    enum ToolStatus: Equatable {
        case running, done, denied

        init(_ state: String) {
            switch state {
            case "running": self = .running
            case "denied": self = .denied
            default: self = .done
            }
        }

        var symbol: Lucide {
            switch self {
            case .running: .circleDashed
            case .done: .circleCheck
            case .denied: .octagonX
            }
        }

        var spoken: String {
            switch self {
            case .running: "Running"
            case .done: "Done"
            case .denied: "Denied"
            }
        }
    }

    private func toolRow(_ item: PanelTranscript.Item) -> some View {
        let status = ToolStatus(item.toolState)
        return HStack(alignment: .firstTextBaseline, spacing: theme.space.s) {
            Icon(status.symbol, size: 13)
                .foregroundStyle(status == .denied ? theme.danger : (status == .done ? theme.success : theme.textTertiary))
                .accessibilityHidden(true)
            Text(status == .denied ? "Denied · \(item.line)" : item.line)
                .font(theme.dataMono(TypeScale.caption))
                .foregroundStyle(status == .denied ? theme.danger : theme.textSecondary)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .leading) {
            Rectangle().fill(theme.stroke).frame(width: 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(status.spoken): \(item.line)")
    }

    /// Distinct web addresses the turn opened. The bridge reports a navigation's URL as the tool
    /// detail ("Open https://…"). A read has no URL in its detail, so reads are not listed.
    static func sources(_ turn: PanelTranscript.Turn) -> [URL] {
        var seen = Set<String>()
        var urls: [URL] = []
        for tool in turn.tools where tool.toolState != "denied" {
            let detail = tool.toolDetail.trimmingCharacters(in: .whitespaces)
            guard let url = URL(string: detail), let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https", url.host() != nil else { continue }
            if seen.insert(url.absoluteString).inserted { urls.append(url) }
        }
        return urls
    }

    /// Numbered source chips, like citations: index, host, and the full address on hover.
    private func sourcesRow(_ urls: [URL]) -> some View {
        VStack(alignment: .leading, spacing: theme.space.s) {
            HStack(spacing: 6) {
                Icon(.link, size: 11)
                Text("Sources")
                    .spaceLabel(9.5, tracking: 2)
                Text(String(format: "%02d", urls.count))
                    .font(theme.dataMono(9.5))
                    .foregroundStyle(theme.textTertiary)
            }
            .foregroundStyle(theme.textSecondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(urls.enumerated()), id: \.element.absoluteString) { index, url in
                        PanelSourceChip(index: index + 1, url: url) {
                            openPanelLink(url, command: NSEvent.modifierFlags.contains(.command))
                        }
                    }
                }
            }
        }
    }

    /// Copy and run again on the left, the model that answered on the right.
    private func replyFooter(_ turn: PanelTranscript.Turn) -> some View {
        HStack(spacing: 2) {
            copyButton(turn)
            if PanelLaunch.hasMenus(store.settings.assistantBackend) {
                Menu {
                    Section("Model") {
                        ForEach(PanelLaunch.models(store.settings.assistantBackend)) { choice in
                            Button(choice.label) {
                                store.rerunPanel(turn.id, model: choice.id, effort: panel.launchEffort)
                            }
                        }
                    }
                    let efforts = PanelLaunch.efforts(store.settings.assistantBackend, model: panel.effortModel)
                    if !efforts.isEmpty {
                        Section("Effort") {
                            ForEach(efforts) { choice in
                                Button(choice.label) {
                                    store.rerunPanel(turn.id, model: panel.launchModel, effort: choice.id)
                                }
                            }
                        }
                    }
                } label: {
                    // A Menu label goes to AppKit, which draws an `Icon` at the asset's own
                    // 24-point size and ignores `.frame`. A pre-sized image matches the copy icon.
                    Lucide.refreshCw.image(size: 14.5)
                        .foregroundStyle(theme.textTertiary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(panel.busy)
                .help("Run again. A different model starts a new session and keeps this transcript.")
                .accessibilityLabel("Run again")
            }
            Spacer(minLength: theme.space.s)
            // Tokens, speed and cost for this reply, from the CLI's own report.
            if let line = panel.transcript.usageLine(turn: turn.id) {
                Text(line)
                    .font(theme.dataMono(9.5))
                    .foregroundStyle(theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(usageHelp(turn.id))
                    .padding(.trailing, theme.space.s)
            }
            if PanelLaunch.hasMenus(store.settings.assistantBackend),
               let label = turn.launchLabel(backend: store.settings.assistantBackend) {
                Text(label.uppercased())
                    .font(theme.dataMono(9.5))
                    .tracking(0.8)
                    .foregroundStyle(theme.textTertiary)
                    .lineLimit(1)
            }
        }
        .padding(.leading, -6)
    }

    private func usageHelp(_ turn: String) -> String {
        guard let u = panel.transcript.usage[turn] else { return "" }
        var lines = ["Input \(u.input.formatted()) · cache read \(u.cacheRead.formatted()) · cache write \(u.cacheWrite.formatted())",
                     "Output \(u.output.formatted())" + (u.reasoning > 0 ? " (reasoning \(u.reasoning.formatted()))" : "")]
        if u.context > 0 {
            lines.append("Context \(u.context.formatted())" + (u.window > 0 ? " of \(u.window.formatted())" : ""))
        }
        if let cost = PanelUsageFormat.cost(u.cost) { lines.append("Cost \(cost), as the CLI estimates it") }
        return lines.joined(separator: "\n")
    }

    private func copyButton(_ turn: PanelTranscript.Turn) -> some View {
        let copied = copiedTurnID == turn.id
        return Button {
            copyResponse(turn)
        } label: {
            Icon(copied ? .check : .copy, size: 14.5)
                .foregroundStyle(copied ? theme.text : theme.textTertiary)
                .frame(width: 26, height: 26)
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
        if let waiting = panel.pendingCommand, waiting.turnID == turn.id { return waiting.id }
        if let error = turn.errors.last { return error.id }
        if let message = turn.messages.last { return message.id }
        if panel.busy || turn.hasActions || turn.hasThoughts { return "\(turn.id)-work" }
        return turn.user?.id ?? turn.id
    }
}

/// The working face: a light circle with two eyes, beside “Working for 1s”.
struct WorkingMark: View {
    @Environment(\.theme) private var theme
    var body: some View {
        Circle()
            .fill(theme.text)
            .frame(width: 18, height: 18)
            .overlay {
                HStack(spacing: 3) {
                    Capsule().frame(width: 2.2, height: 5.5)
                    Capsule().frame(width: 2.2, height: 5.5)
                }
                .foregroundStyle(theme.window)
                .offset(y: -0.4)
            }
            .accessibilityHidden(true)
    }
}

/// One source in the Sources row.
private struct PanelSourceChip: View {
    @Environment(\.theme) private var theme
    let index: Int
    let url: URL
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(String(format: "%02d", index))
                    .font(theme.dataMono(9.5, .medium))
                    .foregroundStyle(hovering ? theme.text : theme.textTertiary)
                Text((url.host() ?? url.absoluteString).replacingOccurrences(of: "www.", with: ""))
                    .font(theme.ui(TypeScale.caption, .medium))
                    .foregroundStyle(theme.text)
                    .lineLimit(1)
            }
            .padding(.horizontal, theme.space.s)
            .frame(height: 24)
            .background(theme.controlShape.fill(hovering ? theme.cardHover : theme.card))
            .overlay(theme.controlShape.strokeBorder(hovering ? theme.strokeStrong : theme.cardStroke))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(url.absoluteString)
        .accessibilityLabel("Source \(index): \(url.absoluteString)")
    }
}

/// The model's reasoning, held to a few lines like Comet. A click on the preview opens all of it;
/// Show less folds it back. While the turn runs the preview follows the newest lines.
private struct PanelThoughts: View {
    @Environment(\.theme) private var theme
    var source: String
    var working: Bool
    @Binding var expanded: Bool
    var onOpenLink: ((URL, Bool) -> Void)?

    static let previewLines: CGFloat = 4
    @State private var fullHeight: CGFloat = 0

    private var previewHeight: CGFloat {
        ceil(TypeScale.body * 1.4 * Self.previewLines)
    }

    private var overflows: Bool { fullHeight > previewHeight + 2 }

    var body: some View {
        let collapsed = !expanded && overflows
        VStack(alignment: .leading, spacing: theme.space.xs) {
            PanelMessage(source: source, size: TypeScale.body, color: theme.textTertiaryNS, onOpenLink: onOpenLink)
                .fixedSize(horizontal: false, vertical: true)
                .background(
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { fullHeight = proxy.size.height }
                            .onChange(of: proxy.size.height) { _, height in fullHeight = height }
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: collapsed ? previewHeight : nil,
                       alignment: working ? .bottomLeading : .topLeading)
                .clipped()
                .mask {
                    if collapsed {
                        LinearGradient(
                            stops: working
                                ? [.init(color: .clear, location: 0), .init(color: .black, location: 0.35)]
                                : [.init(color: .black, location: 0.6), .init(color: .clear, location: 1)],
                            startPoint: .top, endPoint: .bottom
                        )
                    } else {
                        Rectangle()
                    }
                }
                .overlay {
                    if collapsed {
                        // Covers the preview so a click anywhere on it opens the reasoning.
                        Rectangle()
                            .fill(Color.clear)
                            .contentShape(Rectangle())
                            .onTapGesture { toggle() }
                            .help("Show all reasoning")
                    }
                }
            if overflows {
                Button(action: toggle) {
                    HStack(spacing: 4) {
                        Text(expanded ? "Show less" : "Show more")
                        Icon(expanded ? .chevronUp : .chevronDown, size: 11)
                    }
                    .font(theme.ui(TypeScale.caption, .medium))
                    .foregroundStyle(theme.textSecondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(expanded ? "Collapse reasoning" : "Expand reasoning")
            }
        }
    }

    private func toggle() {
        withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() }
    }
}
