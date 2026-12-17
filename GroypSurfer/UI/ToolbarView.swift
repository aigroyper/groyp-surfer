import SwiftUI

struct ToolbarView: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    @ObservedObject var downloads: DownloadManager
    @ObservedObject private var sidePanel = SidePanelPrefs.shared

    private var onPage: Bool { !tab.isStartPage && tab.internalPage == nil }

    var body: some View {
        HStack(spacing: 4) {
            // Back from a browser page (Settings, History, Downloads) returns to the page it covers.
            ChromeButton(symbol: .chevronLeft, help: "Back (⌘[)",
                         isEnabled: tab.canGoBack || (tab.internalPage != nil && !tab.isStartPage)) {
                tab.internalPage != nil ? store.closeInternalPage() : tab.goBack()
            }
            .historyMenu(store: store, tab: tab, forward: false)
            ChromeButton(symbol: .chevronRight, help: "Forward (⌘])", isEnabled: tab.canGoForward) { tab.goForward() }
                .historyMenu(store: store, tab: tab, forward: true)
            ChromeButton(symbol: tab.isLoading ? .x : .rotateCw,
                         help: tab.isLoading ? "Stop (⌘.)" : "Reload (⌘R)",
                         isEnabled: !tab.isStartPage && tab.internalPage == nil) {
                tab.isLoading ? tab.stop() : tab.reload()
            }
            AddressBar(store: store, tab: tab)
                .padding(.horizontal, 8)
            if onPage, store.settings.showShieldsButton, let url = tab.displayURL, SiteHost.key(for: url) != nil {
                ShieldsButton(store: store, tab: tab, url: url)
            }
            if onPage {
                ChromeButton(symbol: .link, help: "Copy link (⇧⌘C)") { store.copyPageLink() }
            }
            if let bookmarks = store.bookmarks, onPage {
                BookmarkButton(store: store, tab: tab, bookmarks: bookmarks)
            }
            DownloadsButton(store: store, downloads: downloads)
            ExtensionToolbarItems(store: store, tab: tab)
            ToolbarDivider()
            RecordingToolbarButton(store: store)
            if tab.isSharingScreen {
                StopSharingButton(tab: tab)
            }
            if onPage, tab.isShowingPDF || tab.pdfMarkup != nil {
                ChromeButton(symbol: .highlighter, help: tab.pdfMarkup != nil ? "Close Annotate" : "Annotate this PDF") {
                    store.togglePDFMarkup()
                }
            }
            if onPage, tab.readerAvailable || tab.readerArticle != nil {
                ChromeButton(symbol: tab.readerArticle != nil ? .bookOpenCheck : .bookOpenText,
                             help: tab.readerArticle != nil ? "Hide Reader (⇧⌘R)" : "Show Reader (⇧⌘R)") {
                    store.toggleReader()
                }
            }
            BrowserMenuButton(store: store, tab: tab)
            if sidePanel.showButton {
                SidePanelButton(store: store)
            }
            AskButton(store: store)
                .padding(.leading, 4)
        }
        .padding(.horizontal, 10)
        .frame(height: theme.toolbarHeight)
        .background(theme.chrome)
        .overlay(alignment: .bottom) {
            LoadingLine(progress: tab.progress, isLoading: tab.isLoading && !tab.mainFramePainted)
        }
    }
}

/// Shown while the page shares the screen or a window. Click to stop, as in Chrome.
private struct StopSharingButton: View {
    @Environment(\.theme) private var theme
    @ObservedObject var tab: BrowserTab
    @State private var hovering = false

