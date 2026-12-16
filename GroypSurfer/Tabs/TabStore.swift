import AppKit
import UniformTypeIdentifiers
import WebKit
import Combine

/// A transient message shown at the bottom of the window.
struct Notice: Identifiable {
    enum Kind { case info, success, error }
    let id = UUID()
    var text: String
    var symbol: Lucide
    var kind: Kind
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
}

/// A record of a closed tab for Cmd+Shift+T, including its back-forward addresses.
struct ClosedTab: Equatable {
    var url: URL
    var title: String
    var index: Int
    var pinned: Bool = false
    var trail: [SessionSnapshot.Entry] = []
    var trailIndex: Int = 0
    var interaction: Data? = nil
}

struct TabSearchHit: Identifiable {
    var id: UUID { tab.id }
    var store: TabStore
    var tab: BrowserTab
    var profile: BrowserProfile
}

/// Owns the list of tabs, selection, the closed-tab stack, session persistence, and
/// address-bar submission. The UI only talks to this object.
@MainActor
final class TabStore: ObservableObject, TabHost {
    @Published private(set) var tabs: [BrowserTab] = []
    @Published private(set) var selectedID: UUID?
    @Published private(set) var closedTabs: [ClosedTab] = []
    /// Tab groups in this window, in no particular order. Tabs point at them by `groupID`.
    @Published var groups: [TabGroup] = []
    /// Split views in this window (TabStore+Split.swift). A tab is in at most one.
    @Published var splits: [TabSplit] = []
    /// Each shown pane's frame in window coordinates (top-left origin), for click-to-focus.
    var paneFrames: [UUID: CGRect] = [:]
    var paneFocusMonitor: Any?
    /// The tab the assistant is working in during a column turn (TabStore+AgentTabs.swift). Tools
    /// without a tab act on it, so the person can look at another tab meanwhile. Each column task
    /// has its own; this is the one of the task the current call belongs to (`agentSession`).
    var agentTabID: UUID? {
        get { agentSession.agentTabID }
        set { objectWillChange.send(); agentSession.agentTabID = newValue }
    }
    /// The tab the assistant last read or acted on. Kept in the window behind the page while it
    /// is not on screen, so WebKit keeps painting and running it at full speed.
    var agentStageID: UUID? {
        get { agentSession.agentStageID }
        set { objectWillChange.send(); agentSession.agentStageID = newValue }
    }
    /// Tabs the current column turn opened, and which of them to keep when it ends.
    var agentTurn: AgentTurnTabs? {
        get { agentSession.agentTurnTabs }
        set { agentSession.agentTurnTabs = newValue }
    }
    /// The column task the running agent call or turn change belongs to; the one on screen otherwise.
    var agentSession: AssistantSession { AgentScope.session ?? assistant }
    /// Column tasks moved out of the column that are still running, or finished and not opened yet
    /// (TabStore+Tasks.swift). The column shows `assistant`.
    @Published var backgroundTasks: [AssistantSession] = []
    /// The group whose editor bubble is open under its chip.
    @Published var editingGroupID: UUID?
    @Published var notice: Notice?
    @Published var isFindBarVisible = false
    /// The selected tab shows Settings (browser menu, ⌘, or `groyp://settings`).
    var isSettingsVisible: Bool {
        if case .settings = selectedTab?.internalPage { return true }
        return false
    }
    @Published var settingsTab: SettingsTab = .general
    /// Incremented to ask the address bar to take focus (Cmd+L, Cmd+T).
    @Published private(set) var addressFocusToken = 0
    /// Bumped when the address field should drop its draft and show the page's address again.
    @Published private(set) var addressRevertToken = 0
    @Published private(set) var findFocusToken = 0
    /// What the address field currently contains, so history suggestions can sit above the page.
    @Published var addressDraft = ""
    @Published var addressFocused = false
    @Published var suggestionIndex = -1
    @Published var isTabSearchVisible = false
    @Published var tabSearchQuery = ""
    /// The downloads popover under the toolbar button. The browser menu opens it too.
    @Published var isDownloadsVisible = false
    /// White edge glow on the page while an agent is reading or driving it.
    @Published private(set) var agentAttention = false
    /// A tab of this strip being dragged: where it is, or that it has left the strip.
    @Published var stripDrag: StripDrag?
    /// A tab from another window hovering over this strip, and the gap opened for it.
    @Published var incomingSlot: IncomingSlot?
    /// The hidden-tabs list under the button at the right end of the strip.
    @Published var isHiddenTabsVisible = false
    /// A tab is being dragged over the hidden-tabs button, which lights up to take it.
    @Published var hideDropTargeted = false
    /// The pointer rests on the hidden-tabs button: a small list of them shows under it.
    @Published var hiddenTabsPeek = false
    /// The hidden-tabs button in window coordinates (top-left origin), for the tab drag.
    var hideButtonFrame: CGRect = .zero
    /// The tab whose hover card is showing, and the tab's frame in the window.
    @Published private(set) var hoverCard: (id: UUID, frame: CGRect)?
    private var hoverWork: DispatchWorkItem?

