import SwiftUI
import AppKit

struct BrowserWindowView: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject private var sidePanel = SidePanel.shared
    @ObservedObject private var sidePanelPrefs = SidePanelPrefs.shared
    @ObservedObject private var siteMapPrefs = SiteMapPrefs.shared
    /// Below this the assistant column floats over the page instead of pushing it aside.
    static let minimumPageWidth: CGFloat = 480
    /// Where the tabs are drawn (Settings ▸ Appearance), followed live from the profile's settings.
    @State private var placement: TabPlacement
    @State private var railCollapsed: Bool

    init(store: TabStore) {
        self.store = store
        _placement = State(initialValue: store.settings.tabPlacement)
        _railCollapsed = State(initialValue: store.settings.tabRailCollapsed)
    }

    private var side: Bool { placement == .side }

    var body: some View {
        // The rail and the strip trade places around one page column, so the page keeps its
        // identity when the placement changes.
        HStack(spacing: 0) {
            if side {
                TabRailView(store: store, collapsed: railCollapsed)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            VStack(spacing: 0) {
            if !side {
                TabBarView(store: store)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if let tab = store.selectedTab {
                // The toolbar, page and assistant sit in one rounded frame, inset from the window edge.
                VStack(spacing: 0) {
                    ToolbarView(store: store, tab: tab, downloads: store.downloads)
                        // Beside the rail the toolbar is the top of the window: it moves it.
                        .modifier(ToolbarWindowDrag(enabled: side) { store.window })
                        .zIndex(2)
                    if let bookmarks = store.bookmarks {
                        BookmarksBarSlot(store: store, settings: store.settings, bookmarks: bookmarks)
                    }
                    Rectangle().fill(theme.stroke).frame(height: 1)
                    // One ZStack in both modes, so the web container keeps its identity when the layout
                    // switches. Wide windows dock the column beside the page; narrow ones float it over
                    // the page so the page never drops below `minimumPageWidth`.
                    GeometryReader { geo in
                        let panelShown = store.assistantPanelOpen && !store.isSettingsVisible && !store.isAssistantPageVisible
                        let panelWidth = AssistantPanel.outerWidth(store.settings)
                        let docked = panelShown && geo.size.width - panelWidth >= Self.minimumPageWidth
                        // The side panel sits left of the assistant column, and docks only if the page still fits.
                        let sidePanelShown = sidePanel.isShown(in: store) && !store.isSettingsVisible && !store.isAssistantPageVisible
                        let sidePanelWidth = SidePanelColumn.outerWidth(sidePanelPrefs)
                        let assistantRoom = panelShown ? panelWidth : 0
                        let sidePanelDocked = sidePanelShown && geo.size.width - (docked ? panelWidth : 0) - sidePanelWidth >= Self.minimumPageWidth
                        // The Site Map column sits left of both, and docks only if they are docked too and the page still fits.
                        let siteMapShown = store.isSiteMapShown
                        let siteMapWidth = SiteMapColumn.outerWidth(siteMapPrefs)
                        let sidePanelRoom = sidePanelShown ? sidePanelWidth : 0
                        let siteMapDocked = siteMapShown && (!panelShown || docked) && (!sidePanelShown || sidePanelDocked)
                            && geo.size.width - assistantRoom - sidePanelRoom - siteMapWidth >= Self.minimumPageWidth
                        let pageInset = (docked ? panelWidth : 0) + (sidePanelDocked ? sidePanelWidth : 0) + (siteMapDocked ? siteMapWidth : 0)
                        ZStack(alignment: .trailing) {
                            SplitPageArea(store: store, focused: tab)
                                .overlay {
                                    ZStack {
                                        if store.agentGlowVisible {
                                            AgentWindowGlow()
                                        }
                                    }
                                    .animation(.easeInOut(duration: 0.3), value: store.agentGlowVisible)
                                    .allowsHitTesting(false)
                                }
                                .overlay(alignment: .topTrailing) {
                                    PasswordSavePromptView(store: store, tab: tab)
                                }
                                .padding(.trailing, pageInset)
                            // The docked cards' gaps take the window's color, like the bezel around the frame.
                            if pageInset > 0 {
                                theme.window.frame(width: pageInset)
                            }
                            SiteMapColumn(store: store, prefs: siteMapPrefs, open: siteMapShown,
                                          available: geo.size.width - assistantRoom - sidePanelRoom)
                                .shadow(color: .black.opacity(siteMapShown && !siteMapDocked ? 0.35 : 0), radius: 18, x: -4)
                                .padding(.trailing, assistantRoom + sidePanelRoom)
                            SidePanelColumn(overlay: sidePanel, prefs: sidePanelPrefs, open: sidePanelShown,
                                       available: geo.size.width - assistantRoom)
                                .shadow(color: .black.opacity(sidePanelShown && !sidePanelDocked ? 0.35 : 0), radius: 18, x: -4)
                                .padding(.trailing, assistantRoom)
                            AssistantPanel(store: store, tab: tab,
                                           hidden: store.isSettingsVisible || store.isAssistantPageVisible,
                                           available: geo.size.width)
                                // Each column task is its own session; showing another one rebuilds the column.
                                .id(store.assistant.taskKey)
                                .shadow(color: .black.opacity(panelShown && !docked ? 0.35 : 0), radius: 18, x: -4)
                        }
                    }
                    .animation(.easeOut(duration: 0.18), value: store.assistantPanelOpen)
                    .animation(.easeOut(duration: 0.18), value: store.isSettingsVisible)
                    .animation(.easeOut(duration: 0.18), value: sidePanel.isShown(in: store))
                    .animation(.easeOut(duration: 0.18), value: store.isSiteMapOpen)
                }
                .background(theme.chrome)
                .clipShape(theme.frameShape)
                .overlay(theme.frameShape.strokeBorder(theme.stroke).allowsHitTesting(false))
                // Beside the rail the frame starts at the rail's edge and rises to the top of the window.
                .padding(.leading, side ? 0 : Theme.frameInset)
                .padding(.trailing, Theme.frameInset)
                .padding(.top, side ? Theme.frameInset : 0)
                .padding(.bottom, Theme.frameInset)
            }
            }
        }
        .onReceive(store.settings.$tabPlacement.removeDuplicates()) { value in
            guard value != placement else { return }
            store.hoverTab(nil, frame: .zero)
            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { placement = value }
        }
        .onReceive(store.settings.$tabRailCollapsed.removeDuplicates()) { value in
            guard value != railCollapsed else { return }
            store.hoverTab(nil, frame: .zero)
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { railCollapsed = value }
        }
        .background(theme.window)
        .ignoresSafeArea(.container, edges: .top)
        .background(WindowConfigurator(store: store))
        .overlay {
            if store.isClearDataVisible {
                ClearBrowsingDataSheet(store: store)
            }
        }
        .overlay {
            if let target = store.bookmarkEdit, let bookmarks = store.bookmarks {
                BookmarkEditSheet(store: store, bookmarks: bookmarks, target: target)
                    .id(target.id)
            }
        }
        // The tab's frame is in window coordinates, so the card's layer ignores the title-bar
        // safe area too; otherwise it lands a title bar's height below the tab.
        .overlay(alignment: .topLeading) {
            GeometryReader { geo in
                if let card = store.hoverCard, let tab = store.tabs.first(where: { $0.id == card.id }) {
                    let origin = side ? TabHoverCard.origin(beside: card.frame, in: geo.size)
                                      : TabHoverCard.origin(below: card.frame, in: geo.size)
                    TabHoverCard(tab: tab, isSelected: tab.id == store.selectedID)
                        .offset(x: origin.x, y: origin.y)
                        .transition(.opacity)
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
        .animation(.easeOut(duration: 0.12), value: store.hoverCard?.id)
        // Hidden tabs, shown while the pointer rests on their button. Window coordinates, like the hover card.
        .overlay(alignment: .topLeading) {
            GeometryReader { geo in
                if store.hiddenTabsPeek && !store.isHiddenTabsVisible {
                    let origin = HiddenTabsPeek.origin(below: store.hideButtonFrame, in: geo.size)
                    HiddenTabsPeek(store: store)
                        .offset(x: origin.x, y: origin.y)
                        .transition(.opacity)
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
        .animation(.easeOut(duration: 0.12), value: store.hiddenTabsPeek)
        .overlay(alignment: .bottom) {
            NoticeView(store: store)
                .padding(.bottom, 18)
        }
        .overlay { FirstRunGate(store: store) }
    }
}

/// Soft rim around the page (white on dark, ink on light). It stays inside the content area, so the address field and the assistant column stay clear.
private struct AgentWindowGlow: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bright = false

    var body: some View {
        ZStack {
            Rectangle()
                .strokeBorder(theme.agentGlow, lineWidth: 28)
                .blur(radius: 18)
                .opacity(0.55)
            Rectangle()
                .strokeBorder(theme.agentGlow, lineWidth: 12)
                .blur(radius: 7)
                .opacity(0.8)
            Rectangle()
                .strokeBorder(theme.agentGlow.opacity(0.95), lineWidth: 1.5)
        }
        .opacity(reduceMotion ? 0.85 : (bright ? 1 : 0.6))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1).repeatForever(autoreverses: true)) {
                bright = true
            }
        }
    }
}

/// The page itself plus whatever overlays the tab currently needs. In a split view there is
/// one per pane, and only the focused pane (`focused`) carries the window-wide overlays.
struct ContentArea: View {
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    var focused: Bool = true

    var body: some View {
        ZStack(alignment: .topTrailing) {
            WebContainer(webView: tab.webView, attached: !tab.coveringWithStartPage)
                .id("web") // one container; web views are swapped inside it
                .overlay { LinkStatusBubble(tab: tab) }

            if let article = tab.readerArticle, tab.internalPage == nil, !tab.isStartPage {
                ReaderOverlay(store: store, tab: tab, article: article, settings: store.settings)
                    .transition(.opacity)
            }

            if let markup = tab.pdfMarkup, tab.internalPage == nil, !tab.isStartPage {
                PDFMarkupOverlay(store: store, tab: tab, session: markup)
            }

            Group {
                if tab.isStartPage {
                    StartPageView(store: store, settings: store.settings)
                        .transition(.opacity)
                } else if let error = tab.loadError {
                    ErrorPageView(error: error, tab: tab, store: store)
                        .transition(.opacity)
                }
            }

            if store.isTor {
                TorConnectionCard(store: store, tab: tab)
            }

            VStack(alignment: .trailing, spacing: 10) {
                if focused && store.isFindBarVisible && !tab.isStartPage {
                    FindBarView(store: store, tab: tab)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .padding(12)

            switch tab.internalPage {
            case .settings:
                SettingsPage(store: store)
                    .transition(.opacity)
            case .history:
                HistoryPage(store: store)
                    .transition(.opacity)
            case .downloads:
                DownloadsPage(store: store, downloads: store.downloads)
                    .transition(.opacity)
            case .bookmarks:
                BookmarksPage(store: store)
                    .transition(.opacity)
            case .profiles:
                if let app = store.app {
                    ProfilesPage(store: store, app: app, profiles: app.profiles)
                        .transition(.opacity)
                }
            case .taskManager:
                TaskManagerPage(store: store)
                    .transition(.opacity)
            case .extensions:
                ExtensionsPage(store: store)
                    .transition(.opacity)
            case .notes:
                NotesPage(store: store, tab: tab)
                    .transition(.opacity)
            case .markdownFile(let url):
                MarkdownFilePage(store: store, tab: tab, url: url)
                    .id(url)
                    .transition(.opacity)
            case .assistant:
                AssistantPage(store: store)
                    .id(store.assistant.taskKey)
                    .transition(.opacity)
            case nil:
                EmptyView()
            }

            if focused && store.addressFocused && !store.historySuggestions().isEmpty && !store.isSettingsVisible {
                HistorySuggestions(store: store)
                    .padding(.horizontal, 8)
                    .padding(.top, 6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }

            if focused, let job = store.printJob {
                PrintPreviewView(store: store, job: job)
                    .transition(.opacity)
            }

            if focused && store.isTabSearchVisible {
                TabSearchOverlay(store: store)
            }


        }
        .animation(.easeOut(duration: 0.15), value: tab.internalPage)
        .animation(.easeOut(duration: 0.15), value: tab.isStartPage)
        .animation(.easeOut(duration: 0.15), value: store.isFindBarVisible)
    }
}

/// Tunes the hosting NSWindow: themed chrome behind a transparent title bar,
/// no system tabbing (Groyp Surfer has its own tabs).
private struct WindowConfigurator: NSViewRepresentable {
    let store: TabStore

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.attach(view, store: store)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.attach(nsView, store: store)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        private var attached = false
        private var observers: [NSObjectProtocol] = []

        /// Block observers stay registered, with whatever they capture, until removed. They
        /// capture the store weakly and go when the window closes, so a closed window's tabs
        /// and web views (and their Web Content processes) are freed.
        deinit { removeObservers() }

        private func removeObservers() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
        }

        func attach(_ view: NSView, store: TabStore) {
            DispatchQueue.main.async {
                guard let window = view.window else { return }
                store.window = window
                window.titlebarAppearsTransparent = true
                window.titleVisibility = .hidden
                window.styleMask.insert(.fullSizeContentView)
                // The theme follows this window's profile, not the app.
                window.backgroundColor = store.settings.theme.tokens.nsColor(.window)
                window.tabbingMode = .disallowed
                window.isMovableByWindowBackground = false
                WindowDragSwizzle.install(on: window)
                WindowDragSwizzle.lockServerDrag(window)
                if store.pendingFrame != nil || !self.attached {
                    // A tab dragged out of another window lands where it was dropped. Any other new
                    // window opens at the size saved for its profile, or large on first launch.
                    let others = store.app?.stores.filter { $0 !== store && $0.window?.isVisible == true }.count ?? 0
                    WindowSizing.place(window, profile: store.profile, frame: store.pendingFrame, cascade: others)
                    if store.pendingFrame != nil { window.makeKeyAndOrderFront(nil) }
                    store.pendingFrame = nil
                }
                self.applyTitle(window, store: store)
                guard !self.attached else { return }
                self.attached = true
                let key = NotificationCenter.default.addObserver(
                    forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
                ) { [weak store] _ in
                    MainActor.assumeIsolated { if let store { store.app?.windowDidBecomeKey(store) } }
                }
                let close = NotificationCenter.default.addObserver(
                    forName: NSWindow.willCloseNotification, object: window, queue: .main
                ) { [weak store, weak self] _ in
                    MainActor.assumeIsolated { if let store { store.app?.windowWillClose(store) } }
                    self?.removeObservers()
                }
                let resign = NotificationCenter.default.addObserver(
                    forName: NSWindow.didResignKeyNotification, object: window, queue: .main
                ) { [weak store] _ in
                    MainActor.assumeIsolated { store?.rememberInteractions() }
                }
                // The window background shows through the transparent title bar: follow theme edits.
                let theme = NotificationCenter.default.addObserver(
                    forName: ThemeManager.didChange, object: store.settings.theme, queue: .main
                ) { [weak window] note in
                    guard let manager = note.object as? ThemeManager else { return }
                    window?.backgroundColor = manager.tokens.nsColor(.window)
                }
                // Remember the frame the person leaves the window at, per profile.
                let saveFrame: (Notification) -> Void = { [weak window, weak store] _ in
                    guard let window, let store else { return }
                    MainActor.assumeIsolated { WindowSizing.save(window, profile: store.profile) }
                }
                let resized = NotificationCenter.default.addObserver(
                    forName: NSWindow.didEndLiveResizeNotification, object: window, queue: .main, using: saveFrame)
                let moved = NotificationCenter.default.addObserver(
                    forName: NSWindow.didMoveNotification, object: window, queue: .main, using: saveFrame)
                self.observers = [key, close, resign, theme, resized, moved]
                    + WindowVisibilityFloat.observe(window, store: store)
                store.app?.windowDidBecomeKey(store)
            }
        }

        private func applyTitle(_ window: NSWindow, store: TabStore) {
            window.title = MainActor.assumeIsolated { AppModel.windowTitle(for: store) }
        }
    }
}

/// The bookmarks bar, shown while the setting is on (⇧⌘B).
private struct BookmarksBarSlot: View {
    @ObservedObject var store: TabStore
    @ObservedObject var settings: BrowserSettings
    let bookmarks: BookmarkStore

    var body: some View {
        if settings.showBookmarksBar {
            BookmarksBar(store: store, bookmarks: bookmarks)
        }
    }
}

/// Reader over the page, with text size and close controls.
private struct ReaderOverlay: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    let article: ReaderArticle
    @ObservedObject var settings: BrowserSettings
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack(alignment: .topTrailing) {
            (scheme == .dark ? Color(red: 0.067, green: 0.071, blue: 0.078) : Color(red: 0.984, green: 0.98, blue: 0.969))
            ReaderView(article: article, dark: scheme == .dark, fontSize: settings.readerFontSize,
                       dataStore: store.isTor ? store.dataStore : nil) { url, newTab in
                if newTab {
                    store.openInNewTab(url, from: tab, select: false)
                } else {
                    tab.readerArticle = nil
                    tab.load(url, fromNewTab: false)
                }
            }
            HStack(spacing: 2) {
                ChromeButton(symbol: .aArrowDown, help: "Smaller text", isEnabled: settings.readerFontSize > 14, size: 28) {
                    settings.readerFontSize -= 1
                }
                ChromeButton(symbol: .aArrowUp, help: "Larger text", isEnabled: settings.readerFontSize < 30, size: 28) {
                    settings.readerFontSize += 1
                }
                ChromeButton(symbol: .x, help: "Hide Reader (⇧⌘R)", size: 28) { tab.readerArticle = nil }
            }
            .padding(4)
            .background(theme.cardShape.fill(theme.surfaceRaised))
            .overlay(theme.cardShape.strokeBorder(theme.stroke))
            .padding(14)
        }
    }
}
