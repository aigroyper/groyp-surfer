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
        shared ? "Ask about this page" : "Message"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            sharing
            HStack(alignment: fieldHeight > 40 ? .bottom : .center, spacing: Theme.Space.s) {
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
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                .fill(Theme.surfaceRaised)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                .strokeBorder(Theme.stroke)
        )
        .task(id: tab.id) { _ = await store.pageSelection() }
        .onChange(of: tab.url) { _, _ in Task { _ = await store.pageSelection() } }
        .onChange(of: settings.assistantPanelOpen) { _, open in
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
                    .font(.ui(TypeScale.footnote))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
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
        .padding(.leading, 10)
        .padding(.trailing, Theme.Space.xs)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous).fill(Theme.chrome))
    }

    @ViewBuilder
    private var destinationBadge: some View {
        if let destination = panel.destination {
            HStack(spacing: Theme.Space.xs) {
                Image(systemName: destination.onDevice ? "lock.laptopcomputer" : "cloud")
                    .font(.system(size: 10, weight: .semibold))
                Text(destination.label)
                    .font(.ui(TypeScale.footnote, .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(destination.onDevice ? Theme.success : Theme.textSecondary)
            .padding(.horizontal, Theme.Space.s)
            .frame(height: 22)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous).fill(Theme.chrome))
            .fixedSize()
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