    /// Shows a tab's hover card after a short rest, as Chrome does. Moving to a neighbor while a
    /// card is up switches at once.
    func hoverTab(_ tab: BrowserTab?, frame: CGRect) {
        hoverWork?.cancel()
        guard let tab, stripDrag == nil else {
            let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.hoverCard = nil } }
            hoverWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
            return
        }
        if hoverCard != nil {
            hoverCard = (tab.id, frame)
            return
        }
        let id = tab.id
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.hoverCard = (id, frame) } }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// Width of an unpinned tab as last laid out. The drag math works in tab steps.
    var openTabWidth: CGFloat = TabMetrics.openWidth
    /// Where this window should appear. Set for a window made from a torn-off tab.
    var pendingFrame: NSRect?
    /// A name the person gave this window (⋮ ▸ More Tools ▸ Name Window). Shown as its title.
    @Published var windowName: String?
    /// This window's assistant column. Per window, as in Chrome: opening it here leaves other windows alone.
    @Published var assistantPanelOpen = false
    private var agentAttentionDepth = 0
    private var agentAttentionGeneration = 0

    let downloads: DownloadManager
    private var lastSecurityBlock: (block: SecurityBlock, at: Date)?
    let prompter: UserPrompting
    let settings: BrowserSettings
    /// Tor's app-wide settings, read by Tor windows. Tests hand in their own.
    var torSettings: TorSettings = .shared
    let profile: BrowserProfile
    /// The local profile whose settings this window uses. A private window's is the profile
    /// it was opened from; every other window's is its own profile.
    let ownerProfile: BrowserProfile
    let dataStore: WKWebsiteDataStore
    /// Tor windows only: holds pages until Tor is connected. See TabStore+Tor.swift.
    private(set) lazy var torWindow: TorWindow? = profile.isTor ? TorWindow(store: self) : nil
    /// The column task on screen. Swapped when the person opens a background task.
    @Published var assistant: AssistantSession
    let pageScripts: PageScriptHost
    let history: HistoryStore?
    let bookmarks: BookmarkStore?
    let siteSettings: SiteSettingsStore
    /// Set when this window belongs to the multi-window app model.
    weak var app: AppModel?
    weak var window: NSWindow? {
        // Prompts for this window's tabs attach to it, not to whichever window is in front.
        didSet { (prompter as? AlertPrompter)?.window = window }
    }
    private var settingsObserver: AnyCancellable?
    private var youtubeAdsObserver: AnyCancellable?
    private var primeVideoAdsObserver: AnyCancellable?
    private var rumbleAdsObserver: AnyCancellable?
    private var trackerObserver: AnyCancellable?
    private var trackingObserver: AnyCancellable?
    private var cookieObserver: AnyCancellable?
    private var sitesObserver: AnyCancellable?
    private var scriptsObserver: AnyCancellable?
    private var downloadsAskObserver: AnyCancellable?
    private var securityObserver: AnyCancellable?
    private let session: SessionStore?
    private var saveWorkItem: DispatchWorkItem?
    /// Background tabs that were playing when they were left. They keep playing; every other hidden tab has its media suspended.
    private var backgroundAudioIDs = Set<UUID>()
    private var terminateObserver: NSObjectProtocol?
    private var sleepTimer: Timer?
    /// When this window last said that waking a tab freed memory (`noteWoke`).
    var lastWakeNotice: Date?
    /// Called instead of closing when the only tab left is closed: the live app closes the window
    /// (quitting when it is the last one). Nil keeps the old behaviour of leaving a fresh start page.
    var onCloseLastTab: (() -> Void)?

    static let maxClosedTabs = 25

    init(session: SessionStore?, prompter: UserPrompting, downloads: DownloadManager? = nil, restore: Bool,
         settings: BrowserSettings? = nil,
         profile: BrowserProfile = .personal, history: HistoryStore? = nil,
         bookmarks: BookmarkStore? = nil,
         siteSettings: SiteSettingsStore? = nil, pageScripts: PageScriptHost? = nil,
         restored: SessionSnapshot? = nil, adopting: BrowserTab? = nil,
         dataStore: WKWebsiteDataStore? = nil, ownerProfile: BrowserProfile? = nil) {
        self.session = session
        self.prompter = prompter
        self.downloads = downloads ?? DownloadManager()
        let settings = settings ?? BrowserSettings(defaults: UserDefaults(suiteName: "groyp.ephemeral.\(UUID().uuidString)")!)
        self.settings = settings
        self.profile = profile
        self.ownerProfile = ownerProfile ?? profile
        // A window made from a torn-off private tab keeps that tab's private session.
        self.dataStore = dataStore ?? profile.makeDataStore()
        self.history = profile.recordsHistory ? history : nil
        self.bookmarks = profile.recordsHistory ? bookmarks : nil
        self.siteSettings = siteSettings ?? SiteSettingsStore()
        self.assistant = AssistantSession(settings: settings)
        self.pageScripts = pageScripts ?? PageScriptHost(settings: settings)
        // The strict fingerprinting script reads the sites that have their own level.
        if self.pageScripts.siteSettings == nil { self.pageScripts.siteSettings = self.siteSettings }
        self.downloads.onNotice = { [weak self] in self?.post($0) }
        self.downloads.webViewForRestart = { [weak self] in self?.selectedTab?.webView }
        // The message's Settings button opens the section in the window in front.
        self.downloads.onOpenSecuritySettings = { [weak self] in
            (AppModel.current?.keyStore ?? self)?.showSettings(.security)
        }
        // A tab dragged to another window keeps this window's content controller, so look
        // in every window. This must keep working after this window is gone.
        self.pageScripts.tabForWebView = { [weak self] wv in
            if let tab = self?.tabs.first(where: { $0.webView === wv }) { return tab }
            return AppModel.current?.stores.lazy.flatMap(\.tabs).first { $0.webView === wv }
        }
        self.pageScripts.post = { [weak self] in self?.post($0) }
        self.pageScripts.notifications.sitePolicy = { [weak self] host in
            self?.sitePolicy(for: host) ?? SitePolicy()
        }
        self.pageScripts.notifications.remember = { [weak self] choice, host in
            self?.rememberSite(choice, kind: .notifications, host: host)
        }
        self.pageScripts.notifications.prompter = prompter
        self.pageScripts.notifications.post = { [weak self] text in
            self?.post(Notice(text: text, symbol: .bell, kind: .info))
        }
        settingsObserver = settings.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.objectWillChange.send()
                self.pageScripts.applySettings()
            }
        // The content script only runs on the next document, so reload YouTube tabs when the
        // setting flips. dropFirst ignores the value published on subscribe.
        youtubeAdsObserver = settings.$blockYouTubeAds
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                for tab in self.tabs where YouTubeAdBlock.isYouTubePage(tab.webView.url) {
                    tab.reload()
                }
            }
        primeVideoAdsObserver = settings.$blockPrimeVideoAds
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                for tab in self.tabs where PrimeVideoAdBlock.isPrimeVideoPage(tab.webView.url) {
                    tab.reload()
                }
            }
        rumbleAdsObserver = settings.$blockRumbleAds
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                for tab in self.tabs where RumbleAdBlock.isRumblePage(tab.webView.url) {
                    tab.reload()
                }
            }
        trackingObserver = settings.$preventCrossSiteTracking
            .receive(on: RunLoop.main)
            .sink { [weak self] on in
                guard let self else { return }
                PrivacyControls.setTrackingPrevention(on, for: self.dataStore)
            }
        cookieObserver = settings.$blockAllCookies
            .receive(on: RunLoop.main)
            .sink { [weak self] block in
                guard let self else { return }
                PrivacyControls.setBlocksAllCookies(block, for: self.dataStore)
            }
        sitesObserver = self.siteSettings.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.pageScripts.applySettings() }
        // Block scripts applies from each page's next load: reload the open pages it changes.
        scriptsObserver = settings.$blockScripts
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                for tab in self.tabs where !tab.isStartPage && SiteHost.key(for: tab.displayURL) != nil && !tab.isAsleep {
                    tab.reload()
                }
            }
        securityObserver = settings.$security
            .receive(on: RunLoop.main)
            .sink { [weak self] measures in
                self?.downloads.blocksDownloads = measures.blockDownloads
            }
        downloadsAskObserver = settings.$askWhereToSaveDownloads
            .sink { [weak self] ask in self?.downloads.asksWhereToSave = ask }
        // Set now as well: the sink above runs on the next turn of the run loop.
        self.downloads.blocksDownloads = settings.security.blockDownloads
        trackerObserver = settings.$blockTrackers
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                for tab in self.tabs where !tab.isStartPage { tab.reload() }
            }

        let snap = restored ?? (restore ? session?.load() : nil)
        if let adopting {
            adopt(adopting, at: 0, select: true)
        } else if let snap, !snap.tabs.isEmpty {
            for saved in snap.tabs {
                let tab = BrowserTab(pendingURL: saved.url, title: saved.title, pinned: saved.pinned,
                                      trail: saved.trail, trailIndex: saved.trailIndex,
                                      interaction: saved.interaction, host: self)
                if let group = saved.group, !saved.pinned, !saved.hidden {
                    if !groups.contains(where: { $0.id == group.id }) { groups.append(group) }
                    tab.groupID = group.id
                }
                tab.isHiddenFromStrip = saved.hidden
                append(tab, at: tabs.count)
                if let split = saved.split, !saved.hidden { restoreSplitMember(tab, from: split) }
            }
            pruneSplits()
            let index = min(max(0, snap.selectedIndex), tabs.count - 1)
            // Hidden tabs are never selected. A session of only hidden tabs gets a new tab to show.
            if !tabs[index].isHiddenFromStrip {
                select(tabs[index])
            } else if let shown = tabs.first(where: { !$0.isHiddenFromStrip }) {
                select(shown)
            } else {
                newTab(select: true, focusAddressBar: false)
            }
        } else {
            newTab(select: true, focusAddressBar: false)
        }

        ForgetMe.sweepAtLaunch(self)
        sleepTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sleepIdleTabs() }
        }
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // In the app, AppDelegate saves every window once through AppModel. Only a store
            // without an app (tests, automation) saves itself here.
            MainActor.assumeIsolated { if self?.app == nil { self?.saveNow() } }
        }
        wireTask(assistant)
        #if DEBUG
        LiveObjects.stores.add(self)
        #endif
    }

    /// The address-bar matches for the text currently in the field.
    /// Bookmarks come first, then history, without repeating a page.
    func historySuggestions() -> [HistoryEntry] {
        guard addressFocused else { return [] }
        let draft = addressDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if SiteSearch.match(draft, in: settings.siteSearches) != nil { return [] }
        let saved = (bookmarks?.suggestions(matching: addressDraft) ?? []).map {
            HistoryEntry(url: $0.url, title: $0.title, visitCount: 0, lastVisit: $0.added)
        }
        var seen = Set(saved.map(\.id))
        let visited = (history?.suggestions(matching: addressDraft) ?? []).filter { !seen.contains($0.id) }
        seen.formUnion(visited.map(\.id))
        // Open tabs that match by title or address, as Chrome's "Switch to this tab" rows.
        let tabs = openTabMatches(draft).filter { !seen.contains($0.id) }.prefix(2)
        return Array((Array(tabs) + saved + visited).prefix(8))
    }

    /// Open tabs in this profile's windows, other than the one on screen here, that match `query`.
    private func openTabMatches(_ query: String) -> [HistoryEntry] {
        let needle = query.lowercased()
        guard needle.count >= 2 else { return [] }
        return (app?.stores ?? [self]).filter { $0.profile == profile }.flatMap { window in
            window.tabs.filter { tab in
                !(window === self && tab.id == selectedID) && tab.internalPage == nil && !tab.isStartPage
                    && (tab.displayTitle.lowercased().contains(needle)
                        || (tab.displayURL.map(HostDisplay.string(for:))?.lowercased().contains(needle) ?? false))
            }.compactMap { tab in
                tab.displayURL.map { HistoryEntry(url: $0, title: tab.displayTitle, visitCount: 0, lastVisit: tab.lastActiveAt) }
            }
        }
    }

    /// A tab already showing `url` in a window of this profile, other than the selected tab here.
    func openTab(showing url: URL) -> (store: TabStore, tab: BrowserTab)? {
        let key = Self.tabMatchKey(url)
        for window in app?.stores ?? [self] where window.profile == profile {
            if let tab = window.tabs.first(where: { tab in
                !(window === self && tab.id == selectedID) && tab.internalPage == nil
                    && tab.displayURL.map(Self.tabMatchKey) == key
            }) { return (window, tab) }
        }
        return nil
    }

    /// Address without fragment, trailing slash or `www.`, for "same page" checks.
    static func tabMatchKey(_ url: URL) -> String {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        parts?.fragment = nil
        var text = parts?.string ?? url.absoluteString
        if text.hasSuffix("/") { text.removeLast() }
        return text.replacingOccurrences(of: "://www.", with: "://").lowercased()
    }

    /// Chrome's inline autocomplete: the rest of the best matching address after `typed`, such
    /// as `tube.com` for `you`. Nil when nothing in history or bookmarks starts with it.
    func inlineCompletion(for typed: String) -> String? {
        let lower = typed.lowercased()
        guard !lower.isEmpty, !lower.contains(where: \.isWhitespace), !lower.contains("://") else { return nil }
        for entry in historySuggestions() {
            for form in Self.completionForms(of: entry.url) where form.count > lower.count && form.hasPrefix(lower) {
                return String(form.dropFirst(lower.count))
            }
        }
        return nil
    }

    /// `https://www.youtube.com/feed` → ["youtube.com", "www.youtube.com", "youtube.com/feed", …].
    /// The bare host comes first, so typing a site's name completes to the site, not a deep page.
    static func completionForms(of url: URL) -> [String] {
        guard let host = url.host()?.lowercased() else { return [] }
        let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        var path = url.path
        if let query = url.query(), !query.isEmpty { path += "?" + query }
        if path == "/" { path = "" }
        var forms = [bare, host]
        if !path.isEmpty { forms += [bare + path, host + path] }
        return forms.map { $0.lowercased() }
    }

    func isBookmarked(_ url: URL?) -> Bool { bookmarks?.contains(url) ?? false }

    /// ⌘D and the star button, as in Chrome: saves the page if it isn't saved yet, then opens the
    /// edit bubble under the star (name, folder, Remove).
    func toggleBookmark() {
        guard let bookmarks, let tab = selectedTab, !tab.isStartPage, tab.internalPage == nil else { return }
        let url = tab.url ?? tab.displayURL
        guard let clean = SessionStore.sanitize(url) else {
            post(Notice(text: "Only web pages can be bookmarked", symbol: .star, kind: .error))
            return
        }
        bookmarkEditorIsNew = !bookmarks.contains(clean)
        if bookmarkEditorIsNew { bookmarks.add(url: clean, title: tab.title) }
        bookmarkEditorURL = clean
    }

    /// The edit dialog for a bookmark or folder (bar, menu and manager "Edit…"). Nil when closed.
    @Published var bookmarkEdit: BookmarkEditTarget?

    /// The page whose edit bubble is open under the star. Nil when closed.
    @Published var bookmarkEditorURL: URL?
    /// The bubble was opened by saving the page just now ("Bookmark added" rather than "Edit bookmark").
    @Published private(set) var bookmarkEditorIsNew = false

    /// ⇧⌘D: saves every web page in this window into a new folder on the bookmarks bar.
    func bookmarkAllTabs() {
        guard let bookmarks else { return }
        let pages = tabs.filter { !$0.isStartPage }.map { (url: $0.url ?? $0.displayURL, title: $0.title) }
        guard pages.contains(where: { SessionStore.sanitize($0.url) != nil }) else {
            post(Notice(text: "No open web pages to bookmark", symbol: .star, kind: .error))
            return
        }
        let suggested = "Tabs from " + Date().formatted(date: .abbreviated, time: .omitted)
        prompter.textInput(title: "Bookmark all tabs", message: "Name the new folder on your bookmarks bar.",
                           defaultText: suggested) { [weak self, weak bookmarks] name in
            guard let self, let bookmarks, let name else { return }
            let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if bookmarks.bookmarkAll(pages, folderTitle: title.isEmpty ? suggested : title) != nil {
                self.post(Notice(text: "Bookmarked \(pages.count) tabs", symbol: .starFill, kind: .success,
                                 actionTitle: "Show", action: { [weak self] in self?.showBookmarks() }))
            }
        }
    }

    /// ⇧⌘B.
    func toggleBookmarksBar() { settings.showBookmarksBar.toggle() }

    /// groyp://bookmarks, the bookmark manager, in its own tab.
    func showBookmarks() {
        guard bookmarks != nil else { return }
        open(.bookmarks)
    }

    /// Opens a bookmark the Chrome way: in this tab, or a new tab with ⌘ (in front with ⇧⌘).
    func openBookmark(_ url: URL, newTab: Bool = false, inBackground: Bool = true) {
        if newTab {
            self.newTab(url: url, select: !inBackground, after: selectedTab, focusAddressBar: false)
        } else {
            navigateSelected(to: url)
        }
    }

    /// "Open all" on a folder: each bookmark in a new tab.
    func openAll(inFolder folder: String) {
        guard let bookmarks else { return }
        let urls = bookmarks.allBookmarks(in: folder).map(\.url)
        guard !urls.isEmpty else { return }
        let open = { [weak self] in
            guard let self else { return }
            var after = self.selectedTab
            for (i, url) in urls.enumerated() {
                after = self.newTab(url: url, select: i == 0, after: after, focusAddressBar: false)
            }
        }
        if urls.count > 15 {
            prompter.confirm(title: "Open \(urls.count) tabs?", message: "Every bookmark in this folder opens in a new tab.",
                             confirmTitle: "Open", cancelTitle: "Cancel", style: .informational) { if $0 { open() } }
        } else {
            open()
        }
    }

    /// Reads a bookmarks .html file exported from Chrome, Safari or Firefox.
    func importBookmarks() {
        guard let bookmarks else { return }
        let panel = NSOpenPanel()
        panel.title = "Import Bookmarks"
        panel.message = "Choose a bookmarks HTML file exported from Chrome, Safari or Firefox."
        panel.allowedContentTypes = [.html]
        panel.allowsMultipleSelection = false
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self, weak bookmarks] response in
            guard response == .OK, let url = panel.url, let bookmarks else { return }
            guard let html = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .isoLatin1)) else {
                self?.post(Notice(text: "Couldn’t read that file", symbol: .star, kind: .error))
                return
            }
            let count = bookmarks.importHTML(html)
            self?.post(Notice(text: count == 0 ? "No new bookmarks in that file" : "Imported \(count) bookmark\(count == 1 ? "" : "s")",
                              symbol: .starFill, kind: count == 0 ? .info : .success))
        }
        if let window = window ?? NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: finish) } else { finish(panel.runModal()) }
    }

    /// Writes every bookmark to an HTML file other browsers can import.
    func exportBookmarks() {
        guard let bookmarks else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.html]
        panel.nameFieldStringValue = "Groyp Surfer Bookmarks.html"
        panel.canCreateDirectories = true
        let html = bookmarks.exportHTML()
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try html.write(to: url, atomically: true, encoding: .utf8)
                self?.post(Notice(text: "Exported bookmarks", symbol: .starFill, kind: .success))
            } catch {
                self?.post(Notice(text: "Couldn’t save the file", symbol: .star, kind: .error))
            }
        }
        if let window = window ?? NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: finish) } else { finish(panel.runModal()) }
    }

    /// Opens an address-bar suggestion. Plain click or Return: this tab. ⌘: a background tab,
    /// ⌘⇧: a foreground tab, like Chrome. A new tab leaves this tab's address showing its own page.
    func chooseSuggestion(_ entry: HistoryEntry, modifiers: NSEvent.ModifierFlags = []) {
        addressFocused = false
        suggestionIndex = -1
        guard modifiers.contains(.command) else {
            if let open = openTab(showing: entry.url) {
                addressRevertToken += 1
                open.store.select(open.tab)
                open.store.window?.makeKeyAndOrderFront(nil)
                return
            }
            navigateSelected(to: entry.url)
            return
        }
        addressRevertToken += 1
        if let page = InternalPage(url: entry.url) {
            open(page, inSelectedTab: false)
        } else if let opener = selectedTab {
            openInNewTab(entry.url, from: opener, select: modifiers.contains(.shift))
        } else {
            newTab(url: entry.url, focusAddressBar: false)
        }
    }

    // MARK: Queries

    var selectedTab: BrowserTab? { tabs.first { $0.id == selectedID } }
    /// A tab whose playing video is floating on its own after the person left it. WebKit only floats
    /// a video whose page is in the window, so the page area keeps this one off screen until it has.
    @Published var floatingBackstageID: BrowserTab.ID?
    var floatingBackstageTab: BrowserTab? {
        guard let id = floatingBackstageID, id != selectedID else { return nil }
        return tabs.first { $0.id == id }
    }
    var selectedIndex: Int? { tabs.firstIndex { $0.id == selectedID } }

    // MARK: Tab lifecycle

    @discardableResult
    func newTab(url: URL? = nil, select shouldSelect: Bool = true, after opener: BrowserTab? = nil,
                focusAddressBar: Bool = true) -> BrowserTab {
        let tab = BrowserTab(host: self)
        append(tab, at: insertionIndex(after: opener))
        // A tab opened from a grouped tab joins that group, as in Chrome.
        if let group = opener?.groupID, !(opener?.isPinned ?? true) { tab.groupID = group }
        if let url { tab.load(url, fromNewTab: false) }
        if shouldSelect { select(tab) }
        if shouldSelect && url == nil && focusAddressBar { requestAddressFocus() }
        scheduleSave()
        return tab
    }

    func select(_ tab: BrowserTab) {
        guard tabs.contains(where: { $0.id == tab.id }) else { return }
        // Tab search, Task Manager and the assistant can pick a hidden tab: it comes back to the strip.
        if tab.isHiddenFromStrip { returnToStrip(tab) }
        // Choosing a tab inside a collapsed group (⌘1, tab search, Task Manager) opens the group.
        if let id = tab.groupID, let i = groups.firstIndex(where: { $0.id == id }), groups[i].collapsed {
            groups[i].collapsed = false
        }
        if selectedID != tab.id {
            PasswordSuggestions.shared.hide()
            // Moving between the panes of one split view leaves every pane on screen.
            let before = visiblePanes
            let after = panes(showing: tab)
            let leaving = before.filter { old in !after.contains { $0.id == old.id } }
            if !leaving.isEmpty { printJob = nil } // the preview belongs to the page it was opened on
            for old in leaving {
                old.lastActiveAt = Date()
                capturePreview(of: old)
            }
            if settings.autoPictureInPicture, let playing = leaving.first(where: PictureInPicture.shouldAutoFloat) {
                floatingBackstageID = playing.id
                PictureInPicture.autoFloat(playing, entered: { [weak self] in self?.popOutLiveChatWithFloat($0) }) { [weak self] in
                    if self?.floatingBackstageID == playing.id { self?.floatingBackstageID = nil }
                }
            }
            selectedID = tab.id
            scheduleSave()
            for old in leaving { park(old) }
            for pane in after where pane.id != tab.id && !before.contains(where: { $0.id == pane.id }) {
                backgroundAudioIDs.remove(pane.id)
                pane.resumeFromHidden()
                pane.activate()
            }
            focusPaneWebView(tab, among: after)
        }
        backgroundAudioIDs.remove(tab.id)
        tab.resumeFromHidden()
        let woke = tab.isAsleep
        tab.activate()
        if woke { noteWoke(tab) }
        PictureInPicture.autoReturn(tab)
    }

    func select(index: Int) {
        guard tabs.indices.contains(index) else { return }
        select(tabs[index])
    }

    /// Hidden tabs (TabStore+Hidden.swift): clears the flag and moves the tab to the end of its part of the strip (the pins, or the
    /// rest), so it lands where it can be seen and outside any group.
    func returnToStrip(_ tab: BrowserTab) {
        guard tab.isHiddenFromStrip, tabs.contains(where: { $0.id == tab.id }) else { return }
        tabs.removeAll { $0.id == tab.id }
        tab.isHiddenFromStrip = false
        tabs.insert(tab, at: tab.isPinned ? firstUnpinnedIndex : tabs.count)
        scheduleSave()
    }

    /// Tabs on the strip, including those in a collapsed group. Hidden tabs are left out.
    var shownTabs: [BrowserTab] { tabs.filter { !$0.isHiddenFromStrip } }

    func selectNext() {
        let shown = shownTabs
        guard let i = shown.firstIndex(where: { $0.id == selectedID }), shown.count > 1 else { return }
        select(shown[(i + 1) % shown.count])
    }

    func selectPrevious() {
        let shown = shownTabs
        guard let i = shown.firstIndex(where: { $0.id == selectedID }), shown.count > 1 else { return }
        select(shown[(i - 1 + shown.count) % shown.count])
    }

    /// Cmd+1…8 select that tab; Cmd+9 selects the last tab (Safari/Chrome convention). Hidden tabs don't count.
    func selectNumbered(_ n: Int) {
        let shown = shownTabs
        let index = n == 9 ? shown.count - 1 : n - 1
        if shown.indices.contains(index) { select(shown[index]) }
    }

    func closeSelected() {
        if let tab = selectedTab { closeTab(tab) }
    }

    func duplicateTab(_ tab: BrowserTab? = nil) {
        guard let tab = tab ?? selectedTab, tabs.contains(where: { $0.id == tab.id }) else { return }
        let url = tab.url ?? tab.displayURL
        if tab.isStartPage || url == nil {
            newTab(select: true, after: tab)
            return
        }
        newTab(url: url, select: true, after: tab, focusAddressBar: false)
    }

    /// Closes other unpinned tabs. Pinned and hidden tabs stay.
    func closeOtherTabs(keeping tab: BrowserTab? = nil) {
        guard let tab = tab ?? selectedTab else { return }
        let ids = tabs.filter { $0.id != tab.id && !$0.isPinned && !$0.isHiddenFromStrip }.map(\.id)
        for id in ids {
            if let other = tabs.first(where: { $0.id == id }) { closeTab(other) }
        }
    }

    /// groyp://history in its own tab. Private windows keep no history.
    func showHistory() {
        guard history != nil else { return }
        open(.history)
    }

    /// groyp://downloads in its own tab.
    func showDownloads() {
        isDownloadsVisible = false
        open(.downloads)
    }

    func showTaskManager() { open(.taskManager) }

    // MARK: Address autofill

    /// Fills `address` (the first saved one when nil) into the page's empty form fields.
    func fillAddress(_ address: AutofillAddress? = nil) {
        guard let tab = selectedTab, !tab.isStartPage, tab.internalPage == nil else { return }
        guard let address = address ?? settings.autofillAddresses.first else {
            post(Notice(text: "No saved addresses. Add one in Settings ▸ Passwords and autofill.", symbol: .contact, kind: .info,
                        actionTitle: "Open Settings", action: { [weak self] in self?.showSettings(.autofill) }))
            return
        }
        if PasswordAssist.pageAllowsFill(tab.url) == .insecurePage {
            post(Notice(text: "Not filled: this page uses plain HTTP.", symbol: .lockOpen, kind: .error))
            return
        }
        tab.webView.callAsyncJavaScript(AutofillScript.fill, arguments: ["values": address.fields], in: nil,
                                        in: .defaultClient) { [weak self] result in
            let count = ((try? result.get()) as? NSNumber)?.intValue ?? 0
            self?.post(count > 0
                ? Notice(text: "Filled \(count) field\(count == 1 ? "" : "s")", symbol: .contact, kind: .success)
                : Notice(text: "No empty address fields found on this page", symbol: .contact, kind: .info))
        }
    }

    // MARK: Reader

    /// ⇧⌘R: shows the page's article as plain text over the page, or hides it again.
    func toggleReader() {
        guard let tab = selectedTab, tab.internalPage == nil, !tab.isStartPage else { return }
        if tab.readerArticle != nil { tab.readerArticle = nil; return }
        ReaderMode.extract(from: tab.webView) { [weak self, weak tab] article in
            guard let tab else { return }
            if let article { tab.readerArticle = article; return }
            self?.post(Notice(text: "Reader isn’t available for this page", symbol: .bookOpenText, kind: .info))
        }
    }

    // MARK: Local files

    /// File types a tab can show: web pages, PDFs, images, text, audio and video.
    static let openableFileTypes: [UTType] = [.html, .pdf, .image, .svg, .plainText, .xml, .json, .audiovisualContent, .webArchive]

    /// ⌘O: choose files and open each in a tab, as in Chrome.
    func openLocalFile() {
        let panel = NSOpenPanel()
        panel.title = "Open File"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = Self.openableFileTypes
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let self else { return }
            self.openFiles(panel.urls)
        }
        if let window = window ?? NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: finish) } else { finish(panel.runModal()) }
    }

    /// A path typed into the address bar. A file the app may already read (Downloads, or one opened
    /// before) loads in the selected tab. Otherwise the Open dialog comes up on that file, since the
    /// sandbox lets the app read only what the person picks: one click on Open loads it.
    func openTypedFile(_ file: URL) {
        if FileManager.default.isReadableFile(atPath: file.path) {
            loadTypedFile(file)
            return
        }
        let panel = NSOpenPanel()
        panel.title = "Open File"
        panel.message = "Choose Open to show this file in Groyp Surfer."
        panel.prompt = "Open"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        // A file's own URL opens its folder with the file selected.
        panel.directoryURL = file
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let self, let chosen = panel.url else { return }
            self.loadTypedFile(chosen)
        }
        if let window = window ?? NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: finish) } else { finish(panel.runModal()) }
    }

    private func loadTypedFile(_ file: URL) {
        guard let tab = selectedTab ?? tabs.first else { return openFiles([file]) }
        if tab.internalPage != nil { setInternalPage(nil, on: tab) }
        tab.loadFile(file)
        tab.webView.window?.makeFirstResponder(tab.webView)
    }

    /// The first file replaces a blank new tab; the rest (or all, on a page) open in new tabs.
    func openFiles(_ urls: [URL], after opener: BrowserTab? = nil) {
        for (index, file) in urls.enumerated() where file.isFileURL {
            if index == 0, let current = selectedTab, current.isStartPage, current.internalPage == nil {
                current.loadFile(file)
                continue
            }
            let tab = newTab(select: true, after: opener ?? selectedTab, focusAddressBar: false)
            tab.loadFile(file)
        }
    }

    /// The Clear Browsing Data dialog (⇧⌘⌫).
    @Published var isClearDataVisible = false

    func showClearBrowsingData() {
        isFindBarVisible = false
        isClearDataVisible = true
    }

    /// The print preview on screen (⌘P), Chrome style. Nil when closed.
    @Published private(set) var printJob: PrintJob?

    /// ⌘P: opens the print preview for the selected tab's page.
    func printPage() {
        guard let tab = selectedTab, !tab.isStartPage, tab.internalPage == nil, tab.webView.window != nil else { return }
        isFindBarVisible = false
        printJob = PrintJob(webView: tab.webView, title: tab.displayTitle, pageURL: tab.url ?? tab.displayURL)
    }

    func closePrintPreview() {
        printJob = nil
        if let tab = selectedTab { tab.webView.window?.makeFirstResponder(tab.webView) }
    }

    /// ⌥⌘P: the macOS print panel, without the preview.
    func printWithSystemDialog() {
        printJob = nil
        guard let tab = selectedTab, !tab.isStartPage, tab.internalPage == nil else { return }
        let info = NSPrintInfo.shared.copy() as? NSPrintInfo ?? NSPrintInfo.shared
        info.horizontalPagination = .automatic
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = true
        info.isVerticallyCentered = true
        let operation = tab.webView.printOperation(with: info)
        operation.showsPrintPanel = true
        operation.showsProgressPanel = true
        guard let window = window ?? tab.webView.window else { return }
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    func savePageAsPDF() {
        guard let tab = selectedTab, !tab.isStartPage else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = pdfName(for: tab)
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self, weak tab] response in
            guard response == .OK, let url = panel.url, let tab else { return }
            tab.webView.createPDF { result in
                Task { @MainActor in
                    switch result {
                    case .success(let data):
                        do {
                            try data.write(to: url, options: .atomic)
                            self?.post(Notice(text: "Saved \(url.lastPathComponent)", symbol: .fileText, kind: .success))
                        } catch {
                            self?.post(Notice(text: "Couldn’t save the PDF", symbol: .fileText, kind: .error))
                        }
                    case .failure:
                        self?.post(Notice(text: "Couldn’t create a PDF of this page", symbol: .fileText, kind: .error))
                    }
                }
            }
        }
        if let window = window ?? tab.webView.window {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(panel.runModal())
        }
    }

    func togglePictureInPicture() {
        // From another tab, the command closes the window that is already floating, as in Chrome.
        if let floating = tabs.first(where: { $0.isPictureInPicture }), floating !== selectedTab {
            PictureInPicture.toggle(in: floating.webView) {}
            return
        }
        guard let tab = selectedTab, !tab.isStartPage else { return }
        PictureInPicture.toggle(in: tab.webView,
                                entered: { [weak self, weak tab] in if let tab { self?.popOutLiveChatWithFloat(tab) } },
                                exited: { [weak tab] in if let tab { LiveChatPopout.shared.closeIfOpened(withFloat: tab) } }) { [weak self] in
            self?.post(Notice(text: "This page has no video that can float", symbol: .tvPlay, kind: .info))
        }
    }

    /// View ▸ Pop Out Live Chat: the selected tab's live chat in its own floating window, or closes it.
    func toggleLiveChat() {
        let chat = LiveChatPopout.shared
        guard let tab = selectedTab, !tab.isStartPage else { return }
        LiveChatPopout.findSource(in: tab) { [weak self] source in
            guard let self else { return }
            guard let source else {
                if chat.isOpen { chat.close() } else {
                    self.post(Notice(text: "This page has no live chat to pop out", symbol: .messageSquareText, kind: .info))
                }
                return
            }
            if chat.isOpen && chat.source == source { chat.close() } else { chat.open(source, store: self) }
        }
    }

    /// A live stream's video just floated: its chat comes out too, when that setting is on.
    func popOutLiveChatWithFloat(_ tab: BrowserTab) {
        guard settings.popOutLiveChat, !LiveChatPopout.shared.isOpen else { return }
        LiveChatPopout.findSource(in: tab) { [weak self, weak tab] source in
            guard let self, let tab, let source, tab.isPictureInPicture else { return }
            LiveChatPopout.shared.open(source, store: self, withFloat: tab)
        }
    }

    private func pdfName(for tab: BrowserTab) -> String {
        let raw = tab.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = raw.isEmpty ? "Page" : raw
        let safe = cleaned.replacingOccurrences(of: "/", with: "-")
        return String(safe.prefix(80)) + ".pdf"
    }

    func closeTab(_ tab: BrowserTab) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        AgentDialogs.dismiss(tab.webView)
        // Like Chrome: closing the only tab (⌘W, its X, or the page's own window.close()) closes the window.
        if tabs.count == 1, let closeWindow = onCloseLastTab {
            closeWindow()
            return
        }
        backgroundAudioIDs.remove(tab.id)
        tab.rememberInteraction()
        if let record = tab.sessionRecord() {
            closedTabs.append(ClosedTab(url: record.url, title: record.title, index: index, pinned: record.pinned,
                                         trail: record.trail, trailIndex: record.trailIndex, interaction: record.interaction))
            if closedTabs.count > Self.maxClosedTabs { closedTabs.removeFirst(closedTabs.count - Self.maxClosedTabs) }
        }
        let wasSelected = tab.id == selectedID
        // Closing the focused pane of a split view focuses the pane beside it, as in Arc.
        let partner = wasSelected ? splitPartner(of: tab) : nil
        tabs.remove(at: index)
        tab.tearDown()
        if let site = tab.committedSite ?? SiteHost.key(for: tab.displayURL) { tabLeftSite(site) }
        pruneGroups()

        if tabs.isEmpty {
            // Only without a window to close (tests, detached stores): keep a start page.
            newTab(select: true)
        } else if !tabs.contains(where: { !$0.isHiddenFromStrip }) {
            // The last tab on the strip closed but hidden tabs are still running (music, a call).
            // Keep the window with a new tab instead of closing them too.
            newTab(select: true)
        } else if wasSelected {
            if let partner, tabs.contains(where: { $0.id == partner.id }) {
                select(partner)
            } else {
                selectNeighbor(of: index)
            }
        }
        scheduleSave()
    }

    /// Selects the shown tab nearest to the slot `index` just emptied: the one to the right, else the left.
    func selectNeighbor(of index: Int) {
        let right = tabs[min(index, tabs.count)...].first { !$0.isHiddenFromStrip }
        let left = tabs[..<min(index, tabs.count)].last { !$0.isHiddenFromStrip }
        if let next = right ?? left { select(next) }
    }

    func reopenLastClosed() {
        guard let closed = closedTabs.last else { return }
        reopenClosedTab(closed)
    }

    /// Reopens one tab from the recently closed list (⋮ ▸ History), most recent match first.
    func reopenClosedTab(_ closed: ClosedTab) {
        guard let at = closedTabs.lastIndex(of: closed) else { return }
        closedTabs.remove(at: at)
        let tab = BrowserTab(pendingURL: closed.url, title: closed.title, pinned: closed.pinned,
                              trail: closed.trail, trailIndex: closed.trailIndex,
                              interaction: closed.interaction, host: self)
        let index = closed.pinned ? min(closed.index, firstUnpinnedIndex) : max(closed.index, firstUnpinnedIndex)
        append(tab, at: min(index, tabs.count))
        select(tab)
        // If the only other tab is an untouched start page, it has served its purpose.
        if tabs.count == 2, let other = tabs.first(where: { $0.id != tab.id }), other.isStartPage {
            tabs.removeAll { $0.id == other.id }
            other.tearDown()
        }
        scheduleSave()
    }

    var firstUnpinnedIndex: Int { tabs.firstIndex { !$0.isPinned } ?? tabs.count }

    /// New tabs land after the pinned ones. A popup from a normal tab opens beside its opener.
    private func insertionIndex(after opener: BrowserTab?) -> Int {
        if let opener, let index = tabs.firstIndex(where: { $0.id == opener.id }), !opener.isPinned {
            return index + 1
        }
        return tabs.count
    }

    func togglePin(_ tab: BrowserTab) {
        guard tabs.contains(where: { $0.id == tab.id }) else { return }
        tab.setPinned(!tab.isPinned)
        if tab.isPinned { tab.groupID = nil }
        tabs.removeAll { $0.id == tab.id }
        // A new pin goes last among the pins; an unpinned tab goes first among the rest.
        // Both are the boundary between the two groups.
        tabs.insert(tab, at: firstUnpinnedIndex)
        scheduleSave()
    }

    /// Reorder within the pinned group or within the normal group. Pins stay on the left.
    /// Inserts the tab in front of `target`. A different pin group is left unchanged.
    func moveTab(_ id: UUID, before target: UUID) {
        guard let from = tabs.firstIndex(where: { $0.id == id }),
              let to = tabs.firstIndex(where: { $0.id == target }),
              from != to, tabs[from].isPinned == tabs[to].isPinned else { return }
        let tab = tabs.remove(at: from)
        let destination = tabs.firstIndex(where: { $0.id == target }) ?? tabs.count
        tabs.insert(tab, at: destination)
        scheduleSave()
    }

    /// `index` is the slot the tab should occupy after the move. A pinned tab cannot
    /// cross into the unpinned group, and the other way around.
    func moveTab(_ id: UUID, to index: Int) {
        guard let from = tabs.firstIndex(where: { $0.id == id }) else { return }
        let pinned = tabs[from].isPinned
        let group = tabs.indices.filter { tabs[$0].isPinned == pinned }
        guard let lower = group.first, let upper = group.last else { return }
        let dest = min(max(index, lower), upper)
        guard dest != from else { return }
        let tab = tabs.remove(at: from)
        tabs.insert(tab, at: dest)
        regroupAfterMove(tab)
        scheduleSave()
    }

    // MARK: Moving tabs between windows

    /// Takes a live tab out of this window so another window can adopt it. Unlike closing,
    /// the page keeps running and nothing goes on the reopen stack. The window may be left
    /// empty; the caller closes it.
    @discardableResult
    func release(_ tab: BrowserTab) -> Bool {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return false }
        backgroundAudioIDs.remove(tab.id)
        let wasSelected = tab.id == selectedID
        tabs.remove(at: index)
        tab.groupID = nil
        pruneGroups()
        tab.onSessionRelevantChange = nil
        tab.onZoomChanged = nil
        if tab.webView.fullscreenState == .notInFullscreen { tab.webView.removeFromSuperview() }
        if stripDrag?.tabID == tab.id { stripDrag = nil }
        if wasSelected {
            if tabs.isEmpty {
                selectedID = nil
            } else if !tabs.contains(where: { !$0.isHiddenFromStrip }) {
                // Only hidden tabs are left: they stay here, behind a new tab.
                newTab(select: true, focusAddressBar: false)
            } else {
                // Same as closing: the tab to the right, else the one to the left.
                selectNeighbor(of: index)
            }
        }
        scheduleSave()
        return true
    }

    /// Takes in a live tab released by another window, at `index` within its pin group.
    func adopt(_ tab: BrowserTab, at index: Int, select shouldSelect: Bool) {
        guard !tabs.contains(where: { $0.id == tab.id }) else { return }
        tab.controller.host = self
        append(tab, at: index)
        if shouldSelect { select(tab) } else { park(tab) }
        scheduleSave()
    }

    func toggleMute(_ tab: BrowserTab) {
        guard let host = SiteHost.key(for: tab.url ?? tab.displayURL) else { return }
        let muted = !siteSettings.policy(for: host).audioMuted
        siteSettings.setAudioMuted(muted, host: host)
        for open in tabs where SiteHost.key(for: open.url ?? open.displayURL) == host {
            open.setMuted(muted)
        }
    }

    /// Speaker icon for the visible tab and for background players.
    /// Other quiet background tabs are not asked. That request would wake a suspended web process.
    /// Hidden tabs are asked too: they are never suspended, and their speaker shows on the hidden-tabs button.
    /// A background player that goes quiet is not suspended: the gap between songs, a buffer,
    /// or a pause from the media keys would otherwise stop it for good.
    func sampleVisibleAudio() {
        let shown = visiblePanes
        for pane in shown where !pane.isStartPage {
            pane.refreshAudible()
        }
        for tab in tabs where (backgroundAudioIDs.contains(tab.id) || tab.isHiddenFromStrip) && !shown.contains(where: { $0.id == tab.id }) {
            tab.refreshAudible()
        }
    }

    /// A deselected tab keeps playing when it was playing. A quiet tab is checked once more
    /// shortly after, so a video that was buffering or a play clicked just before switching is not frozen.
    func park(_ tab: BrowserTab, recheck: Bool = true) {
        // A hidden tab was put away to keep running. It is never suspended.
        if tab.isHiddenFromStrip {
            tab.resumeFromHidden()
            return
        }
        tab.refreshAudible { [weak self] playing in
            guard let self, !self.isShowing(tab), self.tabs.contains(where: { $0.id == tab.id }) else { return }
            if tab.isHiddenFromStrip { return tab.resumeFromHidden() }
            if playing {
                self.backgroundAudioIDs.insert(tab.id)
                tab.resumeFromHidden()
            } else if recheck {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, !self.isShowing(tab), !tab.isHiddenFromStrip else { return }
                        self.park(tab, recheck: false)
                    }
                }
            } else if !self.backgroundAudioIDs.contains(tab.id) {
                tab.suspendBecauseHidden()
            }
        }
    }

    // MARK: Tab sleeping (Chrome's Memory Saver)

    /// Unloads background tabs that have not been selected for `settings.sleepTabsAfterMinutes`.
    /// `force` sleeps every eligible background tab now, as Chrome does under memory pressure.
    func sleepIdleTabs(now: Date = Date(), force: Bool = false) {
        let minutes = settings.sleepTabsAfterMinutes
        guard force || minutes > 0 else { return }
        let cutoff = now.addingTimeInterval(-Double(minutes) * 60)
        var slept = false
        for tab in tabs where !isShowing(tab) && (force || tab.lastActiveAt < cutoff) && mayAutoSleep(tab) {
            if tab.sleep() { slept = true }
        }
        if slept { scheduleSave() }
    }

    /// Playing tabs, hidden tabs and sites on the keep-awake list stay loaded. So do the tabs
    /// Chrome protects: one using the camera, microphone or screen sharing, and one with a form
    /// the person has typed into and not sent.
    func mayAutoSleep(_ tab: BrowserTab) -> Bool {
        guard tab.canSleep, !tab.isHiddenFromStrip, !backgroundAudioIDs.contains(tab.id) else { return false }
        if tab.isSharingScreen || tab.webView.cameraCaptureState != .none || tab.webView.microphoneCaptureState != .none {
            return false
        }
        if tab.hasFormEdits { return false }
        // A watched tab is reloaded on a timer; sleeping it would only make the next check slower.
        if TabWatches.shared.isWatching(tab.id) { return false }
        // The assistant's tabs stay loaded while it works in them.
        if allTasks.contains(where: { $0.agentTurnTabs != nil && (tab.id == $0.agentTabID || tab.id == $0.agentStageID) }) {
            return false
        }
        if let host = SiteHost.key(for: tab.url ?? tab.displayURL),
           settings.keepAwakeSites.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return false }
        return true
    }

    /// Takes a small picture of a tab that is still on screen, for its hover card.
    func capturePreview(of tab: BrowserTab) {
        guard !tab.isStartPage, tab.internalPage == nil, tab.webView.window != nil else { return }
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = 320
        tab.webView.takeSnapshot(with: config) { [weak tab] image, _ in
            MainActor.assumeIsolated { if let image { tab?.previewImage = image } }
        }
    }

    /// Refresh interaction blobs, then write the session. Used when the window resigns and on a slow timer.
    func rememberInteractions() {
        for tab in tabs { tab.rememberInteraction() }
        saveNow()
    }

    func tabSearchHits() -> [TabSearchHit] {
        let query = tabSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let windows = app?.stores ?? [self]
        var hits: [TabSearchHit] = []
        for window in windows {
            for tab in window.tabs {
                let title = tab.displayTitle.lowercased()
                let url = tab.displayURL?.absoluteString.lowercased() ?? ""
                if query.isEmpty || title.contains(query) || url.contains(query) {
                    hits.append(TabSearchHit(store: window, tab: tab, profile: window.profile))
                }
            }
        }
        return hits
    }

    func selectSearchHit(_ hit: TabSearchHit) {
        isTabSearchVisible = false
        tabSearchQuery = ""
        hit.store.select(hit.tab)
        hit.store.window?.makeKeyAndOrderFront(nil)
    }

    func showTabSearch() {
        isTabSearchVisible = true
        tabSearchQuery = ""
    }

    private func append(_ tab: BrowserTab, at index: Int) {
        if tab.scriptHost == nil { tab.scriptHost = pageScripts }
        tab.onSessionRelevantChange = { [weak self] in self?.scheduleSave() }
        tab.onZoomChanged = { [weak self, weak tab] zoom in
            guard let self, let tab, let host = SiteHost.key(for: tab.url ?? tab.displayURL) else { return }
            self.siteSettings.setZoom(Double(zoom), host: host)
        }
        let at = min(max(0, index), tabs.count)
        if tab.isPinned {
            tabs.insert(tab, at: min(at, firstUnpinnedIndex))
        } else {
            tabs.insert(tab, at: max(at, firstUnpinnedIndex))
        }
    }

    // MARK: Address bar / start page

    /// Interprets address-bar text and acts on it in the selected tab.
    @discardableResult
    func submitAddress(_ text: String) -> AddressInput {
        if let match = SiteSearch.match(text, in: settings.siteSearches), let url = match.search.url(for: match.query) {
            navigateSelected(to: url)
            return .navigate(url)
        }
        let input = InputClassifier.classify(text)
        switch input {
        case .navigate(let url):
            navigateSelected(to: cleanedTypedAddress(url))
        case .prompt(let text):
            // Not an address: search the web with the chosen engine (Tor windows have their own).
            if let url = webSearchURL(for: text) { navigateSelected(to: url) }
        case .localFile(let file):
            openTypedFile(file)
        case .rejected(let reason):
            post(Notice(text: reason, symbol: .hand, kind: .error))
        case .empty:
            break
        }
        return input
    }

    func navigateSelected(to url: URL) {
        if let page = InternalPage(url: url) {
            open(page, inSelectedTab: true)
            return
        }
        guard let tab = selectedTab ?? tabs.first else { return }
        if tab.internalPage != nil { setInternalPage(nil, on: tab) }
        if url.scheme?.lowercased() == "http" { tab.armTypedHTTP() }
        tab.load(url)
        tab.webView.window?.makeFirstResponder(tab.webView)
    }

    func requestAddressFocus() { addressFocusToken += 1 }

    // MARK: Internal pages (groyp://)

    /// Opens a browser page in a tab of its own, as Chrome does: switches to a tab that already
    /// shows that page, else uses the selected tab if it is a blank new tab, else opens a new tab.
    /// `inSelectedTab` is for an address typed into the address bar: that tab turns into the page.
    func open(_ page: InternalPage, inSelectedTab: Bool = false) {
        if case .settings(let section) = page { settingsTab = section }
        isFindBarVisible = false
        isTabSearchVisible = false
        if let current = selectedTab, let shown = current.internalPage, shown.isSameKind(as: page) {
            // Already there; only the settings section can change.
        } else if !inSelectedTab, let existing = tabs.first(where: { $0.internalPage?.isSameKind(as: page) == true }) {
            select(existing)
        } else if let current = selectedTab, inSelectedTab || (current.isStartPage && current.internalPage == nil) {
            setInternalPage(page, on: current)
        } else {
            let tab = newTab(select: true, after: selectedTab, focusAddressBar: false)
            setInternalPage(page, on: tab)
        }
        addressFocused = false
        NSApp.keyWindow?.makeFirstResponder(nil) // keys go to the page, not the web view underneath
    }

    /// Leaves the browser page in the selected tab and shows what is underneath: the web page, or the new-tab page.
    func closeInternalPage() {
        guard let tab = selectedTab, tab.internalPage != nil else { return }
        setInternalPage(nil, on: tab)
        tab.webView.window?.makeFirstResponder(tab.webView)
    }

    private func setInternalPage(_ page: InternalPage?, on tab: BrowserTab) {
        guard tab.internalPage != page else { return }
        objectWillChange.send() // `isSettingsVisible` and `internalPage` are derived from the tab
        tab.internalPage = page
    }

    /// What the address bar shows while a browser page covers the selected tab.
    var internalPage: InternalPage? {
        switch selectedTab?.internalPage {
        case .settings: .settings(settingsTab)
        case let page: page
        }
    }

    func showSettings(_ section: SettingsTab? = nil, inSelectedTab: Bool = false) {
        open(.settings(section ?? settingsTab), inSelectedTab: inSelectedTab)
    }

    func hideSettings() {
        guard isSettingsVisible else { return }
        closeInternalPage()
    }

    func toggleSettings() { isSettingsVisible ? hideSettings() : showSettings() }

    /// History ▸ Clear Data for This Site and the browser menu item of the same name.
    func confirmClearSiteData() {
        guard let tab = selectedTab, let host = SiteHost.key(for: tab.url ?? tab.displayURL) else { return }
        prompter.confirm(
            title: "Clear data for \(host)?",
            message: "Removes cookies and site data for this site in this profile. Saved passwords stay.",
            confirmTitle: "Clear", cancelTitle: "Cancel", style: .warning
        ) { [weak self] ok in
            if ok { self?.clearWebsiteData(matching: host) }
        }
    }

    func showFindBar() {
        if showNoteFind() { return }
        // As on the Mac generally, the find text from another app (or ⌘E) is where a new search starts.
        if !isFindBarVisible, findQuery.isEmpty,
           let shared = NSPasteboard(name: .find).string(forType: .string), !shared.isEmpty {
            findQuery = String(shared.prefix(200))
        }
        isFindBarVisible = true
        findFocusToken += 1
    }

    @Published var findQuery = ""
    @Published private(set) var lastFindMatched = true
    @Published private(set) var findResultToken = 0

    /// Matches for the find query on this page (Chrome's "3 of 12"), and which one is highlighted.
    @Published private(set) var findMatchCount = 0
    @Published private(set) var findMatchIndex = 0
    /// The query and page the count belongs to. A new query starts again at the first match.
    private var countedQuery: (text: String, tab: UUID, url: URL?)?

    func findInPage(backwards: Bool) {
        guard let tab = selectedTab else { return }
        if !isFindBarVisible { showFindBar() }
        guard !findQuery.isEmpty else {
            findMatchCount = 0
            findMatchIndex = 0
            return
        }
        let query = findQuery
        let fresh = countedQuery.map { $0.text != query || $0.tab != tab.id || $0.url != tab.url } ?? true
        tab.find(query, backwards: backwards) { [weak self] matched in
            guard let self, self.findQuery == query else { return }
            self.lastFindMatched = matched
            self.findResultToken += 1
            if !matched {
                self.findMatchCount = 0
                self.findMatchIndex = 0
                self.countedQuery = nil
                return
            }
            if fresh {
                self.countedQuery = (query, tab.id, tab.url)
                self.findMatchIndex = backwards ? 0 : 1
                tab.countMatches(query) { [weak self] count in
                    guard let self, self.findQuery == query else { return }
                    self.findMatchCount = max(count, 1)
                    if self.findMatchIndex == 0 { self.findMatchIndex = self.findMatchCount }
                    self.findMatchIndex = min(self.findMatchIndex, self.findMatchCount)
                }
            } else if self.findMatchCount > 0 {
                let next = self.findMatchIndex + (backwards ? -1 : 1)
                self.findMatchIndex = next < 1 ? self.findMatchCount : (next > self.findMatchCount ? 1 : next)
            }
        }
    }

    /// ⌘E: the page's selection becomes the find text, as in Safari and Chrome on the Mac.
    func useSelectionForFind() {
        guard let tab = selectedTab, !tab.isStartPage else { return }
        tab.selectedText { [weak self] text in
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let self, !trimmed.isEmpty else { return }
            let query = String(trimmed.prefix(200))
            let board = NSPasteboard(name: .find)
            board.clearContents()
            board.setString(query, forType: .string)
            self.findQuery = query
            self.countedQuery = nil
            if self.isFindBarVisible { self.findInPage(backwards: false) }
            self.findQueryToken += 1
        }
    }

    /// Bumped when the find text is set from outside the bar (⌘E), so the bar shows it.
    @Published private(set) var findQueryToken = 0

    func hideFindBar() {
        isFindBarVisible = false
        if let tab = selectedTab { tab.webView.window?.makeFirstResponder(tab.webView) }
    }

    // MARK: TabHost

    func openPopupTab(configuration: WKWebViewConfiguration, from opener: BrowserTab, initialURL: URL?) -> BrowserTab {
        let tab = BrowserTab(configuration: configuration, host: self)
        // The popup shares its opener's content controller, which may belong to another window.
        tab.scriptHost = opener.scriptHost
        tab.markOpenedByPage(url: initialURL)
        let index = (tabs.firstIndex { $0.id == opener.id } ?? tabs.count - 1) + 1
        append(tab, at: index)
        if let group = opener.groupID, !opener.isPinned { tab.groupID = group }
        // From the assistant's tab, the popup is the assistant's, and the person isn't pulled to it.
        if adoptAgentPopup(tab, from: opener) ?? true { select(tab) }
        scheduleSave()
        return tab
    }

    func makeWebViewConfiguration() -> WKWebViewConfiguration {
        WebViewFactory.makeConfiguration(contentController: pageScripts.contentController, dataStore: dataStore)
    }

    func pageStartedLoading() {
        pageScripts.notifications.expireTemporary()
    }

    func pageDidFinishLoading(_ tab: BrowserTab) {
        if tab.url?.scheme?.hasPrefix("http") == true {
            ReaderMode.checkAvailable(in: tab.webView) { [weak tab] available in tab?.readerAvailable = available }
        }
        if tab.id == selectedID {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self, weak tab] in
                MainActor.assumeIsolated {
                    guard let self, let tab, tab.id == self.selectedID else { return }
                    self.capturePreview(of: tab)
                }
            }
        }
        if let history, let url = tab.url {
            history.record(url: url, title: tab.title)
        }
        if let host = SiteHost.key(for: tab.url) {
            let policy = siteSettings.policy(for: host)
            tab.applySavedZoom(for: host, zoom: policy.zoom)
            tab.setMuted(policy.audioMuted)
        }
    }

    func openInNewWindow(_ url: URL) {
        if let app {
            app.openWindow(profile: profile, url: url)
        } else {
            newTab(url: url, select: true, focusAddressBar: false)
        }
    }

    func sitePolicy(for host: String) -> SitePolicy { siteSettings.policy(for: host) }

    var sendsGlobalPrivacyControl: Bool { settings.sendGlobalPrivacyControl }

    func fingerprintingLevel(forSite site: String?) -> FingerprintingLevel {
        guard let site else { return settings.fingerprintingLevel }
        return siteSettings.policy(for: site).fingerprinting ?? settings.fingerprintingLevel
    }

    var security: SecurityMeasures { settings.security }

    /// A short message with a button to the switch that did it. At most one every few
    /// seconds for the same kind, so a page retrying in a loop can't flood the window.
    func noteSecurityBlock(_ block: SecurityBlock) {
        let now = Date()
        if let last = lastSecurityBlock, last.block == block, now.timeIntervalSince(last.at) < 3 { return }
        lastSecurityBlock = (block, now)
        post(Notice(text: block.text, symbol: block.symbol, kind: .info, actionTitle: "Settings",
                    action: { [weak self] in self?.showSettings(.security) }))
    }

    func allowsAudibleAutoplay(host: String?) -> Bool {
        let choice = host.map { siteSettings.policy(for: $0).autoplay } ?? .ask
        switch choice {
        case .allow: return true
        case .deny: return false
        case .ask: return !settings.blockAutoplaySound
        }
    }

    /// Removes cookies and other website data. `host == nil` clears the whole profile store.
    func clearWebsiteData(matching host: String?) {
        if let host {
            SiteDataWiper.wipe(host: host, store: dataStore) { _ in }
        } else {
            dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) { }
        }
    }

    func rememberSite(_ choice: SiteChoice, kind: SitePermissionKind, host: String) {
        siteSettings.set(choice, kind: kind, host: host)
    }

    func setPopups(_ choice: SiteChoice, host: String) {
        siteSettings.set(choice, kind: .popups, host: host)
        let key = SiteHost.stripWWW(host)
        for tab in tabs where SiteHost.key(for: tab.url ?? tab.displayURL) == key {
            tab.webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically = choice == .allow
        }
    }

    func recordVisit(url: URL, title: String) {
        history?.record(url: url, title: title)
    }

    func openInNewTab(_ url: URL, from opener: BrowserTab, select: Bool) {
        let tab = newTab(url: url, select: select, after: opener, focusAddressBar: false)
        _ = adoptAgentPopup(tab, from: opener)
    }

    func post(_ notice: Notice) {
        self.notice = notice
        let id = notice.id
        DispatchQueue.main.asyncAfter(deadline: .now() + (notice.action == nil ? 3.5 : 6)) { [weak self] in
            if self?.notice?.id == id { self?.notice = nil }
        }
    }

    // MARK: Session persistence

    func snapshot() -> SessionSnapshot {
        var saved: [SessionSnapshot.Tab] = []
        var selected = 0
        for tab in tabs {
            guard var record = tab.sessionRecord() else { continue }
            record.group = group(of: tab)
            record.split = splitRecord(for: tab)
            if tab.id == selectedID { selected = saved.count }
            saved.append(record)
        }
        return SessionSnapshot(tabs: saved, selectedIndex: selected)
    }

    func scheduleSave() {
        // In the app, windows are saved together through AppModel; `session` is only set in tests.
        if let app {
            app.scheduleSave()
            return
        }
        guard session != nil else { return }
        saveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveNow() }
        }
        saveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75, execute: item)
    }

    func saveNow() {
        if let app {
            app.saveNow()
            return
        }
        guard let session else { return }
        let snap = snapshot()
        if snap.tabs.isEmpty { session.clear() } else { session.save(snap) }
    }

    // MARK: Agent glow

    /// Lights the page edge. Nested tools share one glow, and it stays up briefly after the last one.
    func beginAgentAttention() {
        agentAttentionDepth += 1
        agentAttentionGeneration += 1
        agentAttention = true
    }

    func endAgentAttention() {
        agentAttentionDepth = max(0, agentAttentionDepth - 1)
        guard agentAttentionDepth == 0 else { return }
        let generation = agentAttentionGeneration
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard generation == self.agentAttentionGeneration, self.agentAttentionDepth == 0 else { return }
            self.agentAttention = false
        }
    }
}

