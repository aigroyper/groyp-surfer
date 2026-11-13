import SwiftUI

/// The message box at the bottom of the assistant column, with the share chip and the destination badge.
///
/// `store` is not observed: this view only calls actions on it. Redraws come from the settings,
/// the session, and the tab, so a tab-list or download change elsewhere does not rebuild the composer.
struct PanelComposer: View {
    let store: TabStore
    @ObservedObject var settings: BrowserSettings
    @ObservedObject var panel: AssistantSession
    @ObservedObject var tab: BrowserTab
    @State private var fieldHeight: CGFloat = 28

    private var canSend: Bool {
        !panel.busy && !panel.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var placeholder: String {
        shared ? "Ask about this page…" : "Ask anything…"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !tab.isStartPage {
                sharing
                    .padding(.horizontal, Theme.Space.s)
                    .padding(.top, Theme.Space.s)
            }
            ZStack(alignment: .topLeading) {
                if panel.draft.isEmpty {
                    Text(placeholder)
                        .font(.ui(TypeScale.callout))
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.leading, Theme.Space.xxs)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                ComposerField(
                    text: $panel.draft,
                    focusToken: panel.composerFocusToken,
                    isOpen: settings.assistantPanelOpen,
                    reportedHeight: fieldHeight,
                    onHeight: { fieldHeight = $0 },
                    onSubmit: { store.sendPanelDraft() }
                )
                .frame(height: max(28, fieldHeight))
                .accessibilityLabel(placeholder)
            }
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .topLeading)
            .padding(.horizontal, Theme.Space.m)
            .padding(.top, 10)
            controls
                .padding(.leading, Theme.Space.s)
                .padding(.trailing, Theme.Space.s)
                .padding(.bottom, Theme.Space.s)
        }
        .background(Rectangle().fill(Theme.window.opacity(0.65)))
        .overlay(Rectangle().strokeBorder(panel.draft.isEmpty ? Theme.strokeStrong : Theme.text.opacity(0.85)))
        .overlay { if !panel.draft.isEmpty { CornerTicks(length: 6, inset: -4).allowsHitTesting(false) } }
        .animation(.easeOut(duration: 0.18), value: panel.draft.isEmpty)
        .task(id: tab.id) { _ = await store.pageSelection() }
        .onChange(of: tab.url) { _, _ in Task { _ = await store.pageSelection() } }
        .onChange(of: settings.assistantPanelOpen) { _, open in
            if open { Task { _ = await store.pageSelection() } }
        }
    }

    /// Model and effort on the left, where messages go and send on the right.
    private var controls: some View {
        HStack(spacing: Theme.Space.xs) {
            if PanelLaunch.hasMenus(settings.assistantBackend) {
                let backend = settings.assistantBackend
                PanelLaunchMenu(
                    label: PanelLaunch.modelLabel(backend, panel.launchModel),
                    symbol: "cpu",
                    help: backend == "grok"
                        ? "Model. A different model starts a new chat."
                        : "Model for the next message.",
                    choices: PanelLaunch.models(backend),
                    selected: panel.launchModel,
                    choose: panel.setModel
                )
                PanelLaunchMenu(
                    label: PanelLaunch.effortLabel(backend, panel.launchEffort),
                    symbol: "gauge.with.dots.needle.33percent",
                    help: "Reasoning effort for the next message.",
                    choices: PanelLaunch.efforts(backend),
                    selected: panel.launchEffort,
                    choose: panel.setEffort
                )
            }
            Spacer(minLength: Theme.Space.xs)
            destinationBadge
            sendButton
        }
    }

    private var sendButton: some View {
        let live = canSend || panel.busy
        return Button(action: panel.busy ? panel.stop : { store.sendPanelDraft() }) {
            Image(systemName: panel.busy ? "stop.fill" : "arrow.up")
                .font(.system(size: panel.busy ? 9 : 12, weight: .bold))
                .foregroundStyle(live ? Theme.window : Theme.textTertiary)
                .frame(width: 28, height: 28)
                .background(Rectangle().fill(live ? Theme.text : Color.clear))
                .overlay(Rectangle().strokeBorder(live ? Color.clear : Theme.stroke))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!panel.busy && !canSend)
        .help(panel.busy ? "Stop" : "Send (Return)")
        .accessibilityLabel(panel.busy ? "Stop" : "Send")
    }

    private var shared: Bool { panel.isSharing(tab) }

    /// The context chip and where messages go. Page content is sent only while the chip is on.
    private var sharing: some View {
        HStack(spacing: 6) {
            if shared { sharedChip } else { shareButton }
            Spacer(minLength: 0)
        }
    }

    private var shareButton: some View {
        Button { panel.shareTab(tab) } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus")
                    .font(.system(size: 9, weight: .bold))
                Text("Add “\(tab.displayTitle)”")
                    .font(.ui(TypeScale.footnote))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, Theme.Space.s)
            .frame(height: 24)
            .background(
                Rectangle()
                    .strokeBorder(Theme.strokeStrong, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Send this page’s text, selection, and a screenshot with your next message")
        .accessibilityLabel("Share this tab with the assistant")
    }

    private var sharedChip: some View {
        HStack(spacing: 6) {
            Group {
                if let icon = tab.favicon {
                    Image(nsImage: icon).resizable().interpolation(.high).scaledToFit()
                } else {
                    Image(systemName: "globe").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .frame(width: 12, height: 12)
            .accessibilityHidden(true)
            Text(sharingTitle)
                .font(.ui(TypeScale.footnote))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .truncationMode(.tail)
            if !quotedSnippet.isEmpty {
                PanelChipButton(symbol: "text.badge.xmark", help: "Remove selection", action: tab.clearQuotedSelection)
            }
            PanelChipButton(symbol: "xmark", help: "Stop sharing this tab", action: panel.stopSharing)
        }
        .padding(.leading, Theme.Space.s)
        .padding(.trailing, Theme.Space.xxs)
        .frame(height: 24)
        .background(Rectangle().fill(Theme.surfaceRaised))
        .overlay(Rectangle().strokeBorder(Theme.stroke))
    }

    @ViewBuilder
    private var destinationBadge: some View {
        if let destination = panel.destination {
            Image(systemName: destination.onDevice ? "lock.laptopcomputer" : "cloud")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(destination.onDevice ? Theme.success : Theme.textTertiary)
                .frame(width: 24, height: 28)
                .contentShape(Rectangle())
                .accessibilityLabel(destination.label)
            .help(destination.onDevice
                  ? "Messages go to the model server on this Mac."
                  : "Messages, and any page you share, are sent to \(destination.label.replacingOccurrences(of: "Cloud: ", with: "")).")
            .accessibilityElement(children: .combine)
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

/// A compact model or effort picker inside the composer.
struct PanelLaunchMenu: View {
    let label: String
    let symbol: String
    let help: String
    let choices: [GrokLaunch.Choice]
    let selected: String
    let choose: (String) -> Void
    @State private var hovering = false

    var body: some View {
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
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
                Text(label)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 7, weight: .bold))
            }
            .font(.ui(TypeScale.caption, .medium))
            .foregroundStyle(hovering ? Theme.text : Theme.textSecondary)
            .padding(.horizontal, 7)
            .frame(height: 24)
            .background(Rectangle().fill(hovering ? Theme.surfaceRaised : .clear))
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}
