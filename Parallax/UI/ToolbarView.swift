import SwiftUI

struct ToolbarView: View {
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    @ObservedObject var downloads: DownloadManager

    var body: some View {
        HStack(spacing: 4) {
            // Back from a browser page (Settings, History, Downloads) returns to the page it covers.
            ChromeButton(symbol: "chevron.left", help: "Back (⌘[)",
                         isEnabled: tab.canGoBack || (tab.internalPage != nil && !tab.isStartPage)) {
                tab.internalPage != nil ? store.closeInternalPage() : tab.goBack()
            }
            .historyMenu(store: store, tab: tab, forward: false)
            ChromeButton(symbol: "chevron.right", help: "Forward (⌘])", isEnabled: tab.canGoForward) { tab.goForward() }
                .historyMenu(store: store, tab: tab, forward: true)
            ChromeButton(symbol: tab.isLoading ? "xmark" : "arrow.clockwise",
                         help: tab.isLoading ? "Stop (⌘.)" : "Reload (⌘R)",
                         isEnabled: !tab.isStartPage && tab.internalPage == nil) {
                tab.isLoading ? tab.stop() : tab.reload()
            }
            AddressBar(store: store, tab: tab)
                .padding(.horizontal, 8)
            if !tab.isStartPage, tab.internalPage == nil, tab.readerAvailable || tab.readerArticle != nil {
                ChromeButton(symbol: tab.readerArticle != nil ? "doc.plaintext.fill" : "doc.plaintext",
                             help: tab.readerArticle != nil ? "Hide Reader (⇧⌘R)" : "Show Reader (⇧⌘R)") {
                    store.toggleReader()
                }
            }
            if let bookmarks = store.bookmarks, !tab.isStartPage, tab.internalPage == nil {
                BookmarkButton(store: store, tab: tab, bookmarks: bookmarks)
            }
            if !tab.isStartPage && tab.internalPage == nil && PasswordAssist.searchTerm(for: tab.displayURL) != nil {
                PasswordsButton(store: store, tab: tab)
            }
            DownloadsButton(store: store, downloads: downloads)
            // A neutral mark: the column may be Grok Build, Claude Code, or a local model.
            ChromeButton(symbol: "sparkles",
                         help: store.settings.assistantPanelOpen ? "Collapse assistant (⌥⌘G)" : "Assistant (⌥⌘G)") {
                store.toggleAssistantPanel()
            }
            .overlay(alignment: .bottom) {
                if store.settings.assistantPanelOpen {
                    Rectangle().fill(Theme.glow).frame(width: 14, height: 2)
                }
            }
            BrowserMenuButton(store: store, tab: tab)
        }
        .padding(.horizontal, 10)
        .frame(height: 44)
        .background(Theme.chrome)
        .overlay(alignment: .bottom) {
            LoadingLine(progress: tab.progress, isLoading: tab.isLoading && !tab.mainFramePainted)
        }
    }
}

/// Star beside the address bar. Filled when the page is bookmarked.
private struct BookmarkButton: View {
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    @ObservedObject var bookmarks: BookmarkStore

    var body: some View {
        let saved = bookmarks.contains(tab.url ?? tab.displayURL)
        ChromeButton(symbol: saved ? "star.fill" : "star",
                     help: saved ? "Edit bookmark (⌘D)" : "Bookmark this tab (⌘D)",
                     isEnabled: SessionStore.sanitize(tab.url ?? tab.displayURL) != nil) {
            store.toggleBookmark()
        }
        .popover(isPresented: Binding(
            get: { store.bookmarkEditorURL != nil },
            set: { if !$0 { store.bookmarkEditorURL = nil } }
        ), arrowEdge: .bottom) {
            if let url = store.bookmarkEditorURL {
                BookmarkBubble(store: store, bookmarks: bookmarks, url: url)
            }
        }
    }
}

/// Thin glowing progress line along the bottom edge of the toolbar.
private struct LoadingLine: View {
    let progress: Double
    let isLoading: Bool

    var body: some View {
        GeometryReader { geo in
            Rectangle()
                .fill(Theme.glow)
                .frame(width: max(0, geo.size.width * progress), height: 2)
                .shadow(color: Theme.accentInkMuted.opacity(0.4), radius: 3)
                .opacity(isLoading ? 1 : 0)
                .animation(.easeOut(duration: 0.25), value: progress)
                .animation(.easeOut(duration: 0.4).delay(isLoading ? 0 : 0.2), value: isLoading)
        }
        .frame(height: 2)
        .allowsHitTesting(false)
    }
}