// MARK: - Tab groups (Chrome style)

extension TabStore {
    func group(of tab: BrowserTab) -> TabGroup? {
        guard let id = tab.groupID else { return nil }
        return groups.first { $0.id == id }
    }

    func tabs(in groupID: UUID) -> [BrowserTab] { tabs.filter { $0.groupID == groupID } }

    /// A tab hidden because its group is collapsed.
    func isHiddenByGroup(_ tab: BrowserTab) -> Bool { group(of: tab)?.collapsed == true }

    /// The strip's contents in order: each group's chip before its first tab, then its tabs
    /// (none while collapsed).
    var stripItems: [StripItem] {
        var items: [StripItem] = []
        var lastGroup: UUID?
        for tab in tabs where !tab.isHiddenFromStrip {
            if let id = tab.groupID, id != lastGroup, let group = groups.first(where: { $0.id == id }) {
                items.append(.header(group))
            }
            lastGroup = tab.groupID
            if !isHiddenByGroup(tab) { items.append(.tab(tab)) }
        }
        return items
    }

    /// "Add Tab to New Group": the tab starts a group of its own where it stands.
    @discardableResult
    func addToNewGroup(_ tab: BrowserTab) -> TabGroup? {
        guard !tab.isPinned, tabs.contains(where: { $0.id == tab.id }) else { return nil }
        if tab.groupID != nil { removeFromGroup(tab) }
        let group = TabGroup(color: TabGroupColor.next(after: groups.map(\.color)))
        groups.append(group)
        tab.groupID = group.id
        editingGroupID = group.id
        scheduleSave()
        return group
    }

