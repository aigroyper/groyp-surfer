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
    /// The in-window settings page (cog button, ⌘,). Covers the content area until closed.
    @Published private(set) var isSettingsVisible = false
    @Published var settingsTab: SettingsTab = .general
    /// Incremented to ask the address bar to take focus (Cmd+L, Cmd+T).
    @Published private(set) var addressFocusToken = 0
    @Published private(set) var findFocusToken = 0
    /// What the address field currently contains, so history suggestions can sit above the page.
    @Published var addressDraft = ""
    @Published var addressFocused = false
    @Published var suggestionIndex = -1
    @Published var isTabSearchVisible = false
    @Published var tabSearchQuery = ""
    @Published var isHistoryVisible = false
    /// White edge glow on the page while an agent is reading or driving it.
    @Published private(set) var agentAttention = false
    private var agentAttentionDepth = 0
    private var agentAttentionGeneration = 0

    let downloads: DownloadManager
    let prompter: UserPrompting
    let settings: BrowserSettings
    let profile: BrowserProfile
    let dataStore: WKWebsiteDataStore
    let grokPanel: GrokPanelSession
    let passwordBridge: PasswordBridge
    let history: HistoryStore?
    let siteSettings: SiteSettingsStore
    /// Set when this window belongs to the multi-window app model.
    weak var app: AppModel?
    weak var window: NSWindow?
    private var settingsObserver: AnyCancellable?
    private var youtubeAdsObserver: AnyCancellable?
    private var primeVideoAdsObserver: AnyCancellable?
    private var trackerObserver: AnyCancellable?
    private let session: SessionStore?
    private var saveWorkItem: DispatchWorkItem?
    /// The one background tab left playing. Every other hidden tab has its media suspended.
    private var backgroundAudioID: UUID?
    /// Newest deselect that was allowed to keep playing. Older callbacks cannot steal it.
    private var backgroundAudioSerial = 0
    private var terminateObserver: NSObjectProtocol?
    /// Called instead of closing when the only tab left is a start page (the live app quits).
    /// Nil keeps the old behaviour of leaving a fresh start page, which tests rely on.
    var onCloseLastStartPage: (() -> Void)?

    static let maxClosedTabs = 25

    init(session: SessionStore?, prompter: UserPrompting, downloads: DownloadManager? = nil, restore: Bool,
         settings: BrowserSettings? = nil,
         profile: BrowserProfile = .personal, history: HistoryStore? = nil,
         siteSettings: SiteSettingsStore? = nil, passwordBridge: PasswordBridge? = nil,
         restored: SessionSnapshot? = nil) {
        self.session = session
        self.prompter = prompter
        self.downloads = downloads ?? DownloadManager()
        let settings = settings ?? BrowserSettings(defaults: UserDefaults(suiteName: "parallax.ephemeral.\(UUID().uuidString)")!)
        self.settings = settings
        self.profile = profile
        self.dataStore = profile.makeDataStore()
        self.history = profile.recordsHistory ? history : nil
        self.siteSettings = siteSettings ?? SiteSettingsStore()
        self.grokPanel = GrokPanelSession(settings: settings)
        self.passwordBridge = passwordBridge ?? PasswordBridge(settings: settings)
        self.downloads.onNotice = { [weak self] in self?.post($0) }
        self.passwordBridge.tabForWebView = { [weak self] wv in self?.tabs.first { $0.webView === wv } }
        self.passwordBridge.post = { [weak self] in self?.post($0) }
        self.passwordBridge.notifications.sitePolicy = { [weak self] host in
            self?.sitePolicy(for: host) ?? SitePolicy()
        }
        self.passwordBridge.notifications.remember = { [weak self] choice, host in
            self?.rememberSite(choice, kind: .notifications, host: host)
        }
        self.passwordBridge.notifications.prompter = prompter
        self.passwordBridge.notifications.post = { [weak self] text in
            self?.post(Notice(text: text, symbol: "bell", kind: .info))
        }
        settingsObserver = settings.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.objectWillChange.send()
                self.passwordBridge.applySettings()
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
        if let snap, !snap.tabs.isEmpty {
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
            MainActor.assumeIsolated { self?.saveNow() }
        }
        grokPanel.performTool = { [weak self] name, args in
            guard let self else { return ["ok": false, "error": "Browser window is gone"] }
            return await AgentActions.perform(name, args, store: self, caller: .panel)
        }
    }

    /// The address-bar matches for the text currently in the field.
    func historySuggestions() -> [HistoryEntry] {
        guard addressFocused, let history else { return [] }
        return history.suggestions(matching: addressDraft)
    }

    func chooseSuggestion(_ entry: HistoryEntry) {
        addressFocused = false
        suggestionIndex = -1
        navigateSelected(to: entry.url)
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
        isSettingsVisible = false
        if selectedID != tab.id {
            let previous = selectedTab
            selectedID = tab.id
            scheduleSave()
            if let previous { park(previous) }
        }
        if backgroundAudioID == tab.id { backgroundAudioID = nil }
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

    func showHistory() {
        guard history != nil else { return }
        isSettingsVisible = false
        isTabSearchVisible = false
        isFindBarVisible = false
        isHistoryVisible = true
    }

    func hideHistory() { isHistoryVisible = false }

    func printPage() {
        guard let tab = selectedTab, !tab.isStartPage else { return }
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
        if tabs.count == 1, tab.isStartPage, let quit = onCloseLastStartPage {
            quit()
            return
        }
        if backgroundAudioID == tab.id { backgroundAudioID = nil }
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
        if tab.isPinned {
            tabs.insert(tab, at: firstUnpinnedIndex)
        } else {
            tabs.insert(tab, at: firstUnpinnedIndex)
        }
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

    func toggleMute(_ tab: BrowserTab) {
        guard let host = SiteHost.key(for: tab.url ?? tab.displayURL) else { return }
        let muted = !siteSettings.policy(for: host).audioMuted
        siteSettings.setAudioMuted(muted, host: host)
        for open in tabs where SiteHost.key(for: open.url ?? open.displayURL) == host {
            open.setMuted(muted)
        }
    }

    /// Speaker icon for the visible tab, and a check that the one background player is still going.
    /// Hidden quiet tabs are not asked. That request would wake a suspended web process.
    func sampleVisibleAudio() {
        if let selected = selectedTab, !selected.isStartPage {
            selected.refreshAudible()
        }
        guard let id = backgroundAudioID, id != selectedID,
              let tab = tabs.first(where: { $0.id == id }) else { return }
        tab.refreshAudible { [weak self] playing in
            guard let self, self.backgroundAudioID == id else { return }
            if !playing {
                self.backgroundAudioID = nil
                tab.suspendBecauseHidden()
            }
        }
    }

    /// A deselected tab keeps playing only when it was already playing, and only one of those.
    private func park(_ tab: BrowserTab) {
        backgroundAudioSerial += 1
        let serial = backgroundAudioSerial
        tab.refreshAudible { [weak self] playing in
            guard let self, self.selectedID != tab.id else { return }
            if playing, serial >= self.backgroundAudioSerial {
                if let old = self.backgroundAudioID, old != tab.id,
                   let other = self.tabs.first(where: { $0.id == old }) {
                    other.suspendBecauseHidden()
                }
                self.backgroundAudioID = tab.id
                self.backgroundAudioSerial = serial
                tab.resumeFromHidden()
            } else {
                if self.backgroundAudioID == tab.id { self.backgroundAudioID = nil }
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
        isHistoryVisible = false
        isTabSearchVisible = true
        tabSearchQuery = ""
    }

    private func append(_ tab: BrowserTab, at index: Int) {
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
            Task { await askInPanel(text) }
        case .rejected(let reason):
            post(Notice(text: reason, symbol: "hand.raised.fill", kind: .error))
        case .empty:
            break
        }
        return input
    }

    /// Puts a question in the assistant column. The page goes along only if the person shares it.
    func askGrok(_ prompt: String) {
        Task { await askInPanel(prompt) }
    }

    /// History → Send Page to Grok. Choosing this menu item is the person sharing the tab.
    func sendPageToGrok() {
        Task { await askInPanel("What is on this page?", sharePage: true) }
    }

    /// Puts the question in the assistant column and does not send it.
    /// `sharePage` is for an explicit "send this page" action. Otherwise nothing about the tab is
    /// added unless the person turns sharing on in the composer before sending.
    @discardableResult
    func askInPanel(_ question: String, sharePage: Bool = false) async -> [String: Any] {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ["ok": false, "error": "Need prompt"] }
        openGrokPanel()
        if sharePage, let tab = selectedTab { grokPanel.shareTab(tab) }
        grokPanel.placeDraft(trimmed)
        return ["ok": true, "method": "composer", "sent": false]
    }

    /// Sends the column composer. Shared page content is added in `sendToPanel`.
    func sendPanelDraft() {
        guard !grokPanel.busy else { return }
        guard !grokPanel.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let text = grokPanel.takeDraft()
        guard !text.isEmpty else { return }
        sendToPanel(question: text, verbatim: false)
    }

    /// Asks the same question again. A different Grok model drops the CLI session; Claude keeps it. The transcript stays.
    func rerunPanel(_ turnID: String, model: String, effort: String) {
        guard let prepared = grokPanel.prepareRerun(turnID: turnID, model: model, effort: effort) else { return }
        sendToPanel(question: prepared.text, verbatim: prepared.verbatim)
    }

    /// Highlighted text on the selected tab, including a highlight kept after the page loses focus.
    func pageSelection() async -> String {
        guard let tab = selectedTab, !tab.isStartPage else { return "" }
        let live = await AgentActions.selectedText(tab)
        if !live.isEmpty { tab.noteQuote(live) }
        return tab.quotedSelection
    }

    /// Page text, controls, and a screenshot go out only when the person shares this tab, and the
    /// full brief only once per tab and URL in a CLI session. Later turns carry just a new selection.
    /// A verbatim turn (from a chat saved before this rule) is resent as written.
    private func sendToPanel(question: String, verbatim: Bool) {
        let first = settings.assistantSessionID.isEmpty
        let template = settings.assistantPreamble
        let backend = settings.assistantBackend
        let tab = selectedTab
        let shared = tab.map { grokPanel.isSharing($0) } ?? false
        let context = shared
            ? AssistantPreamble.Context(
                tabTitle: tab?.displayTitle ?? "New Tab",
                tabURL: tab?.displayURL?.absoluteString ?? "",
                startPage: false)
            : AssistantPreamble.Context(tabTitle: "Not shared", tabURL: "", startPage: tab?.isStartPage ?? true)
        if first {
            grokPanel.briefedTabKey = ""
            grokPanel.briefedSelection = ""
        }
        Task {
            var body = question
            var image = ""
            if !verbatim, shared, let tab {
                let key = "\(tab.id.uuidString)|\(tab.displayURL?.absoluteString ?? "")"
                let fresh = grokPanel.briefedTabKey != key
                body = await composedPrompt(question, tab: tab, full: fresh)
                if fresh {
                    grokPanel.briefedTabKey = key
                    if backend == "grok" || backend == "local" {
                        image = await AgentActions.pageJPEG(tab) ?? ""
                    }
                }
            } else if !verbatim, !shared, !grokPanel.briefedTabKey.isEmpty {
                body += "\n\n(The person stopped sharing the tab. Do not read it unless they share it again.)"
                grokPanel.briefedTabKey = ""
                grokPanel.briefedSelection = ""
            }
            var outbound = AssistantPreamble.outbound(template: template, message: body, first: first, context: context)
            if !image.isEmpty {
                outbound += "\n\nA screenshot of this tab is attached."
            }
            grokPanel.beginTurn(display: question, outbound: outbound, verbatim: verbatim, image: image)
        }
    }

    /// The question with the shared tab. `full` adds page text and controls. Otherwise only a
    /// selection the model has not seen yet is added, and an unchanged page sends the question alone.
    private func composedPrompt(_ question: String, tab: BrowserTab, full: Bool) async -> String {
        let live = await AgentActions.selectedText(tab)
        if !live.isEmpty { tab.noteQuote(live) }
        let selection = tab.quotedSelection.trimmingCharacters(in: .whitespacesAndNewlines)
        let newSelection = selection != grokPanel.briefedSelection
        grokPanel.briefedSelection = selection
        if full {
            let brief = await AgentActions.brief(tab)
            return GrokPrompt.message(
                question: question, title: brief.title, pageURL: brief.url, pageText: brief.pageText,
                selection: selection, controls: brief.controls
            )
        }
        guard newSelection, !selection.isEmpty else { return question }
        return GrokPrompt.message(
            question: question, title: tab.displayTitle, pageURL: tab.displayURL?.absoluteString,
            selection: selection, controls: []
        )
    }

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

    /// Asks before a connector action changes a page. Deny is the default if nobody answers.
    func askAgent(tool: String, detail: String, host: String, caller: AgentCaller = .panel) async -> AgentAnswer {
        let title = "\(agentName(for: caller)) wants to \(verb(tool))"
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

    /// Who is asking, by the backend actually connected. A loopback MCP client is not the column.
    func agentName(for caller: AgentCaller) -> String {
        guard caller == .panel else { return "A terminal assistant" }
        switch settings.assistantBackend {
        case "grok": return "Grok Build"
        case "claude": return "Claude Code"
        case "local": return "The local model"
        default: return "The assistant"
        }
    }

    private func verb(_ tool: String) -> String {
        switch tool {
        case "click": "click"
        case "type_text": "type"
        case "press_key": "press a key"
        case "scroll": "scroll a page"
        case "wait": "wait on a page"
        case "eval": "run a script"
        case "navigate", "new_tab": "open a page"
        case "close_tab": "close a tab"
        case "back", "forward": "move through history"
        case "reload": "reload a page"
        case "read_page": "read a page"
        case "screenshot": "take a screenshot"
        default: "change a page"
        }
    }

    func navigateSelected(to url: URL) {
        guard let tab = selectedTab ?? tabs.first else { return }
        isSettingsVisible = false
        if url.scheme?.lowercased() == "http" { tab.armTypedHTTP() }
        tab.load(url)
        tab.webView.window?.makeFirstResponder(tab.webView)
    }

    func requestAddressFocus() { addressFocusToken += 1 }

    // MARK: Settings page

    func showSettings(_ tab: SettingsTab? = nil) {
        if let tab { settingsTab = tab }
        isFindBarVisible = false
        isHistoryVisible = false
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
        WebViewFactory.makeConfiguration(contentController: passwordBridge.contentController, dataStore: dataStore)
    }

    func pageStartedLoading() {
        passwordBridge.notifications.expireTemporary()
    }

    func pageDidFinishLoading(_ tab: BrowserTab) {
        if let history, let url = tab.url {
            history.record(url: url, title: tab.title)
        }
        if let host = SiteHost.key(for: tab.url) {
            let policy = siteSettings.policy(for: host)
            tab.applySavedZoom(for: host, zoom: policy.zoom)
            tab.setMuted(policy.audioMuted)
            tab.webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically = policy.popups == .allow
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

    // MARK: Grok panel + local agent

    func toggleGrokPanel() { setGrokPanelOpen(!settings.grokPanelOpen) }

    func openGrokPanel() {
        setGrokPanelOpen(true)
    }

    /// Shows or hides the assistant column. Hiding it ends the chat, same as New chat.
    func setGrokPanelOpen(_ open: Bool) {
        guard settings.grokPanelOpen != open else { return }
        settings.grokPanelOpen = open
        if !open { endAssistantConversations() }
    }

    /// Stops the current turn and drops the transcript so the next send is a new conversation.
    func endAssistantConversations() {
        if let app {
            app.endAssistantConversations()
            if !app.stores.contains(where: { $0 === self }) { grokPanel.newChat() }
        } else {
            grokPanel.newChat()
        }
    }

    /// Listens on localhost for the Parallax MCP bridge. Skipped under XCTest and automation.
    func startAgent() {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-NGAutomation") { return }
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        AgentServer.shared.start(store: self)
    }
}
