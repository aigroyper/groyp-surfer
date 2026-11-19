import SwiftUI
import UniformTypeIdentifiers

/// The message box at the bottom of the assistant column, laid out like Comet's: the tab in view on
/// a line above, then a large rounded box with attachments, the text, and a row of controls —
/// + (add menu) on the left, the model picker and send on the right.
///
/// `store` is not observed: this view only calls actions on it. Redraws come from the settings,
/// the session, and the tab, so a tab-list or download change elsewhere does not rebuild the composer.
struct PanelComposer: View {
    let store: TabStore
    @ObservedObject var settings: BrowserSettings
    @ObservedObject var panel: AssistantSession
    @ObservedObject var tab: BrowserTab
    /// Whether this window's column is showing.
    let open: Bool
    /// The line naming the tab the next message is about. The assistant's own tab has none.
    var showsTabLine = true
    @State private var fieldHeight: CGFloat = 28
    @State private var dropTargeted = false

    private var canSend: Bool { panel.canSendDraft }

    private var plusOpen: Bool { panel.openMenu == .plus }

    private var placeholder: String {
        if panel.mode == .computer { return "Ask, or tell it what to make…" }
        return shared ? "Ask about this page…" : "Ask anything…"
    }

    /// Comet's box is much rounder than the rest of the chrome. Square themes stay square.
    static var boxShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: (Theme.Radius.base * 2.2).rounded(), style: .continuous)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            // The tab the next message is about, just above the box. The add menu takes its place.
            if showsTabLine && !tab.isStartPage && !plusOpen {
                sharing
                    .padding(.horizontal, Theme.Space.l)
            }
            if let alert = panel.injectionAlert {
                PanelInjectionCard(alert: alert, panel: panel)
                    .padding(.horizontal, Theme.Space.l)
                    .transition(.opacity)
            }
            PanelWatchProposals(store: store)
                .padding(.horizontal, Theme.Space.l)
            if !panel.attachmentNotice.isEmpty {
                notice
            }
            if panel.mode == .computer && !plusOpen {
                PanelComputerBanner(local: settings.assistantBackend == "local", settings: settings)
                    .padding(.horizontal, Theme.Space.l)
                    .transition(.opacity)
            }
            if panel.hasTaskControl && !plusOpen {
                PanelControlBanner(panel: panel)
                    .padding(.horizontal, Theme.Space.l)
                    .transition(.opacity)
            }
            menuAndBox
        }
        .animation(.easeOut(duration: 0.15), value: panel.mode)
        .animation(.easeOut(duration: 0.15), value: panel.injectionAlert)
        .animation(.easeOut(duration: 0.15), value: panel.controlTurn)
        .animation(.easeOut(duration: 0.18), value: panel.draft.isEmpty)
        .animation(.easeOut(duration: 0.15), value: shared)
        .animation(.easeOut(duration: 0.16), value: plusOpen)
        .animation(.easeOut(duration: 0.16), value: panel.attachments)
        .task(id: tab.id) { _ = await store.pageSelection() }
        .onChange(of: tab.url) { _, _ in Task { _ = await store.pageSelection() } }
        .onChange(of: open) { _, open in
            if open { Task { _ = await store.pageSelection() } }
        }
        // Typing "@" opens the add menu, whose tab rows attach another tab (Comet's @tab).
        .onChange(of: panel.draft) { old, new in
            guard new.count == old.count + 1, new.hasSuffix("@") else { return }
            let before = new.dropLast().last
            if before == nil || before!.isWhitespace, store.tabs.count > 1 { panel.openMenu = .plus }
        }
    }

    /// The add menu opens inside a darker card that also holds the box, so they read as one piece.
    private var menuAndBox: some View {
        VStack(spacing: Theme.Space.m) {
            if plusOpen {
                PanelPlusMenu(store: store, panel: panel, tab: tab)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            box
        }
        // The card reaches past the box on every side, so the box doesn't move when the menu opens.
        .background {
            if plusOpen {
                Self.outerShape.fill(Theme.window)
                    .overlay(Self.outerShape.strokeBorder(Theme.stroke))
                    .padding(-Theme.Space.s)
            }
        }
    }

    private static var outerShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: (Theme.Radius.base * 2.6).rounded(), style: .continuous)
    }

    /// Attachments, the text, and the controls along the bottom.
    private var box: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            if !panel.attachments.isEmpty {
                PanelAttachmentStrip(panel: panel)
                    .padding(.horizontal, Theme.Space.m)
                    .padding(.top, Theme.Space.m)
            }
            ZStack(alignment: .topLeading) {
                if panel.draft.isEmpty {
                    Text(placeholder)
                        .font(.ui(ComposerField.size))
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.leading, Theme.Space.xxs)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                ComposerField(
                    text: $panel.draft,
                    focusToken: panel.composerFocusToken,
                    isOpen: open,
                    reportedHeight: fieldHeight,
                    onHeight: { fieldHeight = $0 },
                    onSubmit: { store.sendPanelDraft() },
                    onPasteFiles: { panel.attach(urls: $0) },
                    onPasteImage: { image in
                        if let item = PanelAttachments.image(image, name: "Pasted image.jpg") { panel.attach([item]) }
                    },
                    onEscape: { if panel.openMenu != nil { panel.openMenu = nil; return true }; return false }
                )
                .frame(height: max(28, fieldHeight))
                .accessibilityLabel(placeholder)
            }
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .topLeading)
            .padding(.horizontal, Theme.Space.l + Theme.Space.xxs)
            .padding(.top, panel.attachments.isEmpty ? Theme.Space.l : Theme.Space.xxs)
            controls
                .padding(.horizontal, Theme.Space.m)
                .padding(.bottom, Theme.Space.m)
        }
        .background(Self.boxShape.fill(Theme.surfaceRaised))
        .overlay(Self.boxShape.strokeBorder(boxStroke, lineWidth: panel.mode == .computer && !dropTargeted ? 1.5 : 1))
        .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted, perform: drop)
    }

    /// + on the left; the model picker and send on the right.
    private var controls: some View {
        HStack(spacing: Theme.Space.s) {
            PanelRoundButton(symbol: plusOpen ? .x : .plus, help: plusOpen ? "Close" : "Add images, files, or this tab",
                             filled: plusOpen) {
                panel.openMenu = plusOpen ? nil : .plus
            }
            PanelModeToggle(panel: panel)
            Spacer(minLength: Theme.Space.xs)
            PanelModelButton(store: store, settings: settings, panel: panel)
            sendButton
        }
    }

    /// Computer mode draws the box in the text color, so the stronger mode is visible at a glance.
    private var boxStroke: Color {
        if dropTargeted { return Theme.accentInk }
        if panel.mode == .computer { return Theme.text }
        return panel.draft.isEmpty ? Theme.stroke : Theme.strokeStrong
    }

    private var sendButton: some View {
        let live = canSend || panel.busy
        return Button(action: panel.busy ? panel.stop : { panel.openMenu = nil; store.sendPanelDraft() }) {
            Icon(panel.busy ? .squareFill : .arrowUp, size: panel.busy ? 12 : 18)
                .foregroundStyle(live ? Theme.window : Theme.textTertiary)
                .frame(width: 40, height: 40)
                .background(sendShape.fill(live ? Theme.text : Theme.surfaceHover))
                .contentShape(sendShape)
        }
        .buttonStyle(.plain)
        .disabled(!panel.busy && !canSend)
        .help(panel.busy ? "Stop" : "Send (Return)")
        .accessibilityLabel(panel.busy ? "Stop" : "Send")
    }

    private var sendShape: AnyShape { Theme.Radius.base > 0 ? AnyShape(Circle()) : AnyShape(Theme.controlShape) }

    private var notice: some View {
        HStack(spacing: Theme.Space.s) {
            Icon(.triangleAlert, size: 13)
                .foregroundStyle(Theme.warning)
            Text(panel.attachmentNotice)
                .font(.ui(TypeScale.footnote))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(2)
            Spacer(minLength: 0)
            PanelChipButton(symbol: .x, help: "Dismiss") { panel.attachmentNotice = "" }
        }
        .padding(.horizontal, Theme.Space.l)
    }

    /// Files from Finder arrive as URLs; an image dragged out of a page arrives as image data.
    private func drop(_ providers: [NSItemProvider]) -> Bool {
        var handled = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                handled = true
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in panel.attach(urls: [url]) }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                handled = true
                let name = provider.suggestedName.map { "\($0).jpg" } ?? "Dropped image.jpg"
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let data else { return }
                    Task { @MainActor in
                        guard let image = NSImage(data: data), let item = PanelAttachments.image(image, name: name) else {
                            panel.attachmentNotice = "Couldn’t read that image."
                            return
                        }
                        panel.attach([item])
                    }
                }
            }
        }
        return handled
    }

    private var shared: Bool { panel.isSharing(tab) }

    /// The tab in view: favicon and title. Dim until shared; page content is sent only while it is.
    private var sharing: some View {
        HStack(spacing: 10) {
            if shared {
                tabIcon
                Text(sharingTitle)
                    .font(.ui(TypeScale.callout))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if !quotedSnippet.isEmpty {
                    PanelChipButton(symbol: .listX, help: "Remove selection", action: tab.clearQuotedSelection)
                }
                PanelChipButton(symbol: .x, help: "Stop sharing this tab", action: panel.stopSharing)
            } else {
                Button { panel.shareTab(tab) } label: {
                    HStack(spacing: 10) {
                        tabIcon.opacity(0.55)
                        Text(tab.displayTitle)
                            .font(.ui(TypeScale.callout))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .foregroundStyle(Theme.textTertiary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Share this tab: its text, selection, and a screenshot go with your next message")
                .accessibilityLabel("Share this tab with the assistant")
            }
            Spacer(minLength: 0)
        }
        .frame(height: 24)
    }

    private var tabIcon: some View {
        Group {
            if let icon = tab.favicon {
                Image(nsImage: icon).resizable().interpolation(.high).scaledToFit()
            } else {
                Icon(.globe, size: 16)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .frame(width: 20, height: 20)
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .accessibilityHidden(true)
    }

    private var quotedSnippet: String {
        guard !tab.isStartPage else { return "" }
        return tab.quotedSelection.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var sharingTitle: String {
        let title = tab.displayTitle
        guard !quotedSnippet.isEmpty else { return title }
        let short = quotedSnippet.count > 42 ? String(quotedSnippet.prefix(42)) + "…" : quotedSnippet
        return "\(title) · “\(short)”"
    }
}

/// A 36 pt round icon button for the composer row. `filled` is the pressed look of the open + menu.
struct PanelRoundButton: View {
    let symbol: Lucide
    let help: String
    var filled = false
    var isEnabled = true
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Icon(symbol, size: 20)
                .foregroundStyle(isEnabled ? (hovering || filled ? Theme.text : Theme.textSecondary) : Theme.textTertiary)
                .frame(width: 38, height: 38)
                .background(shape.fill(filled ? Theme.surfaceHover : (hovering && isEnabled ? Theme.surface : .clear)))
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }

    private var shape: AnyShape { Theme.Radius.base > 0 ? AnyShape(Circle()) : AnyShape(Theme.controlShape) }
}

/// Thumbnails for images and chips for files, each with a remove button on hover.
private struct PanelAttachmentStrip: View {
    @ObservedObject var panel: AssistantSession

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Space.s) {
                ForEach(panel.attachments) { item in
                    PanelAttachmentTile(item: item) { panel.removeAttachment(item.id) }
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

private struct PanelAttachmentTile: View {
    let item: PanelAttachment
    let remove: () -> Void
    @State private var hovering = false

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Theme.Radius.base, style: .continuous)
    }

    /// Round on rounded themes, square on square ones.
    private var removeShape: RoundedRectangle { RoundedRectangle(cornerRadius: Theme.Radius.base > 0 ? 9 : 0) }

    var body: some View {
        Group {
            if item.isImage {
                Group {
                    if let thumb = item.thumbnail {
                        Image(nsImage: thumb).resizable().interpolation(.high).scaledToFill()
                    } else {
                        Icon(.image, size: 20).foregroundStyle(Theme.textSecondary)
                    }
                }
                .frame(width: 56, height: 56)
                .clipShape(shape)
            } else {
                HStack(spacing: 10) {
                    Icon(.fileText, size: 20)
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 34, height: 34)
                        .background(Theme.controlShape.fill(Theme.surfaceHover))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name)
                            .font(.ui(TypeScale.footnote, .medium))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(item.typeLabel)
                            .font(.ui(TypeScale.caption))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .frame(maxWidth: 140, alignment: .leading)
                }
                .padding(.horizontal, 11)
                .frame(height: 56)
                .background(shape.fill(Theme.surface))
            }
        }
        .overlay(shape.strokeBorder(Theme.stroke))
        .overlay(alignment: .topTrailing) {
            Button(action: remove) {
                Icon(.x, size: 11)
                    .foregroundStyle(Theme.text)
                    .frame(width: 18, height: 18)
                    .background(removeShape.fill(hovering ? Theme.window : Theme.window.opacity(0.85)))
                    .overlay(removeShape.strokeBorder(hovering ? Theme.strokeStrong : Theme.stroke))
                    .contentShape(removeShape)
            }
            .buttonStyle(.plain)
            .offset(x: 5, y: -5)
            .help("Remove \(item.name)")
            .accessibilityLabel("Remove \(item.name)")
        }
        .padding(.top, 5)
        .padding(.trailing, 5)
        .onHover { hovering = $0 }
        .help(item.name)
    }
}