    var body: some View {
        Button {
            ScreenSharing.stop(tab.webView) { tab.isSharingScreen = ScreenSharing.isSharing(tab.webView) }
        } label: {
            HStack(spacing: 5) {
                Icon(.monitorUp, size: 13)
                Text("Stop sharing").font(theme.ui(TypeScale.footnote, .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(theme.controlShape.fill(theme.danger.opacity(hovering ? 1 : 0.85)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("This page is sharing your screen. Click to stop.")
        .accessibilityLabel("Stop sharing your screen")
        .padding(.horizontal, 2)
    }
}

/// A short vertical hairline between toolbar button groups.
private struct ToolbarDivider: View {
    @Environment(\.theme) private var theme
    var body: some View {
        Rectangle().fill(theme.stroke).frame(width: 1, height: 18).padding(.horizontal, 4)
    }
}

/// Star beside the address bar. Filled when the page is bookmarked.
private struct BookmarkButton: View {
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    @ObservedObject var bookmarks: BookmarkStore

    var body: some View {
        let saved = bookmarks.contains(tab.url ?? tab.displayURL)
        ChromeButton(symbol: saved ? .starFill : .star,
                     help: saved ? "Edit bookmark (⌘D)" : "Bookmark this tab (⌘D)",
                     isEnabled: SessionStore.sanitize(tab.url ?? tab.displayURL) != nil) {
            store.toggleBookmark()
        }
        .windowPopup(isPresented: Binding(
            get: { store.bookmarkEditorURL != nil },
            set: { if !$0 { store.bookmarkEditorURL = nil } }
        ), alignment: .trailing) {
            if let url = store.bookmarkEditorURL {
                BookmarkBubble(store: store, bookmarks: bookmarks, url: url)
            }
        }
    }
}

/// Thin glowing progress line along the bottom edge of the toolbar.
private struct LoadingLine: View {
    @Environment(\.theme) private var theme
    let progress: Double
    let isLoading: Bool

    var body: some View {
        GeometryReader { geo in
            Rectangle()
                .fill(theme.glow)
                .frame(width: max(0, geo.size.width * progress), height: 2)
                .shadow(color: theme.accentInkMuted.opacity(0.4), radius: 3)
                .opacity(isLoading ? 1 : 0)
                .animation(.easeOut(duration: 0.25), value: progress)
                .animation(.easeOut(duration: 0.4).delay(isLoading ? 0 : 0.2), value: isLoading)
        }
        .frame(height: 2)
        .allowsHitTesting(false)
    }
}

struct AddressBar: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    @State private var text = ""
    @FocusState private var focused: Bool
    /// The inline completion on screen: what was typed and the full address shown.
    @State private var inlineCompleted: (base: String, full: String)?
    @State private var hovering = false

    private var classification: AddressInput { InputClassifier.classify(inlineCompleted?.full ?? text) }

    var body: some View {
        HStack(spacing: 8) {
            if let page = store.internalPage, !(focused && text != displayText) {
                Icon(page.symbol, size: 15).foregroundStyle(theme.textSecondary)
                    .frame(width: 16)
                    .help("Groyp Surfer page")
            } else if showsLeadingIcon {
                leadingIcon
                    .frame(width: 16)
            }
            TextField("Search or enter an address", text: $text)
                .textFieldStyle(.plain)
                .font(theme.dataMono(TypeScale.callout))
                .foregroundStyle(theme.text)
                .focused($focused)
                .onSubmit(submit)
                .onKeyPress(.downArrow) { moveSuggestion(1); return .handled }
                .onKeyPress(.upArrow) { moveSuggestion(-1); return .handled }
                // Delete removes the selected completion. The typed text is unchanged, so no onChange runs.
                .onKeyPress(.delete) { inlineCompleted = nil; return .ignored }
                .onKeyPress(.deleteForward) { inlineCompleted = nil; return .ignored }
                .onExitCommand {
                    text = displayText
                    focused = false
                    tab.webView.window?.makeFirstResponder(tab.webView)
                }
                .autocorrectionDisabled()
            if focused, let hint = submitHint {
                Text(hint)
                    .font(theme.ui(TypeScale.caption, .medium))
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(theme.controlShape.fill(theme.surface))
                    .overlay(theme.controlShape.strokeBorder(theme.stroke))
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: theme.fieldHeight)
        // A quiet field with a hairline edge; it lifts a step on hover, and glows softly in the
        // accent while editing.
        .background(
            theme.controlShape
                .fill(focused ? theme.surfaceRaised : (hovering ? theme.surfaceHover : theme.surface))
        )
        .overlay(
            theme.controlShape
                .strokeBorder(focused ? AnyShapeStyle(theme.accentInk.opacity(0.75))
                                      : AnyShapeStyle(hovering ? theme.strokeStrong : theme.stroke),
                              lineWidth: 1)
        )
        .shadow(color: focused ? theme.accentInk.opacity(0.28) : .clear, radius: 8)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { focused = true }
        .onAppear {
            text = restingText
            AddressFieldMenu.install()
        }
        .onChange(of: tab.id) { _, _ in text = restingText }
        .onChange(of: tab.displayURL) { _, _ in if !focused { text = idleText } }
        .onChange(of: store.internalPage) { _, _ in if !focused { text = idleText } }
        .onChange(of: text) { old, value in
            store.addressDraft = value
            store.suggestionIndex = -1
            inlineCompleted = nil
            // Only typing at the end completes. Deleting, or editing in the middle, does not.
            if focused, value.count > old.count, value.hasPrefix(old) {
                DispatchQueue.main.async { applyInlineCompletion(typed: value) }
            }
        }
        .onChange(of: focused) { _, isFocused in
            store.addressFocused = isFocused
            if isFocused { AddressFieldMenu.focusedStore = store }
            if !isFocused {
                store.suggestionIndex = -1
                if text.isEmpty || store.internalPage != nil || text == displayText { text = idleText }
            } else {
                if text == idleText { text = displayText }
                store.addressDraft = text
            }
        }
        .onChange(of: store.addressFocusToken) { _, _ in focused = true }
        .onChange(of: store.addressRevertToken) { _, _ in text = restingText }
        .onChange(of: store.addressFocused) { _, isFocused in
            if !isFocused { focused = false }
        }
        .animation(.easeOut(duration: 0.15), value: focused)
    }

    /// What the idle field shows: just the host (without "www."), as Chrome elides the address.
    /// Focusing the field brings back the full address. Hosts keep their punycode form when
    /// `HostDisplay` would show it, so lookalike domains stay visible.
    /// With "Always Show Full URLs" (the field's right-click menu) the whole address stays.
    private var idleText: String {
        guard store.internalPage == nil, let url = tab.displayURL else { return displayText }
        return Self.idleText(full: displayText, url: url, showFullURLs: store.settings.showFullURLs)
    }

    static func idleText(full: String, url: URL, showFullURLs: Bool) -> String {
        guard !showFullURLs, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return full }
        guard let host = URLComponents(string: full)?.host, !host.isEmpty else { return full }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private var restingText: String { focused ? displayText : idleText }

    private var displayText: String {
        if let page = store.internalPage { return page.url.absoluteString }
        guard let url = tab.displayURL else { return "" }
        return HostDisplay.string(for: url)
    }

    private func moveSuggestion(_ delta: Int) {
        let count = store.historySuggestions().count
        guard count > 0 else { return }
        if store.suggestionIndex < 0 {
            store.suggestionIndex = delta > 0 ? 0 : count - 1
        } else {
            store.suggestionIndex = min(count - 1, max(0, store.suggestionIndex + delta))
        }
    }

    /// The window's field editor while it is editing this address field.
    private var fieldEditor: NSTextView? {
        guard focused, let editor = store.window?.firstResponder as? NSTextView, editor.isFieldEditor else { return nil }
        return editor
    }

    /// Fills in the rest of the best match after the caret and selects it, so the next key
    /// replaces it and Return accepts it (Chrome's inline autocomplete).
    private func applyInlineCompletion(typed: String) {
        guard focused, text == typed, let editor = fieldEditor, editor.string == typed,
              editor.selectedRange() == NSRange(location: (typed as NSString).length, length: 0),
              let tail = store.inlineCompletion(for: typed) else { return }
        editor.string = typed + tail
        inlineCompleted = (typed, typed + tail)
        editor.setSelectedRange(NSRange(location: (typed as NSString).length, length: (tail as NSString).length))
    }

    private func submit() {
        // An inline completion lives only in the field editor until editing ends.
        // The field editor is gone by the time Return reaches here, so the completion is kept aside.
        if let completed = inlineCompleted, completed.base == text { text = completed.full }
        inlineCompleted = nil
        let suggestions = store.historySuggestions()
        if suggestions.indices.contains(store.suggestionIndex) {
            store.chooseSuggestion(suggestions[store.suggestionIndex])
            text = suggestions[store.suggestionIndex].url.absoluteString
            focused = false
            return
        }
        let input = store.submitAddress(text)
        if case .rejected = input { return } // keep the text so the user can fix it
        if case .empty = input { return }
        focused = false
    }

    private var siteSearch: SiteSearch? { SiteSearch.match(text, in: store.settings.siteSearches)?.search }

    private var submitHint: String? {
        guard text != displayText else { return nil }
        if let siteSearch { return "↩ Search \(siteSearch.name)" }
        switch classification {
        case .navigate: return "↩ Open"
        case .localFile: return "↩ Open File"
        case .prompt: return "↩ Search \(store.searchEngine.label)"
        case .rejected: return "Blocked"
        case .empty: return nil
        }
    }

    /// Empty new-tab field has no mark. A web page shows the site info button.
    private var showsLeadingIcon: Bool {
        if focused && text != displayText {
            if case .empty = classification { return false }
            return true
        }
        return tab.displayURL != nil
    }

    @ViewBuilder private var leadingIcon: some View {
        if focused && text != displayText {
            if siteSearch != nil {
                Icon(.search, size: 15).foregroundStyle(theme.text)
            } else {
            switch classification {
            case .prompt: Icon(.search, size: 15).foregroundStyle(theme.textTertiary)
            case .navigate: Icon(.globe, size: 15).foregroundStyle(theme.textSecondary)
            case .localFile: Icon(.file, size: 15).foregroundStyle(theme.textSecondary)
            case .rejected: Icon(.hand, size: 15).foregroundStyle(theme.danger)
            case .empty: EmptyView()
            }
            }
        } else if let url = tab.displayURL {
            if SiteHost.key(for: url) != nil {
                SiteInfoButton(store: store, tab: tab, url: url)
            } else if tab.loadError?.isSecurityError == true {
                Icon(.shieldOff, size: 15).foregroundStyle(theme.danger)
                    .help("Connection blocked")
            } else {
                Icon(.globe, size: 15).foregroundStyle(theme.textSecondary)
            }
        }
    }
}

/// Small HUD brackets just outside each corner of a focused field.
struct CornerTicks: View {
    @Environment(\.theme) private var theme
    var length: CGFloat = 6
    var inset: CGFloat = -3

    var body: some View {
        // Corner brackets belong to the square look; rounded themes skip them.
        if theme.radius.base == 0 { ticks }
    }

    private var ticks: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height, l = length, i = inset
            Path { p in
                p.move(to: CGPoint(x: i, y: i + l)); p.addLine(to: CGPoint(x: i, y: i)); p.addLine(to: CGPoint(x: i + l, y: i))
                p.move(to: CGPoint(x: w - i - l, y: i)); p.addLine(to: CGPoint(x: w - i, y: i)); p.addLine(to: CGPoint(x: w - i, y: i + l))
                p.move(to: CGPoint(x: w - i, y: h - i - l)); p.addLine(to: CGPoint(x: w - i, y: h - i)); p.addLine(to: CGPoint(x: w - i - l, y: h - i))
                p.move(to: CGPoint(x: i + l, y: h - i)); p.addLine(to: CGPoint(x: i, y: h - i)); p.addLine(to: CGPoint(x: i, y: h - i - l))
            }
            .stroke(theme.text, lineWidth: 1)
        }
        .accessibilityHidden(true)
    }
}

/// The privacy button: a shield with the number of ads and trackers blocked on this page.
/// Opens the site's Shields and permissions (the same panel as the site information button).
struct ShieldsButton: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    let url: URL
    @State private var showing = false
    @State private var hovering = false

    /// What the button shows after the shield: a count, "99+", or nothing.
    static func countText(_ count: Int, showsCount: Bool, blocking: Bool) -> String? {
        guard showsCount, blocking, count > 0 else { return nil }
        return count > 99 ? "99+" : "\(count)"
    }

    var body: some View {
        let blocking = store.blocksAds(on: tab)
        let count = Self.countText(tab.blockedCount, showsCount: store.settings.shieldsShowCount, blocking: blocking)
        Button { showing.toggle() } label: {
            HStack(spacing: 3) {
                Icon(blocking ? .shield : .shieldOff, size: 15)
                if let count {
                    Text(count)
                        .font(theme.dataMono(10.5, .semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .foregroundStyle(blocking ? (hovering || showing ? theme.text : theme.textSecondary) : theme.textTertiary)
            .padding(.horizontal, count == nil ? 0 : 5)
            .frame(minWidth: 28, minHeight: 28)
            .background(theme.controlShape.fill(hovering || showing ? theme.surfaceRaised : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(blocking ? "Blocking trackers and ads on this site" : "Blocking is off for this site")
        .accessibilityLabel(count.map { "Privacy, \($0) blocked on this page" } ?? "Privacy")
        .windowPopup(isPresented: $showing, alignment: .trailing) {
            if let host = SiteHost.key(for: url) {
                SiteInfoPanel(store: store, tab: tab, sites: store.siteSettings, host: host,
                              connection: SiteConnection.of(url: url, hasOnlySecureContent: tab.hasOnlySecureContent,
                                                            isLoading: tab.isLoading,
                                                            securityError: tab.loadError?.isSecurityError == true)) {
                    showing = false
                }
            }
        }
    }
}