    /// Moves the tab to the end of `group` and makes it a member.
    func addTab(_ tab: BrowserTab, to groupID: UUID) {
        guard !tab.isPinned, tab.groupID != groupID, groups.contains(where: { $0.id == groupID }) else { return }
        tabs.removeAll { $0.id == tab.id }
        let last = tabs.lastIndex { $0.groupID == groupID } ?? (tabs.count - 1)
        tabs.insert(tab, at: last + 1)
        tab.groupID = groupID
        pruneGroups()
        scheduleSave()
    }

    /// Takes the tab out of its group. A tab from the middle of the group moves to just after it,
    /// so the rest of the group stays together.
    func removeFromGroup(_ tab: BrowserTab) {
        guard let id = tab.groupID else { return }
        tabs.removeAll { $0.id == tab.id }
        let last = tabs.lastIndex { $0.groupID == id }
        let first = tabs.firstIndex { $0.groupID == id }
        let original = tabs.count
        tabs.insert(tab, at: last.map { $0 + 1 } ?? first ?? min(original, max(firstUnpinnedIndex, 0)))
        tab.groupID = nil
        pruneGroups()
        scheduleSave()
    }

    func ungroup(_ groupID: UUID) {
        for tab in tabs where tab.groupID == groupID { tab.groupID = nil }
        groups.removeAll { $0.id == groupID }
        if editingGroupID == groupID { editingGroupID = nil }
        scheduleSave()
    }

