import AppKit
import UniformTypeIdentifiers
import WebKit
import Combine

/// A transient message shown at the bottom of the window.
struct Notice: Identifiable {
    enum Kind { case info, success, error }
    let id = UUID()
    var text: String
    var symbol: String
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
    @Published var notice: Notice?
    @Published var isFindBarVisible = false
    /// The selected tab shows Settings (browser menu, ⌘, or `parallax://settings`).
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
    /// Width of an unpinned tab as last laid out. The drag math works in tab steps.
    var openTabWidth: CGFloat = TabMetrics.openWidth
    /// Where this window should appear. Set for a window made from a torn-off tab.
    var pendingFrame: NSRect?
    private var agentAttentionDepth = 0
    private var agentAttentionGeneration = 0

    let downloads: DownloadManager
    let prompter: UserPrompting
    let settings: BrowserSettings
    let profile: BrowserProfile
    /// The local profile whose settings this window uses. A private window's is the profile
    /// it was opened from; every other window's is its own profile.
    let ownerProfile: BrowserProfile
    let dataStore: WKWebsiteDataStore
    let assistant: AssistantSession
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
    private var trackerObserver: AnyCancellable?
    private let session: SessionStore?
    private var saveWorkItem: DispatchWorkItem?
    /// Background tabs that were playing when they were left. They keep playing; every other hidden tab has its media suspended.
    private var backgroundAudioIDs = Set<UUID>()
    private var terminateObserver: NSObjectProtocol?
    /// Called instead of closing when the only tab left is a start page (the live app quits).
    /// Nil keeps the old behaviour of leaving a fresh start page, which tests rely on.
    var onCloseLastStartPage: (() -> Void)?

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
        let settings = settings ?? BrowserSettings(defaults: UserDefaults(suiteName: "parallax.ephemeral.\(UUID().uuidString)")!)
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
        self.downloads.onNotice = { [weak self] in self?.post($0) }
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
            self?.post(Notice(text: text, symbol: "bell", kind: .info))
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
                append(tab, at: tabs.count)
            }
            let index = min(max(0, snap.selectedIndex), tabs.count - 1)
            select(tabs[index])
        } else {
            newTab(select: true, focusAddressBar: false)
        }

        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // In the app, AppDelegate saves every window once through AppModel. Only a store
            // without an app (tests, automation) saves itself here.
            MainActor.assumeIsolated { if self?.app == nil { self?.saveNow() } }
        }
        assistant.performTool = { [weak self] name, args in
            guard let self else { return ["ok": false, "error": "Browser window is gone"] }
            return await AgentActions.perform(name, args, store: self, caller: .panel)
        }
    }

    /// The address-bar matches for the text currently in the field.
    /// Bookmarks come first, then history, without repeating a page.
    func historySuggestions() -> [HistoryEntry] {
        guard addressFocused else { return [] }
        let saved = (bookmarks?.suggestions(matching: addressDraft) ?? []).map {
            HistoryEntry(url: $0.url, title: $0.title, visitCount: 0, lastVisit: $0.added)
        }
        let seen = Set(saved.map(\.id))
        let visited = (history?.suggestions(matching: addressDraft) ?? []).filter { !seen.contains($0.id) }
        return Array((saved + visited).prefix(8))
    }

    func isBookmarked(_ url: URL?) -> Bool { bookmarks?.contains(url) ?? false }

    /// ⌘D and the star button, as in Chrome: saves the page if it isn't saved yet, then opens the
    /// edit bubble under the star (name, folder, Remove).
    func toggleBookmark() {
        guard let bookmarks, let tab = selectedTab, !tab.isStartPage, tab.internalPage == nil else { return }
        let url = tab.url ?? tab.displayURL
        guard let clean = SessionStore.sanitize(url) else {
            post(Notice(text: "Only web pages can be bookmarked", symbol: "star", kind: .error))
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
            post(Notice(text: "No open web pages to bookmark", symbol: "star", kind: .error))
            return
        }
        let suggested = "Tabs from " + Date().formatted(date: .abbreviated, time: .omitted)
        prompter.textInput(title: "Bookmark all tabs", message: "Name the new folder on your bookmarks bar.",
                           defaultText: suggested) { [weak self, weak bookmarks] name in
            guard let self, let bookmarks, let name else { return }
            let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if bookmarks.bookmarkAll(pages, folderTitle: title.isEmpty ? suggested : title) != nil {
                self.post(Notice(text: "Bookmarked \(pages.count) tabs", symbol: "star.fill", kind: .success,
                                 actionTitle: "Show", action: { [weak self] in self?.showBookmarks() }))
            }
        }
    }

    /// ⇧⌘B.
    func toggleBookmarksBar() { settings.showBookmarksBar.toggle() }

    /// parallax://bookmarks, the bookmark manager, in its own tab.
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
                self?.post(Notice(text: "Couldn’t read that file", symbol: "star", kind: .error))
                return
            }
            let count = bookmarks.importHTML(html)
            self?.post(Notice(text: count == 0 ? "No new bookmarks in that file" : "Imported \(count) bookmark\(count == 1 ? "" : "s")",
                              symbol: "star.fill", kind: count == 0 ? .info : .success))
        }
        if let window = window ?? NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: finish) } else { finish(panel.runModal()) }
    }

    /// Writes every bookmark to an HTML file other browsers can import.
    func exportBookmarks() {
        guard let bookmarks else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.html]
        panel.nameFieldStringValue = "Parallax Bookmarks.html"
        panel.canCreateDirectories = true
        let html = bookmarks.exportHTML()
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try html.write(to: url, atomically: true, encoding: .utf8)
                self?.post(Notice(text: "Exported bookmarks", symbol: "star.fill", kind: .success))
            } catch {
                self?.post(Notice(text: "Couldn’t save the file", symbol: "star", kind: .error))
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
    var selectedIndex: Int? { tabs.firstIndex { $0.id == selectedID } }

    // MARK: Tab lifecycle

    @discardableResult
    func newTab(url: URL? = nil, select shouldSelect: Bool = true, after opener: BrowserTab? = nil,
                focusAddressBar: Bool = true) -> BrowserTab {
        let tab = BrowserTab(host: self)
        append(tab, at: insertionIndex(after: opener))
        if let url { tab.load(url, fromNewTab: false) }
        if shouldSelect { select(tab) }
        if shouldSelect && url == nil && focusAddressBar { requestAddressFocus() }
        scheduleSave()
        return tab
    }

    func select(_ tab: BrowserTab) {
        guard tabs.contains(where: { $0.id == tab.id }) else { return }
        if selectedID != tab.id {
            printJob = nil // the preview belongs to the page it was opened on
            let previous = selectedTab
            selectedID = tab.id
            scheduleSave()
            if let previous { park(previous) }
        }
        backgroundAudioIDs.remove(tab.id)
        tab.resumeFromHidden()
        tab.activate()
    }

    func select(index: Int) {
        guard tabs.indices.contains(index) else { return }
        select(tabs[index])
    }

    func selectNext() {
        guard let i = selectedIndex, tabs.count > 1 else { return }
        select(index: (i + 1) % tabs.count)
    }

    func selectPrevious() {
        guard let i = selectedIndex, tabs.count > 1 else { return }
        select(index: (i - 1 + tabs.count) % tabs.count)
    }

    /// Cmd+1…8 select that tab; Cmd+9 selects the last tab (Safari/Chrome convention).
    func selectNumbered(_ n: Int) {
        if n == 9 { select(index: tabs.count - 1) } else { select(index: n - 1) }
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

    /// Closes other unpinned tabs. Pinned tabs stay.
    func closeOtherTabs(keeping tab: BrowserTab? = nil) {
        guard let tab = tab ?? selectedTab else { return }
        let ids = tabs.filter { $0.id != tab.id && !$0.isPinned }.map(\.id)
        for id in ids {
            if let other = tabs.first(where: { $0.id == id }) { closeTab(other) }
        }
    }

    /// parallax://history in its own tab. Private windows keep no history.
    func showHistory() {
        guard history != nil else { return }
        open(.history)
    }

    /// parallax://downloads in its own tab.
    func showDownloads() {
        isDownloadsVisible = false
        open(.downloads)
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
                            self?.post(Notice(text: "Saved \(url.lastPathComponent)", symbol: "doc.richtext", kind: .success))
                        } catch {
                            self?.post(Notice(text: "Couldn’t save the PDF", symbol: "doc.richtext", kind: .error))
                        }
                    case .failure:
                        self?.post(Notice(text: "Couldn’t create a PDF of this page", symbol: "doc.richtext", kind: .error))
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
        guard let tab = selectedTab, !tab.isStartPage else { return }
        PictureInPicture.toggle(in: tab.webView) { [weak self] in
            self?.post(Notice(text: "This page has no video that can float", symbol: "play.rectangle", kind: .info))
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
        if tabs.count == 1, tab.isStartPage, tab.internalPage == nil, let quit = onCloseLastStartPage {
            quit()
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
        tabs.remove(at: index)
        tab.tearDown()

        if tabs.isEmpty {
            // Closing the last tab leaves a fresh start page rather than an empty window.
            newTab(select: true)
        } else if wasSelected {
            // Prefer the tab to the right (now at `index`), else the one to the left.
            select(tabs[min(index, tabs.count - 1)])
        }
        scheduleSave()
    }

    func reopenLastClosed() {
        guard let closed = closedTabs.popLast() else { return }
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

    private var firstUnpinnedIndex: Int { tabs.firstIndex { !$0.isPinned } ?? tabs.count }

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
        tab.onSessionRelevantChange = nil
        tab.onZoomChanged = nil
        if tab.webView.fullscreenState == .notInFullscreen { tab.webView.removeFromSuperview() }
        if stripDrag?.tabID == tab.id { stripDrag = nil }
        if wasSelected {
            if tabs.isEmpty {
                selectedID = nil
            } else {
                // Same as closing: the tab to the right, else the one to the left.
                select(tabs[min(index, tabs.count - 1)])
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
    /// Hidden quiet tabs are not asked. That request would wake a suspended web process.
    /// A background player that goes quiet is not suspended: the gap between songs, a buffer,
    /// or a pause from the media keys would otherwise stop it for good.
    func sampleVisibleAudio() {
        if let selected = selectedTab, !selected.isStartPage {
            selected.refreshAudible()
        }
        for tab in tabs where backgroundAudioIDs.contains(tab.id) && tab.id != selectedID {
            tab.refreshAudible()
        }
    }

    /// A deselected tab keeps playing when it was playing. A quiet tab is checked once more
    /// shortly after, so a video that was buffering or a play clicked just before switching is not frozen.
    private func park(_ tab: BrowserTab, recheck: Bool = true) {
        tab.refreshAudible { [weak self] playing in
            guard let self, self.selectedID != tab.id, self.tabs.contains(where: { $0.id == tab.id }) else { return }
            if playing {
                self.backgroundAudioIDs.insert(tab.id)
                tab.resumeFromHidden()
            } else if recheck {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.selectedID != tab.id else { return }
                        self.park(tab, recheck: false)
                    }
                }
            } else if !self.backgroundAudioIDs.contains(tab.id) {
                tab.suspendBecauseHidden()
            }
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
        let input = InputClassifier.classify(text)
        switch input {
        case .navigate(let url):
            navigateSelected(to: NavigationPolicy.droppingTrackers(from: url) ?? url)
        case .prompt(let text):
            // Not an address: search the web with the chosen engine.
            if let url = WebSearch.url(for: text, engine: settings.searchEngine) { navigateSelected(to: url) }
        case .rejected(let reason):
            post(Notice(text: reason, symbol: "hand.raised.fill", kind: .error))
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

    // MARK: Internal pages (parallax://)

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
        isFindBarVisible = true
        findFocusToken += 1
    }

    @Published var findQuery = ""
    @Published private(set) var lastFindMatched = true
    @Published private(set) var findResultToken = 0

    func findInPage(backwards: Bool) {
        guard let tab = selectedTab else { return }
        if !isFindBarVisible { showFindBar() }
        guard !findQuery.isEmpty else { return }
        tab.find(findQuery, backwards: backwards) { [weak self] matched in
            self?.lastFindMatched = matched
            self?.findResultToken += 1
        }
    }

    // MARK: Passwords

    func openPasswords() {
        PasswordHelper.openPasswordsApp(for: selectedTab?.displayURL) { [weak self] in self?.post($0) }
    }

    func fillFromClipboard() {
        guard let tab = selectedTab, !tab.isStartPage else {
            post(Notice(text: PasswordAssist.FillRefusal.notAWebPage.message, symbol: "key.slash", kind: .error)); return
        }
        PasswordHelper.fillFromClipboard(into: tab) { [weak self] in self?.post($0) }
    }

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
        select(tab)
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
        newTab(url: url, select: select, after: opener, focusAddressBar: false)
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
            guard let record = tab.sessionRecord() else { continue }
            if tab.id == selectedID { selected = saved.count }
            saved.append(record)
        }
        return SessionSnapshot(tabs: saved, selectedIndex: selected)
    }

    private func scheduleSave() {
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
