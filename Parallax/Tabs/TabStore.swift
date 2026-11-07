import AppKit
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

/// A record of a closed tab for Cmd+Shift+T. Only the URL is kept, not back/forward history.
struct ClosedTab: Equatable {
    var url: URL
    var title: String
    var index: Int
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
    /// The in-window settings page (cog button, ⌘,). Covers the content area until closed.
    @Published private(set) var isSettingsVisible = false
    @Published var settingsTab: SettingsTab = .general
    /// Incremented to ask the address bar to take focus (Cmd+L, Cmd+T).
    @Published private(set) var addressFocusToken = 0
    @Published private(set) var findFocusToken = 0

    let downloads: DownloadManager
    let prompter: UserPrompting
    let settings: BrowserSettings
    let passwords: PasswordStore
    let passwordBridge: PasswordBridge
    private var settingsObserver: AnyCancellable?
    private var youtubeAdsObserver: AnyCancellable?
    private var primeVideoAdsObserver: AnyCancellable?
    private let session: SessionStore?
    private var saveWorkItem: DispatchWorkItem?
    private var terminateObserver: NSObjectProtocol?
    /// Called instead of closing when the only tab left is a start page (the live app quits).
    /// Nil keeps the old behaviour of leaving a fresh start page, which tests rely on.
    var onCloseLastStartPage: (() -> Void)?

    static let maxClosedTabs = 25

