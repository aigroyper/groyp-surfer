import AppKit
import WebKit
import Combine

/// One tab: a dedicated WKWebView plus the observable state the UI needs.
/// The web view lives as long as the tab, so switching tabs never reloads anything.
@MainActor
final class BrowserTab: ObservableObject, Identifiable {
    let id = UUID()
    let webView: WKWebView

    @Published private(set) var title: String
    @Published private(set) var url: URL?
    @Published private(set) var isLoading = false
    /// The main frame has painted. Subframes can still be loading. The progress line hides on this.
    @Published private(set) var mainFramePainted = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var hasOnlySecureContent = false
    @Published var favicon: NSImage?
    @Published var loadError: PageLoadError?
    /// The page shows a password field (drives the toolbar key button's highlight).
    @Published private(set) var hasLoginForm = false
    /// Highlighted text kept for the assistant after the page resigns first responder.
    @Published private(set) var quotedSelection = ""

    /// A restored URL not yet loaded. Restored tabs load lazily on first activation.
    @Published private(set) var pendingURL: URL?
    /// The last URL we asked the web view to load. Shown while loading or after failure.
    @Published private(set) var requestedURL: URL?

    /// Number of times this tab asked WebKit to load something. Used by tests to prove
    /// that switching tabs doesn't trigger reloads.
    private(set) var loadRequestCount = 0
    /// True once `load` has actually called into WebKit. A load requested before the web
    /// view has a size waits, so a responsive page does not measure itself at 0×0.
    private(set) var handedLoadToWebKit = false

    @Published private(set) var isPinned = false
    /// This tab shows a browser page (`parallax://settings`, `history`, `downloads`).
    /// Whatever web page was here stays loaded underneath. Set through `TabStore.open` and
    /// `closeInternalPage`, so the window updates with it.
    @Published var internalPage: InternalPage?
    @Published private(set) var isAudioMuted = false
    /// True while the tab is playing sound, or while it is muted after having played.
    @Published private(set) var isAudible = false
    /// The link under the pointer, shown in the window's status bubble. Nil when none.
    @Published private(set) var hoveredLink: String?

    /// Invoked whenever persisted state (URL/title) changes.
    var onSessionRelevantChange: (() -> Void)?
    var onZoomChanged: ((CGFloat) -> Void)?

    /// Address list used when WebKit's own back-forward list was not restored.
    private var fallbackTrail: [SessionSnapshot.Entry]?
    private var fallbackIndex = 0
    private var pendingInteraction: Data?
    /// The next load is a back/forward hop or the first restore, so it must not drop the trail.
    private var preserveFallback = false
    /// Host whose saved zoom has already been applied.
    private var appliedZoomHost: String?
    /// This tab's first page was opened from the new-tab page. That page is not a WebKit
    /// history item, so Back from the first site has to return there itself.
    private var canReturnToNewTab = false
    /// The page that was hidden under the new-tab page when an address was typed there. It stays in
    /// WebKit's history, but Back from the new page shows the new-tab page instead of this one.
    private weak var parkedItem: WKBackForwardListItem?
    /// The new-tab page is showing over a page that Forward can reveal again.
    @Published private(set) var coveringWithStartPage = false
    /// Playback was suspended only so the covered page stays quiet under the new tab.
    private var suspendedForNewTab = false
    /// Playback was suspended because this tab is in the background and is not the one left playing.
    private var suspendedBecauseHidden = false
    /// Last interaction blob. Session saves reuse it instead of asking WebKit on every title change.
    private var cachedInteraction: Data?
    /// A URL `load` accepted but has not handed to WebKit yet, because the view's frame was empty.
    private var loadWhenFramed: URL?
    /// The crash reload is in flight. A second death before the reloaded page paints is shown as an error.
    private var webContentRecoveryUsed = false
    /// Set while `reloadAfterWebContentCrash` is calling `load`, so that load does not clear the one-shot flag.
    private var recoveringFromCrash = false

    let controller: TabWebController
    /// Owner of this page's content controller. Held here because the tab can outlive the
    /// window that made it (dragged to another window), and the script handlers must stay up.
    var scriptHost: PageScriptHost?
    private var observations: [NSKeyValueObservation] = []

