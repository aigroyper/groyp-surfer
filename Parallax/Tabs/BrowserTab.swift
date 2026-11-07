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

    /// Invoked whenever persisted state (URL/title) changes.
    var onSessionRelevantChange: (() -> Void)?

    let controller: TabWebController
    private var observations: [NSKeyValueObservation] = []

    init(pendingURL: URL? = nil, title: String = "",
         configuration: WKWebViewConfiguration? = nil, host: TabHost?) {
        self.webView = WebViewFactory.makeWebView(configuration: configuration ?? host?.makeWebViewConfiguration())
        self.title = title
        self.pendingURL = pendingURL
        self.controller = TabWebController(host: host)
        controller.tab = self
        webView.navigationDelegate = controller
        webView.uiDelegate = controller
        observe()
    }

    // MARK: Derived state

    /// What the address bar shows when not editing.
    var displayURL: URL? { url ?? requestedURL ?? pendingURL }

    var isStartPage: Bool { displayURL == nil && !isLoading && loadError == nil }

    var displayTitle: String {
        if isStartPage { return "PARALLAX" }
        if !title.isEmpty { return title }
        return displayURL?.host() ?? displayURL?.absoluteString ?? "Untitled"
    }

    // MARK: Actions

    func load(_ url: URL) {
        pendingURL = nil
        requestedURL = url
        loadError = nil
        savePrompt = nil
        loadRequestCount += 1
        webView.load(URLRequest(url: url))
        onSessionRelevantChange?()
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
    func goBack() { loadError = nil; webView.goBack() }
    func goForward() { loadError = nil; webView.goForward() }

    func find(_ text: String, backwards: Bool, completion: @escaping (Bool) -> Void) {
        guard !text.isEmpty else { completion(false); return }
        let config = WKFindConfiguration()
        config.backwards = backwards
        config.caseSensitive = false
        config.wraps = true
        webView.find(text, configuration: config) { result in completion(result.matchFound) }
    }

    func setZoom(_ factor: CGFloat) { webView.pageZoom = min(3, max(0.5, factor)) }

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
            wv.observe(\.canGoBack, options: [.new]) { [weak self] v, _ in
                MainActor.assumeIsolated { self?.canGoBack = v.canGoBack }
            },
            wv.observe(\.canGoForward, options: [.new]) { [weak self] v, _ in
                MainActor.assumeIsolated { self?.canGoForward = v.canGoForward }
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