    init(session: SessionStore?, prompter: UserPrompting, downloads: DownloadManager? = nil, restore: Bool,
         settings: BrowserSettings? = nil, passwords: PasswordStore? = nil) {
        self.session = session
        self.prompter = prompter
        self.downloads = downloads ?? DownloadManager()
        let settings = settings ?? BrowserSettings(defaults: UserDefaults(suiteName: "parallax.ephemeral.\(UUID().uuidString)")!)
        let passwords = passwords ?? .inMemory()
        self.settings = settings
        self.passwords = passwords
        self.passwordBridge = PasswordBridge(store: passwords, settings: settings)
        self.downloads.onNotice = { [weak self] in self?.post($0) }
        passwordBridge.tabForWebView = { [weak self] wv in self?.tabs.first { $0.webView === wv } }
        passwordBridge.post = { [weak self] in self?.post($0) }
        settingsObserver = settings.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.objectWillChange.send()
                self.passwordBridge.applySettings()
                if !settings.suggestSavedLogins { self.tabs.forEach { $0.autofill = nil } }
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

        if restore, let snap = session?.load() {
            for saved in snap.tabs {
                append(BrowserTab(pendingURL: saved.url, title: saved.title, host: self), at: tabs.count)
            }
            select(tabs[snap.selectedIndex])
        } else {
            newTab(select: true, focusAddressBar: false)
        }

        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveNow() }
        }
    }

    /// The app's real store: persisted session, NSAlert prompts. Under XCTest the host
    /// app starts with a throwaway session so tests never touch the user's tabs.
    static func live() -> TabStore {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-NGAutomation") {
            return TabStore(session: nil, prompter: AlertPrompter(), restore: false)
        }
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return TabStore(session: nil, prompter: ScriptedPrompter(), restore: false)
        }
        let settings = BrowserSettings()
        let store = TabStore(session: .standard, prompter: AlertPrompter(), restore: settings.restoreTabsOnLaunch,
                             settings: settings, passwords: .live())
        store.onCloseLastStartPage = { NSApp.terminate(nil) }
        return store
    }

    // MARK: Queries

    var selectedTab: BrowserTab? { tabs.first { $0.id == selectedID } }
    var selectedIndex: Int? { tabs.firstIndex { $0.id == selectedID } }

    // MARK: Tab lifecycle

    @discardableResult
    func newTab(url: URL? = nil, select shouldSelect: Bool = true, after opener: BrowserTab? = nil,
                focusAddressBar: Bool = true) -> BrowserTab {
        let tab = BrowserTab(host: self)
        let index = opener.flatMap { o in tabs.firstIndex { $0.id == o.id }.map { $0 + 1 } } ?? tabs.count
        append(tab, at: index)
        if let url { tab.load(url) }
        if shouldSelect { select(tab) }
        if shouldSelect && url == nil && focusAddressBar { requestAddressFocus() }
        scheduleSave()
        return tab
    }

    func select(_ tab: BrowserTab) {
        guard tabs.contains(where: { $0.id == tab.id }) else { return }
        isSettingsVisible = false
        if selectedID != tab.id {
            selectedTab?.autofill = nil
            selectedID = tab.id
            scheduleSave()
        }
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

    func closeTab(_ tab: BrowserTab) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        if tabs.count == 1, tab.isStartPage, let quit = onCloseLastStartPage {
            quit()
            return
        }
        if let url = SessionStore.sanitize(tab.displayURL) {
            closedTabs.append(ClosedTab(url: url, title: tab.displayTitle, index: index))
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
        let tab = BrowserTab(host: self)
        append(tab, at: min(closed.index, tabs.count))
        tab.load(closed.url)
        select(tab)
        // If the only other tab is an untouched start page, it has served its purpose.
        if tabs.count == 2, let other = tabs.first(where: { $0.id != tab.id }), other.isStartPage {
            tabs.removeAll { $0.id == other.id }
            other.tearDown()
        }
        scheduleSave()
    }

    private func append(_ tab: BrowserTab, at index: Int) {
        tab.onSessionRelevantChange = { [weak self] in self?.scheduleSave() }
        tabs.insert(tab, at: min(max(0, index), tabs.count))
    }

    // MARK: Address bar / start page

    /// Interprets address-bar text and acts on it in the selected tab.
    @discardableResult
    func submitAddress(_ text: String) -> AddressInput {
        let input = InputClassifier.classify(text)
        switch input {
        case .navigate(let url):
            navigateSelected(to: url)
        case .prompt(let text):
            Task { await askInPanel(text) }
        case .rejected(let reason):
            post(Notice(text: reason, symbol: "hand.raised.fill", kind: .error))
        case .empty:
            break
        }
        return input
    }

    /// Sends text to the signed-in Grok panel, with the current page attached.
    func askGrok(_ prompt: String) {
        Task { await askInPanel(prompt) }
    }

    /// The question the toolbar sends when the user hands Grok the current page.
    func sendPageToGrok() {
        Task { await askInPanel("What is on this page?") }
    }

    /// Puts the question in the Grok panel's composer. The page snapshot is included
    /// unless this is a bare `ask_grok` tool call, which already has its own prompt.
    @discardableResult
    func askInPanel(_ question: String, includePage: Bool = true) async -> [String: Any] {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ["ok": false, "error": "Need prompt"] }
        openGrokPanel()
        var title: String?
        var pageURL: String?
        var controls: [GrokPrompt.Control] = []
        if includePage, let tab = selectedTab, !tab.isStartPage {
            let brief = await AgentActions.brief(tab)
            title = brief.title
            pageURL = brief.url
            controls = brief.controls
        }
        let message = GrokPrompt.message(question: trimmed, title: title, pageURL: pageURL, controls: controls)
        if await grokPanel.submitToComposer(message) {
            return ["ok": true, "method": "composer"]
        }
        let clip = String(message.prefix(1800))
        grokPanel.loadPrompt(clip)
        return ["ok": true, "method": "url", "url": GrokLink.promptURL(clip).absoluteString]
    }

    /// Asks before a connector action changes a page. Deny is the default if nobody answers.
    func askAgent(tool: String, detail: String, host: String) async -> AgentAnswer {
        let title = "Grok wants to \(verb(tool))"
        var options = ["Deny", "Allow once"]
        if !host.isEmpty { options.append("Always allow \(host)") }
        let index = await withCheckedContinuation { (cont: CheckedContinuation<Int, Never>) in
            var finished = false
            let finish: (Int) -> Void = { choice in
                guard !finished else { return }
                finished = true
                cont.resume(returning: choice)
            }
            prompter.choose(title: title, message: detail, options: options) { choice in
                Task { @MainActor in finish(choice) }
            }
            let wait: UInt64 = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil ? 200_000_000 : 90_000_000_000
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: wait)
                finish(0)
            }
        }
        switch index {
        case 1: return .once
        case 2: return .always
        default: return .deny
        }
    }

    private func verb(_ tool: String) -> String {
        switch tool {
        case "click": "click"
        case "type_text": "type"
        case "press_key": "press a key"
        case "eval": "run a script"
        case "navigate", "new_tab": "open a page"
        case "close_tab": "close a tab"
        case "back", "forward": "move through history"
        case "reload": "reload a page"
        default: "change a page"
        }
    }

    func navigateSelected(to url: URL) {
        guard let tab = selectedTab ?? tabs.first else { return }
        isSettingsVisible = false
        tab.load(url)
        tab.webView.window?.makeFirstResponder(tab.webView)
    }

    func requestAddressFocus() { addressFocusToken += 1 }

    // MARK: Settings page

    func showSettings(_ tab: SettingsTab? = nil) {
        if let tab { settingsTab = tab }
        selectedTab?.autofill = nil
        isFindBarVisible = false
        isSettingsVisible = true
        NSApp.keyWindow?.makeFirstResponder(nil) // keys go to settings, not the page underneath
    }

    func hideSettings() {
        guard isSettingsVisible else { return }
        isSettingsVisible = false
        if let tab = selectedTab { tab.webView.window?.makeFirstResponder(tab.webView) }
    }

    func toggleSettings() { isSettingsVisible ? hideSettings() : showSettings() }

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

    /// Saved logins for the selected tab's site (key-button menu).
    var savedLoginsForSelectedSite: [SavedLogin] {
        guard let site = LoginSite.key(for: selectedTab?.webView.url) else { return [] }
        return passwords.logins(forSite: site)
    }

    func fillSaved(_ login: SavedLogin) {
        guard let tab = selectedTab else { return }
        passwordBridge.fill(login, into: tab)
    }

    func acceptSavePrompt(on tab: BrowserTab, username: String) {
        guard let p = tab.savePrompt else { return }
        tab.savePrompt = nil
        if let existing = p.updating {
            passwords.update(existing, username: username, password: p.candidate.password)
        } else {
            passwords.save(site: p.candidate.site, username: username, password: p.candidate.password)
        }
        if let err = passwords.loadError {
            post(Notice(text: err, symbol: "exclamationmark.triangle.fill", kind: .error))
        } else {
            post(Notice(text: p.updating == nil ? "Password saved for \(p.candidate.site)." : "Password updated.",
                        symbol: "key.fill", kind: .success))
        }
    }

    func neverSavePrompt(on tab: BrowserTab) {
        guard let p = tab.savePrompt else { return }
        tab.savePrompt = nil
        passwords.neverSave(site: p.candidate.site)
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
        tab.markOpenedByPage(url: initialURL)
        let index = (tabs.firstIndex { $0.id == opener.id } ?? tabs.count - 1) + 1
        append(tab, at: index)
        select(tab)
        scheduleSave()
        return tab
    }

    func makeWebViewConfiguration() -> WKWebViewConfiguration {
        WebViewFactory.makeConfiguration(contentController: passwordBridge.contentController)
    }

    func pageDidFinishLoading(_ tab: BrowserTab) {
        passwordBridge.presentPendingCandidate(for: tab)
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
            guard let url = SessionStore.sanitize(tab.displayURL) else { continue }
            if tab.id == selectedID { selected = saved.count }
            saved.append(.init(url: url, title: tab.displayTitle))
        }
        return SessionSnapshot(tabs: saved, selectedIndex: selected)
    }

    private func scheduleSave() {
        guard session != nil else { return }
        saveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveNow() }
        }
        saveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75, execute: item)
    }

    func saveNow() {
        guard let session else { return }
        let snap = snapshot()
        if snap.tabs.isEmpty { session.clear() } else { session.save(snap) }
    }

    // MARK: Grok panel + local agent

    /// Side-panel Grok page. Created on first use so tests that never open it stay quiet.
    lazy var grokPanel = GrokPanelSession(host: self)

    func toggleGrokPanel() { settings.grokPanelOpen.toggle() }

    func openGrokPanel() {
        settings.grokPanelOpen = true
        if grokPanel.webView.url == nil { grokPanel.webView.load(URLRequest(url: GrokLink.home)) }
    }

    /// Listens on localhost for the Parallax MCP bridge. Skipped under XCTest and automation.
    func startAgent() {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-NGAutomation") { return }
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        AgentServer.shared.start(store: self)
        TunnelLauncher.shared.start()
    }
}