    init(pendingURL: URL? = nil, title: String = "", pinned: Bool = false,
         trail: [SessionSnapshot.Entry] = [], trailIndex: Int = 0, interaction: Data? = nil,
         configuration: WKWebViewConfiguration? = nil, host: TabHost?) {
        self.webView = WebViewFactory.makeWebView(configuration: configuration ?? host?.makeWebViewConfiguration())
        self.title = title
        self.pendingURL = pendingURL
        self.isPinned = pinned
        self.pendingInteraction = interaction
        self.cachedInteraction = interaction
        if trail.count > 1 {
            self.fallbackTrail = trail
            self.fallbackIndex = trail.indices.contains(trailIndex) ? trailIndex : trail.count - 1
            self.webView.allowsBackForwardNavigationGestures = false
        }
        self.controller = TabWebController(host: host)
        controller.tab = self
        webView.navigationDelegate = controller
        webView.uiDelegate = controller
        observe()
        refreshHistoryButtons()
    }

    // MARK: Derived state

    /// The address bar just submitted an `http` URL. The next main-frame load may stay on HTTP.
    private var typedHTTP = false

    func armTypedHTTP() { typedHTTP = true }

    func consumeTypedHTTP() -> Bool {
        let armed = typedHTTP
        typedHTTP = false
        return armed
    }

    /// Set when this document had a password field, so session restore does not keep that page's form state.
    var sawPasswordField = false {
        didSet {
            guard sawPasswordField else { return }
            // WebKit's blob covers the whole back/forward list, so a login page's form state would
            // still be inside it after an SPA route change. Once a tab has shown a password field,
            // its blob is never saved again; the address trail still is.
            withholdInteraction = true
            cachedInteraction = nil
        }
    }
    private var withholdInteraction = false

    /// What the address bar shows when not editing.
    var displayURL: URL? {
        if coveringWithStartPage { return nil }
        return url ?? requestedURL ?? pendingURL
    }

    var isStartPage: Bool {
        if coveringWithStartPage { return loadError == nil }
        return displayURL == nil && !isLoading && loadError == nil
    }

    var displayTitle: String {
        if let internalPage { return internalPage.title }
        if isStartPage { return "New Tab" }
        if !title.isEmpty { return title }
        return displayURL?.host() ?? displayURL?.absoluteString ?? "Untitled"
    }

    // MARK: Actions

    /// `fromNewTab` records that Back should return to the new-tab page. Pass false when the
    /// tab is created already pointed at a URL (Open in New Tab). The default is true only
    /// while the new-tab page is what's on screen.
    func load(_ url: URL, fromNewTab: Bool? = nil) {
        if fromNewTab ?? isStartPage { canReturnToNewTab = true }
        let replaceParkedPage = coveringWithStartPage && webView.backForwardList.currentItem != nil
        coveringWithStartPage = false
        pendingURL = nil
        requestedURL = url
        loadError = nil
        if !recoveringFromCrash { webContentRecoveryUsed = false }
        mainFramePainted = false
        loadRequestCount += 1
        if replaceParkedPage {
            // A plain load, not `location.replace` from the hidden page, so that page is not the
            // referrer or initiator of an address the person typed.
            parkedItem = webView.backForwardList.currentItem
        }
        deliver(url)
        refreshHistoryButtons()
        onSessionRelevantChange?()
    }

    /// The main frame started a new navigation. The progress line comes back until the next paint.
    func noteProvisionalNavigation() {
        mainFramePainted = false
        hoveredLink = nil
    }

    func setHoveredLink(_ link: String?) {
        if hoveredLink != link { hoveredLink = link }
    }

    /// Drops the highlight kept for the assistant. The page highlight is cleared separately.
    func dropQuotedSelection() {
        if !quotedSelection.isEmpty { quotedSelection = "" }
    }

