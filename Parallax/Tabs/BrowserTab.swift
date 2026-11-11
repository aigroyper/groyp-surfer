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
    @Published private(set) var progress: Double = 0
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var hasOnlySecureContent = false
    @Published var favicon: NSImage?
    @Published var loadError: PageLoadError?
    /// The page shows a password field (drives the toolbar key button's highlight).
    @Published private(set) var hasLoginForm = false
    /// Saved-login dropdown under the focused login field (nil = hidden).
    @Published var autofill: AutofillMenu?
    /// "Save / Update password?" offer.
    @Published var savePrompt: SavePrompt?
    /// A submitted login waiting for the page to finish signing in.
    var pendingCandidate: LoginCandidate?
    /// The username from the first step of a two-step login.
    var recentUsername: (site: String, username: String, at: Date)?

    /// A restored URL not yet loaded. Restored tabs load lazily on first activation.
    @Published private(set) var pendingURL: URL?
    /// The last URL we asked the web view to load. Shown while loading or after failure.
    @Published private(set) var requestedURL: URL?

    /// Number of times this tab asked WebKit to load something. Used by tests to prove
    /// that switching tabs doesn't trigger reloads.
    private(set) var loadRequestCount = 0

    @Published private(set) var isPinned = false
    @Published private(set) var isAudioMuted = false
    /// True while the tab is playing sound, or while it is muted after having played.
    @Published private(set) var isAudible = false
    /// Private windows do not offer to save passwords.
    var acceptsPasswordSave = true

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
    /// The new-tab page is showing over a page that Forward can reveal again.
    @Published private(set) var coveringWithStartPage = false
    /// Playback was suspended only so the covered page stays quiet under the new tab.
    private var suspendedForNewTab = false

    let controller: TabWebController
    private var observations: [NSKeyValueObservation] = []

    init(pendingURL: URL? = nil, title: String = "", pinned: Bool = false,
         trail: [SessionSnapshot.Entry] = [], trailIndex: Int = 0, interaction: Data? = nil,
         configuration: WKWebViewConfiguration? = nil, host: TabHost?) {
        self.webView = WebViewFactory.makeWebView(configuration: configuration ?? host?.makeWebViewConfiguration())
        self.title = title
        self.pendingURL = pendingURL
        self.isPinned = pinned
        self.pendingInteraction = interaction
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
        savePrompt = nil
        loadRequestCount += 1
        if replaceParkedPage {
            replaceCurrentPage(with: url)
        } else {
            webView.load(URLRequest(url: url))
        }
        refreshHistoryButtons()
        onSessionRelevantChange?()
    }

    /// The new-tab page was covering a committed page. Replace that entry so Back returns
    /// to the new tab instead of the page that was hidden.
    private func replaceCurrentPage(with url: URL) {
        guard let data = try? JSONEncoder().encode(url.absoluteString),
              let literal = String(data: data, encoding: .utf8) else {
            webView.load(URLRequest(url: url))
            return
        }
        webView.evaluateJavaScript("location.replace(\(literal))") { [weak self] _, error in
            MainActor.assumeIsolated {
                guard let self, error != nil else { return }
                self.webView.load(URLRequest(url: url))
            }
        }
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
        if let pending = pendingURL { load(pending); return }
        if loadError != nil, let target = requestedURL ?? url {
            load(target)
        } else if webView.url != nil {
            loadRequestCount += 1
            webView.reload()
        } else if let target = requestedURL {
            load(target)
        }
    }

    func stop() { webView.stopLoading() }

    func goBack() { stepHistory(-1) { webView.goBack() } }
    func goForward() { stepHistory(1) { webView.goForward() } }

    private func stepHistory(_ delta: Int, webKit: () -> Void) {
        loadError = nil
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
        webView.setAllMediaPlaybackSuspended(muted) { }
    }

    func refreshAudible() {
        webView.requestMediaPlaybackState { [weak self] state in
            MainActor.assumeIsolated {
                guard let self else { return }
                if state == .playing { self.isAudible = true }
                else if !self.isAudioMuted, state == .none || state == .paused { self.isAudible = false }
            }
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
                                        interaction: InteractionArchive.capture(webView))
        }
        let list = webView.backForwardList
        let map: (WKBackForwardListItem) -> SessionSnapshot.Entry? = { item in
            guard let url = SessionStore.sanitize(item.url) else { return nil }
            return SessionSnapshot.Entry(url: url, title: item.title ?? "")
        }
        let back = list.backList.compactMap(map)
        let forward = list.forwardList.compactMap(map)
        guard let currentURL = SessionStore.sanitize(list.currentItem?.url ?? url) else { return nil }
        let current = SessionSnapshot.Entry(url: currentURL, title: list.currentItem?.title ?? savedTitle)
        let entries = back + [current] + forward
        return SessionSnapshot.Tab(url: currentURL, title: savedTitle, pinned: isPinned,
                                    trail: entries, trailIndex: back.count,
                                    interaction: InteractionArchive.capture(webView))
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
                        if u != self.url { self.hasLoginForm = false; self.autofill = nil }
                        self.url = u
                        self.requestedURL = nil
                    }
                    self.onSessionRelevantChange?()
                }
            },
            wv.observe(\.isLoading, options: [.new]) { [weak self] v, _ in
                MainActor.assumeIsolated { self?.isLoading = v.isLoading }
            },
            wv.observe(\.estimatedProgress, options: [.new]) { [weak self] v, _ in
                MainActor.assumeIsolated { self?.progress = v.estimatedProgress }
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
    func refreshLoginFormState() {
        let check = { [weak self] in
            guard let self else { return }
            PasswordHelper.detectLoginForm(in: self.webView) { [weak self] found in
                self?.hasLoginForm = found
            }
        }
        check()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { MainActor.assumeIsolated { check() } }
    }

    func refreshFavicon() {
        FaviconLoader.shared.loadIcon(for: webView) { [weak self] image in
            if let image { self?.favicon = image }
        }
    }
}