    func closeGroup(_ groupID: UUID) {
        editingGroupID = nil
        for tab in tabs(in: groupID) { closeTab(tab) }
        groups.removeAll { $0.id == groupID }
    }

    func newTab(inGroup groupID: UUID) {
        guard let last = tabs.lastIndex(where: { $0.groupID == groupID }) else { return }
        if let i = groups.firstIndex(where: { $0.id == groupID }) { groups[i].collapsed = false }
        let tab = newTab(select: true, after: tabs[last])
        tab.groupID = groupID
        scheduleSave()
    }

    func updateGroup(_ groupID: UUID, _ change: (inout TabGroup) -> Void) {
        guard let i = groups.firstIndex(where: { $0.id == groupID }) else { return }
        change(&groups[i])
        scheduleSave()
    }

    /// Collapses or expands a group. Collapsing the group of the selected tab moves the
    /// selection to the nearest tab outside it, or a new tab when there is none, as in Chrome.
    func toggleCollapsed(_ groupID: UUID) {
        guard let i = groups.firstIndex(where: { $0.id == groupID }) else { return }
        let collapsing = !groups[i].collapsed
        if collapsing, let selected = selectedTab, selected.groupID == groupID {
            let index = tabs.firstIndex { $0.id == selected.id } ?? 0
            let after = tabs[index...].first { $0.groupID != groupID && !isHiddenByGroup($0) && !$0.isHiddenFromStrip }
            let before = tabs[..<index].last { $0.groupID != groupID && !isHiddenByGroup($0) && !$0.isHiddenFromStrip }
            groups[i].collapsed = true
            if let next = after ?? before { select(next) } else { newTab(select: true, focusAddressBar: false) }
        } else {
            groups[i].collapsed = collapsing
        }
        scheduleSave()
    }

    /// After a drag: a tab dropped between two tabs of one group joins it, and a grouped tab
    /// dropped away from the rest of its group leaves it.
    func regroupAfterMove(_ tab: BrowserTab) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }), !tab.isPinned else { return }
        // Hidden tabs keep their place in `tabs` but have no group; look past them.
        let left = tabs[..<index].last { !$0.isHiddenFromStrip }?.groupID
        let right = tabs[(index + 1)...].first { !$0.isHiddenFromStrip }?.groupID
        if let left, left == right {
            tab.groupID = left
        } else if let own = tab.groupID, left != own, right != own {
            tab.groupID = tabs.contains(where: { $0.id != tab.id && $0.groupID == own }) ? nil : own
        }
        pruneGroups()
    }

    /// Drops groups with no tabs left.
    func pruneGroups() {
        let used = Set(tabs.compactMap(\.groupID))
        if groups.contains(where: { !used.contains($0.id) }) {
            groups.removeAll { !used.contains($0.id) }
        }
        if let editing = editingGroupID, !used.contains(editing) { editingGroupID = nil }
        pruneSplits()
    }
}
