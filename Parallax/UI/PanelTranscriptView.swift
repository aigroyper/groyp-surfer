import SwiftUI
import AppKit

/// The conversation in the assistant column: questions, what the assistant did, replies, and errors.
struct PanelTranscriptView: View {
    @ObservedObject var store: TabStore
    @ObservedObject var panel: AssistantSession
    /// An explicit open or closed choice for a turn's action list. Absent means open.
    @State private var actionsOpen: [String: Bool] = [:]
    @State private var copiedTurnID: String?
    @State private var copyGeneration = 0

    var body: some View {
        // Built once per update. The scroll handlers below reuse this list instead of rebuilding it.
        let turns = panel.transcript.turns()
        let anchor = turns.last.map(scrollAnchor)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(turns) { turn in
                        turnBlock(turn, working: panel.busy && turn.id == turns.last?.id)
                    }
                }
                .padding(.horizontal, Theme.Space.l)
                .padding(.vertical, 14)
            }
            .onChange(of: panel.transcript) { _, _ in scroll(proxy, to: anchor) }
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
                    .padding(.trailing, Theme.Space.s)
                    .id(message.id)
            }
            ForEach(turn.errors) { error in
                errorCallout(error, turn: turn)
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
                attributed: PanelMarkdown.rendered(item.text, size: TypeScale.callout, color: Theme.textNS, markdown: false),
                fillsWidth: false,
                onOpenLink: openPanelLink
            )
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(Theme.surfaceRaised))
        }
        .id(item.id)
    }

    /// A failure is not a reply. It gets its own callout with a way to retry or fix the setup.
    private func errorCallout(_ item: PanelTranscript.Item, turn: PanelTranscript.Turn) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.danger)
                    .accessibilityHidden(true)
                Text(item.text.isEmpty ? "Something went wrong." : item.text)
                    .font(.ui(TypeScale.body))
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            HStack(spacing: Theme.Space.s) {
                if turn.user != nil {
                    Button("Retry") {
                        store.rerunPanel(turn.id, model: panel.launchModel, effort: panel.launchEffort)
                    }
                    .buttonStyle(PanelPillStyle(filled: true))
                    .disabled(panel.busy)
                }
                Button("Open Settings") { store.showSettings(.general) }
                    .buttonStyle(PanelPillStyle(filled: false))
            }
        }
        .padding(Theme.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .fill(Theme.danger.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .strokeBorder(Theme.danger.opacity(0.45))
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
        if command {
            store.openInNewTab(url, from: tab, select: true)
        } else {
            store.navigateSelected(to: url)
        }
    }

    /// “Working for 3s” / “Worked for 11s”, then the reasoning, each browser action, and the pages it opened.
    /// The action list stays open after the turn ends, so what the assistant did stays visible.
    private func workSection(_ turn: PanelTranscript.Turn, working: Bool) -> some View {
        let expandable = turn.hasActions || turn.hasThoughts
        let open = actionsOpen[turn.id] ?? true
        let sources = Self.sources(turn)
        return VStack(alignment: .leading, spacing: Theme.Space.s) {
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
                    PanelMessage(source: turn.thoughtText, size: TypeScale.body, color: Theme.textTertiaryNS, onOpenLink: openPanelLink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.trailing, Theme.Space.s)
                }
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    ForEach(turn.tools) { tool in
                        toolRow(tool)
                    }
                }
                if !sources.isEmpty {
                    sourcesRow(sources)
                }
            }
        }
        .id("\(turn.id)-work")
    }

    @ViewBuilder
    private func workHeading(_ turn: PanelTranscript.Turn, working: Bool, open: Bool, showsChevron: Bool) -> some View {
        HStack(spacing: Theme.Space.s) {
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
        .font(.ui(TypeScale.title))
        .foregroundStyle(Theme.textSecondary)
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

        var symbol: String {
            switch self {
            case .running: "circle.dotted"
            case .done: "checkmark.circle"
            case .denied: "xmark.octagon"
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
        return HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
            Image(systemName: status.symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(status == .denied ? Theme.danger : (status == .done ? Theme.success : Theme.textTertiary))
                .accessibilityHidden(true)
            Text(status == .denied ? "Denied · \(item.line)" : item.line)
                .font(.dataMono(TypeScale.caption))
                .foregroundStyle(status == .denied ? Theme.danger : Theme.textSecondary)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous).fill(Theme.surfaceRaised))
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

    private func sourcesRow(_ urls: [URL]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text("Sources")
                .font(.ui(TypeScale.footnote, .medium))
                .foregroundStyle(Theme.textTertiary)
            ForEach(urls, id: \.absoluteString) { url in
                Button {
                    openPanelLink(url, command: NSEvent.modifierFlags.contains(.command))
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "link")
                            .font(.system(size: 10, weight: .semibold))
                        Text(url.host() ?? url.absoluteString)
                            .font(.ui(TypeScale.footnote, .medium))
                        Text(url.path())
                            .font(.dataMono(TypeScale.caption))
                            .foregroundStyle(Theme.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .foregroundStyle(Theme.textSecondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(url.absoluteString)
                .accessibilityLabel("Source: \(url.absoluteString)")
            }
        }
    }

    private func replyFooter(_ turn: PanelTranscript.Turn) -> some View {
        HStack(spacing: Theme.Space.s) {
            if PanelLaunch.hasMenus(store.settings.assistantBackend), let label = turn.launchLabel {
                Text(label)
                    .font(.ui(TypeScale.footnote))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: Theme.Space.s)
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
                        .font(.ui(TypeScale.footnote, .medium))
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
        if let error = turn.errors.last { return error.id }
        if let message = turn.messages.last { return message.id }
        if panel.busy || turn.hasActions || turn.hasThoughts { return "\(turn.id)-work" }
        return turn.user?.id ?? turn.id
    }
}

/// The working face: a light circle with two eyes, beside “Working for 1s”.
struct WorkingMark: View {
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