struct AddressBar: View {
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    @State private var text = ""
    @FocusState private var focused: Bool
    /// The inline completion on screen: what was typed and the full address shown.
    @State private var inlineCompleted: (base: String, full: String)?

    private var classification: AddressInput { InputClassifier.classify(inlineCompleted?.full ?? text) }

    var body: some View {
        HStack(spacing: 8) {
            if let page = store.internalPage, !(focused && text != displayText) {
                Image(systemName: page.symbol).foregroundStyle(Theme.textSecondary)
                    .frame(width: 16)
                    .help("Parallax page")
            } else if showsLeadingIcon {
                leadingIcon
                    .frame(width: 16)
            }
            TextField("Enter an address", text: $text)
                .textFieldStyle(.plain)
                .font(.dataMono(TypeScale.footnote))
                .foregroundStyle(Theme.text)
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
                    .spaceLabel(9.5, tracking: 1.6)
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .overlay(Rectangle().strokeBorder(Theme.strokeStrong))
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(
            Rectangle()
                .fill(focused ? Theme.surface : Theme.surface.opacity(0.6))
        )
        .overlay(
            Rectangle()
                .strokeBorder(focused ? Theme.text.opacity(0.85) : Theme.stroke, lineWidth: 1)
        )
        .overlay { if focused { CornerTicks().allowsHitTesting(false) } }
        .shadow(color: focused ? Theme.accentInk.opacity(0.10) : .clear, radius: 8)
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
        .onAppear {
            text = displayText
            AddressFieldMenu.install()
        }
        .onChange(of: tab.id) { _, _ in text = displayText }
        .onChange(of: tab.displayURL) { _, _ in if !focused { text = displayText } }
        .onChange(of: store.internalPage) { _, _ in if !focused { text = displayText } }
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
                if text.isEmpty || store.internalPage != nil { text = displayText }
            } else {
                store.addressDraft = text
            }
        }
        .onChange(of: store.addressFocusToken) { _, _ in focused = true }
        .onChange(of: store.addressRevertToken) { _, _ in text = displayText }
        .onChange(of: store.addressFocused) { _, isFocused in
            if !isFocused { focused = false }
        }
        .animation(.easeOut(duration: 0.15), value: focused)
    }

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
        case .prompt: return "↩ Search \(store.settings.searchEngine.label)"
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
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.text)
            } else {
            switch classification {
            case .prompt: Image(systemName: "magnifyingglass").foregroundStyle(Theme.textTertiary)
            case .navigate: Image(systemName: "globe").foregroundStyle(Theme.textSecondary)
            case .rejected: Image(systemName: "hand.raised.fill").foregroundStyle(Theme.danger)
            case .empty: EmptyView()
            }
            }
        } else if let url = tab.displayURL {
            if SiteHost.key(for: url) != nil {
                SiteInfoButton(store: store, tab: tab, url: url)
            } else if tab.loadError?.isSecurityError == true {
                Image(systemName: "lock.slash.fill").foregroundStyle(Theme.danger)
                    .help("Connection blocked")
            } else {
                Image(systemName: "globe").foregroundStyle(Theme.textSecondary)
            }
        }
    }
}

/// Small HUD brackets just outside each corner of a focused field.
struct CornerTicks: View {
    var length: CGFloat = 6
    var inset: CGFloat = -3

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height, l = length, i = inset
            Path { p in
                p.move(to: CGPoint(x: i, y: i + l)); p.addLine(to: CGPoint(x: i, y: i)); p.addLine(to: CGPoint(x: i + l, y: i))
                p.move(to: CGPoint(x: w - i - l, y: i)); p.addLine(to: CGPoint(x: w - i, y: i)); p.addLine(to: CGPoint(x: w - i, y: i + l))
                p.move(to: CGPoint(x: w - i, y: h - i - l)); p.addLine(to: CGPoint(x: w - i, y: h - i)); p.addLine(to: CGPoint(x: w - i - l, y: h - i))
                p.move(to: CGPoint(x: i + l, y: h - i)); p.addLine(to: CGPoint(x: i, y: h - i)); p.addLine(to: CGPoint(x: i, y: h - i - l))
            }
            .stroke(Theme.text, lineWidth: 1)
        }
        .accessibilityHidden(true)
    }
}