    /// Records a page highlight. An empty report clears it only while the page still has focus,
    /// so clicking the assistant column does not drop the text.
    func noteQuote(_ raw: String) {
        let trimmed = raw.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            guard pageIsFocused else { return }
            dropQuotedSelection()
            return
        }
        let capped = String(trimmed.prefix(AssistantBrief.selectionLimit))
        if capped != quotedSelection { quotedSelection = capped }
    }

    /// Removes the highlight from the column and from the page.
    func clearQuotedSelection() {
        dropQuotedSelection()
        webView.evaluateJavaScript(SelectionQuote.clearSource, in: nil, in: .defaultClient) { _ in }
    }

    /// True when focus is inside this web view, including WebKit's inner content view.
    var pageIsFocused: Bool {
        guard let responder = webView.window?.firstResponder as? NSView else { return false }
        var view: NSView? = responder
        while let current = view {
            if current === webView { return true }
            view = current.superview
        }
        return false
    }

    /// The main frame has pixels, or the load finished. Later crashes may reload once more.
    func noteMainFramePainted() {
        if !mainFramePainted { mainFramePainted = true }
        webContentRecoveryUsed = false
    }

    /// Loads the page again after the Web Content process dies. Returns false when this death
    /// is the one that followed a recovery which had not painted yet, or when there is no page.
    func reloadAfterWebContentCrash() -> Bool {
        if webContentRecoveryUsed { return false }
        let target = requestedURL ?? url ?? pendingURL ?? webView.url
        guard let target, target.scheme?.lowercased() != "about" else { return false }
        webContentRecoveryUsed = true
        recoveringFromCrash = true
        load(target, fromNewTab: false)
        recoveringFromCrash = false
        return true
    }

    private var hasFrame: Bool {
        webView.bounds.width > 1 && webView.bounds.height > 1
    }

    /// Hands `url` to WebKit once the view is large enough for the page to measure.
    private func deliver(_ url: URL) {
        if hasFrame {
            loadWhenFramed = nil
            handedLoadToWebKit = true
            webView.load(URLRequest(url: url))
        } else {
            handedLoadToWebKit = false
            loadWhenFramed = url
            if !isLoading { isLoading = true }
        }
    }

    func deliverFramedLoadIfNeeded() {
        guard let url = loadWhenFramed, hasFrame else { return }
        loadWhenFramed = nil
        handedLoadToWebKit = true
        webView.load(URLRequest(url: url))
    }

    /// True when a Back step would land on the page that was hidden under the new tab.
    private var backLandsOnParkedPage: Bool {
        guard let parked = parkedItem else { return false }
        return webView.backForwardList.backItem === parked
    }

    /// A back/forward navigation WebKit started itself (a swipe). When it would reveal the parked
    /// page, the new-tab page is shown instead and the caller cancels the navigation.
    func coversInsteadOfGoingBack(to url: URL?) -> Bool {
        guard !coveringWithStartPage, backLandsOnParkedPage,
              let url, url == parkedItem?.url else { return false }
        // Deferred: the caller is still inside WebKit's policy decision, where stopLoading is unsafe.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.presentNewTab() }
        }
        return true
    }

    /// For popup tabs: WebKit performs the load itself; we only record what it's opening so
    /// the tab doesn't flash the start page.
    func markOpenedByPage(url: URL?) {
        requestedURL = (url?.absoluteString == "about:blank") ? nil : url
        if requestedURL == nil { isLoading = true }
    }

    /// A navigation turned into a download: the page didn't change, so drop the pending
    /// address and show whatever was there before (or the start page).
    func navigationBecameDownload() {
        requestedURL = nil
        url = webView.backForwardList.currentItem?.url
        loadError = nil
        onSessionRelevantChange?()
    }

    /// Called when the tab is selected. Loads a restored URL the first time only.
    func activate() {
        if let data = pendingInteraction {
            pendingInteraction = nil
            let url = pendingURL
            pendingURL = nil
            if InteractionArchive.restore(data, into: webView), webView.url != nil {
                loadRequestCount += 1
                fallbackTrail = nil
                webView.allowsBackForwardNavigationGestures = true
                refreshHistoryButtons()
                return
            }
            pendingURL = url
        }
        if fallbackTrail != nil { preserveFallback = true }
        if let pending = pendingURL { load(pending) }
    }

    func reload() {
        mainFramePainted = false
        if let pending = pendingURL { load(pending); return }
        if let waiting = loadWhenFramed {
            deliver(waiting)
            return
        }
        if loadError != nil, let target = requestedURL ?? url {
            load(target)
        } else if webView.url != nil {
            loadRequestCount += 1
            handedLoadToWebKit = true
            webView.reload()
        } else if let target = requestedURL {
            load(target)
        }
    }

    func stop() {
        loadWhenFramed = nil
        webView.stopLoading()
        if !webView.isLoading {
            isLoading = false
            progress = 0
        }
    }

    func goBack() { stepHistory(-1) { webView.goBack() } }
    func goForward() { stepHistory(1) { webView.goForward() } }

    /// One row of the Back or Forward button's history menu. `delta` is the steps to move.
    struct HistoryMenuEntry: Identifiable, Equatable {
        let delta: Int
        let title: String
        let url: URL
        var id: Int { delta }
    }

    /// Pages Back (`forward == false`) or Forward would reach, nearest first, like Chrome's
    /// right-click on those buttons. Back stops at the page hidden under the new tab.
    func historyMenu(forward: Bool, limit: Int = 15) -> [HistoryMenuEntry] {
        let step = forward ? 1 : -1
        if coveringWithStartPage {
            guard forward, let item = webView.backForwardList.currentItem else { return [] }
            return [HistoryMenuEntry(delta: 1, title: item.title ?? "", url: item.url)]
        }
        if let trail = fallbackTrail {
            var rows: [HistoryMenuEntry] = []
            var index = fallbackIndex + step
            while trail.indices.contains(index), rows.count < limit {
                rows.append(HistoryMenuEntry(delta: index - fallbackIndex, title: trail[index].title, url: trail[index].url))
                index += step
            }
            return rows
        }
        let list = webView.backForwardList
        let items = forward ? list.forwardList : Array(list.backList.reversed())
        var rows: [HistoryMenuEntry] = []
        for (offset, item) in items.enumerated() where rows.count < limit {
            if !forward, let parked = parkedItem, item === parked { break }
            rows.append(HistoryMenuEntry(delta: (offset + 1) * step, title: item.title ?? "", url: item.url))
        }
        return rows
    }

    /// Moves `delta` steps through history, from the Back or Forward history menu.
    func goHistory(delta: Int) {
        if delta == -1 { goBack(); return }
        if delta == 1 { goForward(); return }
        guard delta != 0 else { return }
        if coveringWithStartPage || fallbackTrail != nil {
            stepHistory(delta) { }
            return
        }
        guard let item = webView.backForwardList.item(at: delta) else { return }
        loadError = nil
        mainFramePainted = false
        webView.go(to: item)
    }

    private func stepHistory(_ delta: Int, webKit: () -> Void) {
        loadError = nil
        mainFramePainted = false
        if coveringWithStartPage {
            if delta > 0 { leaveNewTab() }
            return
        }
        if let trail = fallbackTrail, let step = TrailStep.destination(entries: trail, index: fallbackIndex, delta: delta) {
            fallbackIndex = step.index
            preserveFallback = true
            refreshHistoryButtons()
            load(step.url, fromNewTab: false)
            return
        }
        // WebKit has nothing behind the first page opened from the new tab.
        if delta < 0, fallbackTrail == nil, backLandsOnParkedPage {
            presentNewTab()
            return
        }
        let webKitHasBack = fallbackTrail == nil && webView.canGoBack
        if delta < 0, canReturnToNewTab, !webKitHasBack, hasPageBehindNewTab {
            presentNewTab()
            return
        }
        webKit()
    }

    private var hasPageBehindNewTab: Bool {
        webView.url != nil || url != nil || requestedURL != nil
    }

    /// Hide the page and show the new tab. The web view keeps its history so Forward returns.
    private func presentNewTab() {
        webView.stopLoading()
        isLoading = false
        progress = 0
        loadError = nil
        coveringWithStartPage = true
        if !isAudioMuted {
            suspendedForNewTab = true
            webView.setAllMediaPlaybackSuspended(true) { }
        }
        refreshHistoryButtons()
        onSessionRelevantChange?()
    }

    private func leaveNewTab() {
        coveringWithStartPage = false
        mainFramePainted = false
        if suspendedForNewTab {
            suspendedForNewTab = false
            if !isAudioMuted { webView.setAllMediaPlaybackSuspended(false) { } }
        }
        if webView.backForwardList.currentItem == nil, let target = requestedURL ?? url {
            loadRequestCount += 1
            webView.load(URLRequest(url: target))
        }
        refreshHistoryButtons()
        onSessionRelevantChange?()
    }

    /// A load that was not a restored hop replaces the fallback trail with WebKit's list.
    func noteNavigationFinished() {
        if preserveFallback {
            preserveFallback = false
            refreshHistoryButtons()
            return
        }
        if fallbackTrail != nil {
            fallbackTrail = nil
            webView.allowsBackForwardNavigationGestures = true
        }
        refreshHistoryButtons()
    }

    func find(_ text: String, backwards: Bool, completion: @escaping (Bool) -> Void) {
        guard !text.isEmpty else { completion(false); return }
        let config = WKFindConfiguration()
        config.backwards = backwards
        config.caseSensitive = false
        config.wraps = true
        webView.find(text, configuration: config) { result in completion(result.matchFound) }
    }

    func setZoom(_ factor: CGFloat) {
        let zoom = min(3, max(0.5, factor))
        webView.pageZoom = zoom
        onZoomChanged?(zoom)
    }

    func setPinned(_ pinned: Bool) { isPinned = pinned }

    func setMuted(_ muted: Bool) {
        guard muted != isAudioMuted || muted else { return }
        isAudioMuted = muted
        if muted { isAudible = true }
        suspendedBecauseHidden = false
        webView.setAllMediaPlaybackSuspended(muted) { }
    }

    /// Quiet a tab that is no longer visible, so WebKit can treat it as idle.
    func suspendBecauseHidden() {
        guard !suspendedBecauseHidden else { return }
        suspendedBecauseHidden = true
        if !isAudioMuted {
            webView.setAllMediaPlaybackSuspended(true) { }
        }
    }

    /// Bring a tab's media back when it is selected again. A user mute stays muted.
    func resumeFromHidden() {
        let wasHidden = suspendedBecauseHidden
        suspendedBecauseHidden = false
        guard wasHidden, !isAudioMuted, !suspendedForNewTab else { return }
        webView.setAllMediaPlaybackSuspended(false) { }
    }

    func refreshAudible(completion: (@MainActor (Bool) -> Void)? = nil) {
        webView.requestMediaPlaybackState { [weak self] state in
            MainActor.assumeIsolated {
                guard let self else { return }
                let playing = state == .playing
                if playing { self.isAudible = true }
                else if !self.isAudioMuted, state == .none || state == .paused { self.isAudible = false }
                completion?(playing && !self.isAudioMuted)
            }
        }
    }

    /// Reads WebKit's session blob once. Fast saves reuse `cachedInteraction`.
    func rememberInteraction() {
        guard !withholdInteraction else { return }
        if let data = InteractionArchive.capture(webView) {
            cachedInteraction = data
        }
    }

    /// Addresses to write into the session. Uses WebKit's list when this tab has one.
    func sessionRecord() -> SessionSnapshot.Tab? {
        // Back to the new tab still has the page loaded underneath. Save that page.
        let visible = coveringWithStartPage ? (url ?? requestedURL ?? pendingURL) : displayURL
        guard let url = SessionStore.sanitize(visible) else { return nil }
        let savedTitle = coveringWithStartPage ? (title.isEmpty ? (url.host() ?? "") : title) : displayTitle
        if let trail = fallbackTrail, !trail.isEmpty {
            return SessionSnapshot.Tab(url: url, title: savedTitle, pinned: isPinned,
                                        trail: trail, trailIndex: fallbackIndex,
                                        interaction: withholdInteraction ? nil : cachedInteraction)
        }
        let list = webView.backForwardList
        let map: (WKBackForwardListItem) -> SessionSnapshot.Entry? = { item in
            guard let url = SessionStore.sanitize(item.url) else { return nil }
            return SessionSnapshot.Entry(url: url, title: item.title ?? "")
        }
        // The page that was hidden under the new tab is not part of this tab's visible history.
        let back = list.backList.filter { $0 !== parkedItem }.compactMap(map)
        let forward = list.forwardList.compactMap(map)
        guard let currentURL = SessionStore.sanitize(list.currentItem?.url ?? url) else { return nil }
        let current = SessionSnapshot.Entry(url: currentURL, title: list.currentItem?.title ?? savedTitle)
        let entries = back + [current] + forward
        return SessionSnapshot.Tab(url: currentURL, title: savedTitle, pinned: isPinned,
                                    trail: entries, trailIndex: back.count,
                                    interaction: withholdInteraction ? nil : cachedInteraction)
    }

    func applySavedZoom(for host: String, zoom: Double) {
        guard appliedZoomHost != host else { return }
        appliedZoomHost = host
        webView.pageZoom = CGFloat(min(3, max(0.5, zoom)))
    }

    private func refreshHistoryButtons() {
        if coveringWithStartPage {
            canGoBack = false
            canGoForward = true
            return
        }
        if let trail = fallbackTrail {
            let backInTrail = TrailStep.destination(entries: trail, index: fallbackIndex, delta: -1) != nil
            canGoBack = backInTrail || (canReturnToNewTab && fallbackIndex == 0 && hasPageBehindNewTab)
            canGoForward = TrailStep.destination(entries: trail, index: fallbackIndex, delta: 1) != nil
        } else {
            canGoBack = webView.canGoBack || (canReturnToNewTab && hasPageBehindNewTab)
            canGoForward = webView.canGoForward
        }
    }

    /// Releases page resources when the tab closes.
    func tearDown() {
        observations.removeAll()
        webView.stopLoading()
        webView.pauseAllMediaPlayback { }
        webView.closeAllMediaPresentations { }
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.removeFromSuperview()
        onSessionRelevantChange = nil
    }

    // MARK: KVO

    private func observe() {
        let wv = webView
        observations = [
            wv.observe(\.title, options: [.new]) { [weak self] v, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.title = v.title ?? ""
                    self.onSessionRelevantChange?()
                }
            },
            wv.observe(\.url, options: [.new]) { [weak self] v, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let u = v.url {
                        if u.host() != self.url?.host() { self.favicon = nil }
                        if let old = self.url, !SelectionQuote.sameDocument(old, u) {
                            self.dropQuotedSelection()
                        }
                        if u != self.url {
                            self.hasLoginForm = false
                            self.sawPasswordField = false
                        }
                        self.url = u
                        self.requestedURL = nil
                    }
                    self.onSessionRelevantChange?()
                }
            },
            wv.observe(\.isLoading, options: [.new]) { [weak self] v, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // A load parked until the frame exists keeps the spinner up. WebKit
                    // reports not-loading until that request is actually handed over.
                    if self.loadWhenFramed != nil && !v.isLoading { return }
                    self.isLoading = v.isLoading
                }
            },
            wv.observe(\.estimatedProgress, options: [.new]) { [weak self] v, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let next = v.estimatedProgress
                    // The bar is the window width. Skip ticks smaller than a visible step.
                    if next == 0 || next >= 1 || abs(next - self.progress) >= 0.02 {
                        self.progress = next
                    }
                }
            },
            wv.observe(\.canGoBack, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.refreshHistoryButtons() }
            },
            wv.observe(\.canGoForward, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.refreshHistoryButtons() }
            },
            wv.observe(\.hasOnlySecureContent, options: [.new]) { [weak self] v, _ in
                MainActor.assumeIsolated { self?.hasOnlySecureContent = v.hasOnlySecureContent }
            },
        ]
    }

    /// Checks for a password field now and again shortly after, since many sites
    /// render their login form with JavaScript after the load finishes.
    /// Second look for a login form that a script renders after the load finishes.
    static let loginFormRecheckDelay: TimeInterval = 1.5

    func refreshLoginFormState() {
        let check = { [weak self] in
            guard let self else { return }
            PasswordHelper.detectLoginForm(in: self.webView) { [weak self] found in
                self?.hasLoginForm = found
                // A login page's form state stays out of the saved session.
                if found { self?.sawPasswordField = true }
            }
        }
        check()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.loginFormRecheckDelay) { MainActor.assumeIsolated { check() } }
    }

    func refreshFavicon() {
        FaviconLoader.shared.loadIcon(for: webView) { [weak self] image in
            if let image { self?.favicon = image }
        }
    }
}
