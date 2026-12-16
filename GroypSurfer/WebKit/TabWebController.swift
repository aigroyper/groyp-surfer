import AppKit
import WebKit
import os

private let crashLog = Logger(subsystem: "GroypSurfer", category: "WebContent")

/// What a tab's web view needs from the rest of the browser.
@MainActor
protocol TabHost: AnyObject {
    var downloads: DownloadManager { get }
    var prompter: UserPrompting { get }
    /// Opens a tab for a page-requested window (target=_blank / window.open). The returned
    /// tab's web view must be created from `configuration` and NOT loaded by us.
    func openPopupTab(configuration: WKWebViewConfiguration, from opener: BrowserTab, initialURL: URL?) -> BrowserTab
    /// Opens a URL in a new background/foreground tab (Cmd-click, middle-click).
    func openInNewTab(_ url: URL, from opener: BrowserTab, select: Bool)
    /// Opens a URL in a new window of the same profile.
    func openInNewWindow(_ url: URL)
    func closeTab(_ tab: BrowserTab)
    func post(_ notice: Notice)
    /// Configuration for a new (non-popup) tab.
    func makeWebViewConfiguration() -> WKWebViewConfiguration
    /// A main-frame load finished: time to offer saving a just-submitted login.
    func pageDidFinishLoading(_ tab: BrowserTab)
    func sitePolicy(for host: String) -> SitePolicy
    func rememberSite(_ choice: SiteChoice, kind: SitePermissionKind, host: String)
    /// A new main-frame document is starting. Session-only grants end here.
    func pageStartedLoading()
    var profile: BrowserProfile { get }
    /// Whether pages on `host` may autoplay with sound (per-site choice, else the profile default).
    func allowsAudibleAutoplay(host: String?) -> Bool
    /// Add `Sec-GPC: 1` to loads the browser starts.
    var sendsGlobalPrivacyControl: Bool { get }
    /// Settings ▸ Advanced security measures for this window's profile.
    var security: SecurityMeasures { get }
    /// Fingerprinting protection for pages on `site` (a host key; nil for non-web pages): the
    /// site's own level, else the profile's (Settings ▸ Shields).
    func fingerprintingLevel(forSite site: String?) -> FingerprintingLevel
    /// Whether pages on `site` may run scripts: the site's own choice, else the profile's Block
    /// scripts switch.
    func allowsJavaScript(onSite site: String) -> Bool
    /// A tab stopped showing `site` (it closed, or went to another site). Forget-me starts here.
    func tabLeftSite(_ site: String)
    /// Something an advanced security switch refused. Shows a short message.
    func noteSecurityBlock(_ block: SecurityBlock)
    /// The assistant is driving this tab: its pop-ups go to the assistant (`AgentDialogs`).
    func agentDrives(_ tab: BrowserTab) -> Bool
    /// Settings ▸ Privacy ▸ Link cleaning for a main-frame load from `page` to `destination`.
    /// All off when either is on a site the person allowed.
    func linkCleaning(from page: URL?, to destination: URL) -> LinkCleaning.Options
    /// Settings ▸ Advanced security measures ▸ Block dangerous sites, for this window's profile.
    var blocksDangerousSites: Bool { get }
}

/// WKNavigationDelegate + WKUIDelegate for one tab. All policy decisions are made here,
/// using pure helpers from Core where possible.
@MainActor
final class TabWebController: NSObject, WKNavigationDelegate, WKUIDelegate {
    weak var tab: BrowserTab?
    weak var host: TabHost?
    private var externalPromptShowing = false
    /// A navigation to load after cancelling the original one (HTTPS upgrade or tracker strip).
    private var pendingReplacement: URL?
    /// The last URL a navigation was rewritten to. Cleared when a load finishes or fails.
    private var lastReplacement: URL?
    /// Who sent the person to `pendingReplacement`, so the reload is judged like the navigation it
    /// replaces: a same-site link upgraded to HTTPS keeps its parameters.
    private var replacementSource: (url: URL, host: String?)?
    /// The main-frame address this load last reached. A server redirect counts as a link from it.
    private var mainFrameRequest: URL?
    /// The address of the last document the main frame committed. Pages loaded from a string have
    /// no back/forward item, so this stands in for one.
    private var committedURL: URL?
    /// The canonical page an AMP document sent this tab to. That page isn't sent on again, so two
    /// AMP pages naming each other can't bounce the tab back and forth.
    private var ampCanonicalVisit: URL?

    init(host: TabHost?) {
        self.host = host
        // Load the lists on disk before the first page, so it is checked too.
        if host?.blocksDangerousSites == true { DangerousSites.shared.start() }
    }

    // MARK: Navigation policy

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 preferences: WKWebpagePreferences,
                 decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        let decision = navigationDecision(for: navigationAction, webView: webView)
        if decision == .allow {
            let isMain = navigationAction.targetFrame?.isMainFrame ?? true
            let page = isMain ? navigationAction.request.url : webView.url
            MediaAutoplay.apply(preferences, allowSound: host?.allowsAudibleAutoplay(host: SiteHost.key(for: page)) ?? true)
            if isMain, let security = host?.security {
                Self.applySecurity(security, to: preferences, for: page)
            }
            if isMain, let host, let site = SiteHost.key(for: page), !host.allowsJavaScript(onSite: site) {
                preferences.allowsContentJavaScript = false
            }
            if isMain, let host {
                // Strict adds a page script (PageScriptHost); WebKit's own protection runs for both levels.
                let protects = host.fingerprintingLevel(forSite: SiteHost.key(for: page)).usesWebKitProtection
                Fingerprinting.apply(protects, to: preferences)
                Fingerprinting.applyFonts(protects, to: webView.configuration.preferences)
            }
        }
        if decision == .allow, navigationAction.targetFrame?.isMainFrame ?? true {
            mainFrameRequest = navigationAction.request.url
        }
        let replacement = pendingReplacement
        pendingReplacement = nil
        decisionHandler(decision, preferences)
        if decision == .cancel, let replacement {
            webView.load(URLRequest(url: replacement))
        }
    }

    /// Page JavaScript and Lockdown Mode for a main-frame load. WebKit keeps both for the
    /// whole page, frames included.
    static func applySecurity(_ security: SecurityMeasures, to preferences: WKWebpagePreferences, for page: URL?) {
        if !security.allowsJavaScript(on: page) { preferences.allowsContentJavaScript = false }
        if security.lockdownMode { preferences.isLockdownModeEnabled = true }
    }

    private func navigationDecision(for navigationAction: WKNavigationAction, webView: WKWebView) -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true

        // A Tor window loads nothing from the network until Tor is connected. The page waits and
        // opens by itself once it is (see TorWindow). The proxy would refuse it anyway.
        if host?.profile.isTor == true, !TorLauncher.shared.isReady, TorWindow.needsTor(url) {
            if isMainFrame, let tab, let store = host as? TabStore { store.torWindow?.hold(url, in: tab) }
            return .cancel
        }

        // A swipe or menu Back that would reveal the page hidden under the new tab shows the new tab.
        if navigationAction.navigationType == .backForward, isMainFrame,
           tab?.coversInsteadOfGoingBack(to: url) == true {
            return .cancel
        }

        // A file the person opened (⌘O, or dropped on a tab) may load. Every other file: address is blocked.
        if url.isFileURL, isMainFrame, let tab {
            if tab.takeDroppedFileNavigation(url) { return .cancel }
            if tab.allowsFileNavigation(url) { return .allow }
        }

        switch NavigationPolicy.decide(for: url) {
        case .block:
            return .cancel
        case .askToOpenExternally(let external):
            // Only main-frame navigations or explicit clicks may ask; hidden iframes can't nag.
            let isMain = navigationAction.targetFrame?.isMainFrame ?? true
            if isMain || navigationAction.navigationType == .linkActivated {
                askToOpenExternally(external, from: webView.url)
            }
            return .cancel
        case .allow:
            if isMainFrame, !opensInNewTab(navigationAction), let danger = dangerousSite(url) {
                tab?.loadError = .dangerousSite(danger, url: url)
                return .cancel
            }
            if let replacement = replacementURL(for: url, navigation: navigationAction, webView: webView) {
                pendingReplacement = replacement
                return .cancel
            }
        }

        // HTTPS-only: what is still plain HTTP after the upgrade (a redirect loop back to http,
        // a form post, a history step) doesn't load.
        if isMainFrame, let security = host?.security, security.refusesMainFrame(url) {
            host?.noteSecurityBlock(.insecurePage(url.host() ?? url.absoluteString))
            return .cancel
        }

        if navigationAction.shouldPerformDownload {
            if host?.security.blockDownloads == true {
                host?.downloads.noteBlocked(url)
                return .cancel
            }
            return .download
        }

        // Popups follow the destination's own setting, decided before it loads. Setting it after the
        // page starts would let the previous site's choice apply to the new page's first scripts.
        if isMainFrame, navigationAction.targetFrame != nil {
            applyPopupPolicy(for: url, on: webView)
        }

        // Cmd-click / middle-click on a link → new tab (background unless Shift is held). The link is
        // cleaned here, where its source is known; the new tab checks it for danger on its own.
        if opensInNewTab(navigationAction), let tab {
            let cleaned = cleanedLink(url, from: sourceHost(of: navigationAction, url: url, webView: webView), webView: webView) ?? url
            host?.openInNewTab(cleaned, from: tab, select: navigationAction.modifierFlags.contains(.shift))
            return .cancel
        }

        return .allow
    }

    /// Cmd-click or middle-click on a web link.
    private func opensInNewTab(_ navigationAction: WKNavigationAction) -> Bool {
        guard navigationAction.navigationType == .linkActivated,
              navigationAction.modifierFlags.contains(.command) || navigationAction.buttonNumber == 2,
              let scheme = navigationAction.request.url?.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    // MARK: Dangerous sites and link cleaning

    /// Why `url` is on a dangerous-site list, while the profile checks. Server redirects reach
    /// this too, so a link that bounces to a listed site is stopped at the bounce.
    private func dangerousSite(_ url: URL) -> SiteDanger? {
        guard let host, host.blocksDangerousSites else { return nil }
        return DangerousSites.shared.danger(for: url, profile: host.profile)
    }

    /// `url` with redirectors skipped, AMP copies swapped and tracking parameters dropped, as
    /// Settings ▸ Privacy ▸ Link cleaning says. Nil when nothing changes.
    private func cleanedLink(_ url: URL, from source: String?, webView: WKWebView) -> URL? {
        guard let host else { return nil }
        // The committed page, not a provisional one: the page the person is leaving.
        let page = webView.backForwardList.currentItem?.url ?? committedURL
        let options = host.linkCleaning(from: page, to: url)
        guard !options.isEmpty else { return nil }
        return LinkCleaning.clean(url, from: source, options: options)
    }

    /// Who sent the person to `url`. A server redirect is judged as if the redirecting address had
    /// linked here. Nil for the address bar, a bookmark, another app or an opaque origin.
    private func sourceHost(of navigation: WKNavigationAction, url: URL, webView: WKWebView) -> String? {
        if let pending = replacementSource, pending.url == url {
            replacementSource = nil
            return pending.host
        }
        if Self.isRedirect(navigation) {
            return mainFrameRequest?.host()
        }
        if Self.isBrowserInitiated(navigation, webViewURL: webView.url) { return nil }
        // `sourceFrame` is declared non-null, but older WebKit leaves it nil for loads the app starts.
        // Newer WebKit gives the main frame with the current page's origin for those, which is why
        // they are told apart above.
        guard let frame = navigation.value(forKey: "sourceFrame") as? WKFrameInfo else { return nil }
        // The main frame's info can still describe the page before the last one the browser loaded
        // (after an address-bar load, a link on the new page reported the old page's origin). The
        // committed page is the one the person is on, so it says who links.
        if frame.isMainFrame, let page = webView.backForwardList.currentItem?.url ?? committedURL,
           let pageHost = page.host(), !pageHost.isEmpty {
            return pageHost
        }
        let origin = frame.securityOrigin.host
        return origin.isEmpty ? nil : origin
    }

    /// A load the browser started with `webView.load`: the address bar, a bookmark, another app.
    ///
    /// WebKit doesn't say so directly, and `sourceFrame` is the current page either way. But while
    /// the app's request waits for this decision, `webView.url` already shows it, whereas a link or
    /// script on the page leaves `webView.url` on that page until the load starts. A page's own
    /// navigations also carry a Referer by now (unless its referrer policy drops it). Redirects
    /// are checked before this.
    nonisolated static func isBrowserInitiated(_ navigation: WKNavigationAction, webViewURL: URL?) -> Bool {
        guard let requested = navigation.request.url, webViewURL == requested else { return false }
        return navigation.request.value(forHTTPHeaderField: "Referer") == nil
    }

    /// A server redirect (WebKit's private `_isRedirect`, there since macOS 10.13).
    static func isRedirect(_ navigation: WKNavigationAction) -> Bool {
        guard navigation.responds(to: NSSelectorFromString("_isRedirect")) else { return false }
        return (navigation.value(forKey: "_isRedirect") as? Bool) ?? false
    }

    /// HTTPS-only for public hosts, and link cleaning (`cleanedLink`) on a main-frame load.
    /// A URL the person typed as `http://` is left on HTTP. A remembered exception is too.
    ///
    /// The replacement is loaded with `webView.load`, which always targets the main frame, so it only
    /// applies to a main-frame GET that is not a back/forward step. Rewriting a subframe would let an
    /// iframe navigate the whole tab, and rewriting a POST would drop its body.
    private func replacementURL(for url: URL, navigation: WKNavigationAction, webView: WKWebView) -> URL? {
        guard Self.mayReplace(isMainFrame: navigation.targetFrame?.isMainFrame,
                              method: navigation.request.httpMethod,
                              type: navigation.navigationType),
              !opensInNewTab(navigation) else { return nil }
        let source = sourceHost(of: navigation, url: url, webView: webView)
        let next = cleanedLink(url, from: source, webView: webView) ?? url
        let strict = host?.security.httpsOnly ?? false
        let typed = (tab?.consumeTypedHTTP() ?? false) && !strict
        let key = SiteHost.key(for: next) ?? ""
        let exception = key.isEmpty || strict ? false : (host?.sitePolicy(for: key).allowHTTP ?? false)
        var result: URL? = next == url ? nil : next
        if let https = NavigationPolicy.httpsUpgrade(of: next), !typed, !exception {
            result = https
        }
        guard let result else { return nil }
        // A server that keeps redirecting back to http (or re-adding trackers) would loop forever.
        // The second identical rewrite in one load is let through as the server sent it.
        if result == lastReplacement { return nil }
        lastReplacement = result
        replacementSource = (result, source)
        return result
    }

    /// Only a main-frame GET that is not a history step may be cancelled and reloaded at a new URL.
    nonisolated static func mayReplace(isMainFrame: Bool?, method: String?, type: WKNavigationType) -> Bool {
        guard isMainFrame == true else { return false }
        guard (method ?? "GET").uppercased() == "GET" else { return false }
        return type != .backForward && type != .formResubmitted
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let disposition = (navigationResponse.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")
        let policy = Self.responsePolicy(canShowMIMEType: navigationResponse.canShowMIMEType,
                                         isMainFrame: navigationResponse.isForMainFrame,
                                         contentDisposition: disposition,
                                         frameDownloadsThisPage: frameDownloadsThisPage)
        if policy == .download, !navigationResponse.isForMainFrame { frameDownloadsThisPage += 1 }
        let security = host?.security ?? SecurityMeasures()
        let filtered = security.filter(policy)
        if filtered != policy { host?.downloads.noteBlocked(navigationResponse.response.url) }
        decisionHandler(filtered)
    }

    /// Downloads started by an iframe on the current page. Reset when the main frame navigates.
    private var frameDownloadsThisPage = 0

    /// What to do with a response. A file WebKit can't show, or one sent as an attachment, is a download.
    ///
    /// Download pages such as opera.com's "thanks" page start the file from a hidden 1×1 iframe, as
    /// Chrome and Safari allow. Each download still opens the save panel, so nothing lands on disk
    /// without the person. To keep a page from stacking save panels, only its first iframe download
    /// goes through (Chrome similarly asks before a page's second automatic download); later ones are
    /// dropped until the tab navigates.
    nonisolated static func responsePolicy(canShowMIMEType: Bool, isMainFrame: Bool, contentDisposition: String?,
                                           frameDownloadsThisPage: Int) -> WKNavigationResponsePolicy {
        let attachment = contentDisposition?.lowercased().trimmingCharacters(in: .whitespaces).hasPrefix("attachment") ?? false
        guard !canShowMIMEType || attachment else { return .allow }
        if isMainFrame { return .download }
        return frameDownloadsThisPage == 0 ? .download : .cancel
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        host?.downloads.adopt(download)
        if navigationAction.targetFrame?.isMainFrame ?? true { tab?.navigationBecameDownload() }
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        host?.downloads.adopt(download)
        if navigationResponse.isForMainFrame { tab?.navigationBecameDownload() }
    }

    // MARK: Navigation lifecycle

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        frameDownloadsThisPage = 0
        host?.pageStartedLoading()
        tab?.loadError = nil
        tab?.noteProvisionalNavigation()
    }

    /// WebKit's private content-blocker callback (WKNavigationDelegatePrivate, macOS 11+): one call
    /// per action a rule list took on a load. Counts the ads and trackers blocked on this page.
    @objc(_webView:contentRuleListWithIdentifier:performedAction:forURL:)
    func _webView(_ webView: WKWebView, contentRuleListWithIdentifier identifier: String,
                  performedAction action: NSObject, forURL url: URL) {
        guard action.responds(to: NSSelectorFromString("blockedLoad")),
              (action.value(forKey: "blockedLoad") as? Bool) == true else { return }
        tab?.noteBlocked(url)
    }

    private func applyPopupPolicy(for url: URL, on webView: WKWebView) {
        guard let host, let site = SiteHost.key(for: url) else { return }
        webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically =
            Self.opensWindowsAutomatically(site: host.sitePolicy(for: site).popups, security: host.security)
    }

    /// Pop-ups without a click: only on a site allowed to, and never with Block pop-ups on.
    nonisolated static func opensWindowsAutomatically(site: SiteChoice, security: SecurityMeasures) -> Bool {
        site == .allow && !security.blockPopups
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        committedURL = webView.url
        // A new page: the last one's unsent form edits went with it.
        tab?.hasFormEdits = false
        if let tab, let store = host as? TabStore { store.passwordsPageCommitted(tab) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        lastReplacement = nil
        followAmpCanonical(in: webView)
        tab?.noteMainFramePainted()
        tab?.noteNavigationFinished()
        tab?.isShowingPDF = PDFMarkupSession.isDisplayingPDF(webView)
        tab?.refreshFavicon()
        tab?.refreshLoginFormState()
        if let tab { host?.pageDidFinishLoading(tab) }
    }

    // MARK: AMP pages

    /// Brave's second de-AMP step, behind the same setting: a page that turns out to be an AMP
    /// document (`<html amp>` or `<html ⚡>`) whose canonical link is on another host is swapped for
    /// that page. `location.replace` drops the AMP copy from history, so Back doesn't return to it.
    private func followAmpCanonical(in webView: WKWebView) {
        guard let page = webView.url, LinkCleaning.isWeb(page), let host else { return }
        let arrivedFromAmp = ampCanonicalVisit.map { $0.host() == page.host() } ?? false
        ampCanonicalVisit = nil
        guard !arrivedFromAmp, host.linkCleaning(from: page, to: page).deAmp else { return }
        webView.evaluateJavaScript(Self.ampCanonicalScript, in: nil, in: .defaultClient) { [weak self, weak webView] result in
            guard let self, let webView, webView.url == page, case .success(let value) = result,
                  let target = LinkCleaning.ampCanonicalTarget(page: page, canonical: value as? String),
                  let literal = Self.javaScriptString(target.absoluteString) else { return }
            self.ampCanonicalVisit = target
            webView.evaluateJavaScript("location.replace(\(literal))", in: nil, in: .defaultClient) { _ in }
        }
    }

    /// The canonical address of an AMP document, or an empty string for any other page.
    static let ampCanonicalScript = """
        (() => {
          const root = document.documentElement;
          if (!root || !(root.hasAttribute('amp') || root.hasAttribute('⚡'))) return '';
          const link = document.querySelector('link[rel~="canonical"][href]');
          return link ? link.href : '';
        })()
        """

    /// `value` as a JavaScript string literal.
    nonisolated static func javaScriptString(_ value: String) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        report(error, webView: webView)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        report(error, webView: webView)
    }

    private func report(_ error: Error, webView: WKWebView) {
        // A cancel is ignorable and is how a replacement starts, so it must not clear the loop guard.
        guard !PageLoadError.isIgnorable(error) else { return }
        lastReplacement = nil
        tab?.loadError = PageLoadError(error: error, url: tab?.requestedURL ?? webView.url)
    }

    /// The web view's host gave it a real size. A load that was waiting can start.
    func hostFrameDidChange() {
        tab?.deliverFramedLoadIfNeeded()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard let tab else { return }
        let page = webView.url ?? tab.displayURL
        let name = tab.displayTitle
        if tab.reloadAfterWebContentCrash() {
            crashLog.error("Web content process ended for \(page?.host() ?? "page", privacy: .public); reloaded")
            host?.post(Notice(text: "\u{201C}\(name)\u{201D} stopped working and was reloaded.",
                              symbol: .refreshCcwDot, kind: .error))
            return
        }
        crashLog.error("Web content process ended again for \(page?.host() ?? "page", privacy: .public); showing error")
        tab.loadError = .webContentCrashed(url: page)
    }

    // Server trust stays on WebKit’s default check. Only HTTP name-and-password
    // challenges get a sheet. Implementing this method replaces the default for
    // every challenge, so anything else must use performDefaultHandling.
    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let method = challenge.protectionSpace.authenticationMethod
        guard method == NSURLAuthenticationMethodHTTPBasic
                || method == NSURLAuthenticationMethodHTTPDigest
                || method == NSURLAuthenticationMethodNTLM else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        if challenge.previousFailureCount > 2 {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        guard let host else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        let space = challenge.protectionSpace
        let who = space.host.isEmpty ? "This site" : space.host
        var message = "\(who) asked for a name and password."
        if let realm = space.realm, !realm.isEmpty { message += "\n\n\(realm)" }
        if challenge.previousFailureCount > 0 { message += "\n\nThe name or password was not accepted." }
        host.prompter.credentials(title: "Sign in to \(who)", message: message,
                                  username: challenge.proposedCredential?.user ?? "") { username, password in
            guard let username, let password else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            let credential = URLCredential(user: username, password: password, persistence: .forSession)
            completionHandler(.useCredential, credential)
        }
    }

    /// WebKit calls this when the main frame has painted. The selector is private; if this
    /// system does not send it, the document-end paint script is the signal instead.
    /// First visually non-empty layout is bit 1, first paint is bit 5, first meaningful paint is bit 7.
    @objc(_webView:renderingProgressDidChange:)
    func webView(_ webView: WKWebView, renderingProgressDidChange progressEvents: UInt) {
        let painted: UInt = (1 << 1) | (1 << 5) | (1 << 7)
        if progressEvents & painted != 0 {
            tab?.noteMainFramePainted()
        }
    }

    // MARK: Windows

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let tab, let host else { return nil }
        if let url = navigationAction.request.url, case .askToOpenExternally(let ext) = NavigationPolicy.decide(for: url) {
            askToOpenExternally(ext, from: webView.url)
            return nil
        }
        if let url = navigationAction.request.url, NavigationPolicy.decide(for: url) == .block {
            return nil
        }
        // The frame that asked decides, not whatever the tab shows: an iframe on an allowed page does
        // not inherit that page's popup choice.
        let origin = navigationAction.sourceFrame.securityOrigin
        let requester = origin.host.isEmpty ? SiteHost.key(for: webView.url) : SiteHost.stripWWW(origin.host)
        if let site = requester, host.sitePolicy(for: site).popups == .deny {
            return nil
        }
        // With popups set to Ask, WebKit only calls this for a user gesture.
        return host.openPopupTab(configuration: configuration, from: tab, initialURL: navigationAction.request.url).webView
    }

    func webViewDidClose(_ webView: WKWebView) {
        if let tab { host?.closeTab(tab) }
    }

    // MARK: Permissions

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        guard let host else { decisionHandler(.deny); return }
        // Tor windows never share the camera or microphone: video and voice calls are WebRTC,
        // which is off there, and a device's picture or sound can identify the person.
        if host.profile.isTor { decisionHandler(.deny); return }
        if host.security.blockDeviceAccess {
            let what = type == .camera ? "the camera" : (type == .microphone ? "the microphone" : "the camera and microphone")
            host.noteSecurityBlock(.deviceAccess(what, site: Self.describe(origin)))
            decisionHandler(.deny)
            return
        }
        let what: String
        switch type {
        case .camera: what = "your camera"
        case .microphone: what = "your microphone"
        case .cameraAndMicrophone: what = "your camera and microphone"
        @unknown default: what = "a capture device"
        }
        let site = Self.describe(origin)
        let key = SiteHost.stripWWW(origin.host)
        let policy = host.sitePolicy(for: key)
        let wantsCamera = type == .camera || type == .cameraAndMicrophone
        let wantsMicrophone = type == .microphone || type == .cameraAndMicrophone
        switch SiteAccess.decision(camera: policy.camera, microphone: policy.microphone,
                                    wantsCamera: wantsCamera, wantsMicrophone: wantsMicrophone) {
        case .allow:
            decisionHandler(.grant)
            return
        case .deny:
            decisionHandler(.deny)
            return
        case .ask:
            break
        }
        host.prompter.choose(
            title: "Allow “\(site)” to use \(what)?",
            message: "Only allow this if you trust the site. Always allow is remembered for this site.",
            options: ["Don’t Allow", "Allow once", "Always allow"]
        ) { index in
            switch index {
            case 1:
                decisionHandler(.grant)
            case 2:
                if wantsCamera { host.rememberSite(.allow, kind: .camera, host: key) }
                if wantsMicrophone { host.rememberSite(.allow, kind: .microphone, host: key) }
                decisionHandler(.grant)
            default:
                if wantsCamera { host.rememberSite(.deny, kind: .camera, host: key) }
                if wantsMicrophone { host.rememberSite(.deny, kind: .microphone, host: key) }
                decisionHandler(.deny)
            }
        }
    }

    /// Screen sharing (getDisplayMedia). WebKit's delegate method for it is private; without it every
    /// request is refused. Always asks, as Chrome does. See ScreenSharing.swift.
    @objc(_webView:requestDisplayCapturePermissionForOrigin:initiatedByFrame:withSystemAudio:decisionHandler:)
    func webView(_ webView: WKWebView, requestDisplayCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, withSystemAudio: Bool,
                 decisionHandler: @escaping (Int) -> Void) {
        guard let host, !host.profile.isTor else { decisionHandler(ScreenSharing.Decision.deny.rawValue); return }
        let site = Self.describe(origin)
        if host.security.blockDeviceAccess {
            host.noteSecurityBlock(.deviceAccess("your screen", site: site))
            decisionHandler(ScreenSharing.Decision.deny.rawValue)
            return
        }
        host.prompter.choose(title: ScreenSharing.title(site: site),
                             message: ScreenSharing.message(systemAudio: withSystemAudio),
                             options: ScreenSharing.options) { index in
            decisionHandler(ScreenSharing.decision(forOption: index).rawValue)
        }
    }

    /// Camera, microphone or screen capture started or stopped on this page (private delegate method).
    @objc(_webView:mediaCaptureStateDidChange:)
    func webView(_ webView: WKWebView, mediaCaptureStateDidChange state: UInt) {
        tab?.isSharingScreen = ScreenSharing.isSharing(webView)
    }

    @available(macOS 27.0, *)
    func webView(_ webView: WKWebView, requestGeolocationPermissionFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        // Tor windows never give out the Mac's location: it would undo hiding the IP address.
        guard let host, !host.profile.isTor else { decisionHandler(.deny); return }
        let key = SiteHost.stripWWW(origin.host)
        let site = Self.describe(origin)
        if host.security.blockDeviceAccess {
            host.noteSecurityBlock(.deviceAccess("your location", site: site))
            decisionHandler(.deny)
            return
        }
        switch host.sitePolicy(for: key).location {
        case .allow:
            grantLocation(decisionHandler)
        case .deny:
            decisionHandler(.deny)
        case .ask:
            host.prompter.choose(
                title: "Allow “\(site)” to use your location?",
                message: "Only allow this if you trust the site. Always allow is remembered for this site.",
                options: ["Don’t Allow", "Allow once", "Always allow"]
            ) { [weak self] index in
                switch index {
                case 1:
                    self?.grantLocation(decisionHandler)
                case 2:
                    self?.grantLocation { allowed in
                        if allowed { host.rememberSite(.allow, kind: .location, host: key) }
                        decisionHandler(allowed ? .grant : .deny)
                    }
                default:
                    host.rememberSite(.deny, kind: .location, host: key)
                    decisionHandler(.deny)
                }
            }
        }
    }

    private func grantLocation(_ decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        grantLocation { [weak self] allowed in
            if !allowed {
                self?.host?.post(Notice(text: "Location is turned off for Groyp Surfer in System Settings", symbol: .mapPin, kind: .info))
            }
            decisionHandler(allowed ? .grant : .deny)
        }
    }

    private func grantLocation(_ done: @escaping (Bool) -> Void) {
        LocationAccess.shared.authorize(done)
    }

    // MARK: JavaScript dialogs

    /// A pop-up in a tab the assistant drives is held for it (see `AgentDialogs`); `show` is the
    /// person's sheet, used now otherwise, or later if the assistant leaves it unanswered.
    private func holdForAgent(_ webView: WKWebView, kind: AgentDialogs.Kind, message: String, defaultText: String = "",
                              frame: WKFrameInfo?, answer: @escaping (Bool, String?) -> Void, show: @escaping () -> Void) -> Bool {
        guard let host, let tab, host.agentDrives(tab) else { return false }
        let site = frame.map { Self.describe($0.securityOrigin) } ?? (tab.displayURL?.host() ?? "This page")
        AgentDialogs.hold(AgentDialogs.Pending(kind: kind, message: message, defaultText: defaultText, site: site,
                                               answer: answer, present: show), for: webView)
        return true
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        guard let host else { completionHandler(); return }
        let show = { host.prompter.alert(title: "\(Self.describe(frame.securityOrigin)) says", message: message, completion: completionHandler) }
        if holdForAgent(webView, kind: .alert, message: message, frame: frame, answer: { _, _ in completionHandler() }, show: show) { return }
        show()
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        guard let host else { completionHandler(false); return }
        let show = {
            host.prompter.confirm(title: "\(Self.describe(frame.securityOrigin)) says", message: message,
                                  confirmTitle: "OK", cancelTitle: "Cancel", style: .informational, completion: completionHandler)
        }
        if holdForAgent(webView, kind: .confirm, message: message, frame: frame, answer: { ok, _ in completionHandler(ok) }, show: show) { return }
        show()
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        guard let host else { completionHandler(nil); return }
        let show = {
            host.prompter.textInput(title: "\(Self.describe(frame.securityOrigin)) asks", message: prompt,
                                    defaultText: defaultText ?? "", completion: completionHandler)
        }
        if holdForAgent(webView, kind: .prompt, message: prompt, defaultText: defaultText ?? "", frame: frame,
                        answer: { _, text in completionHandler(text) }, show: show) { return }
        show()
    }

    /// "Leave this page?" for a page with unsaved changes (WebKit asks only after the person or the
    /// assistant used the page). WebKit's delegate method for it is private; Safari answers it the same way.
    @objc(_webView:runBeforeUnloadConfirmPanelWithMessage:initiatedByFrame:completionHandler:)
    func webView(_ webView: WKWebView, runBeforeUnloadConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        guard let host else { completionHandler(true); return }
        let show = {
            host.prompter.confirm(title: "Leave this page?", message: "Changes you made may not be saved.",
                                  confirmTitle: "Leave", cancelTitle: "Stay", style: .informational, completion: completionHandler)
        }
        if holdForAgent(webView, kind: .beforeunload, message: "", frame: frame, answer: { ok, _ in completionHandler(ok) }, show: show) { return }
        show()
    }

    // MARK: File upload

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.canChooseFiles = true
        panel.message = "Choose a file to upload to \(Self.describe(frame.securityOrigin))"
        // The assistant clicked an upload button: the person still picks, and knows who asked.
        if let host, let tab, host.agentDrives(tab) {
            panel.message = "The assistant clicked an upload button on \(Self.describe(frame.securityOrigin)). Choose the file to upload, or Cancel."
            panel.prompt = "Upload"
        }
        if let window = webView.window {
            panel.beginSheetModal(for: window) { r in completionHandler(r == .OK ? panel.urls : nil) }
        } else {
            completionHandler(panel.runModal() == .OK ? panel.urls : nil)
        }
    }

    // MARK: External apps

    private func askToOpenExternally(_ url: URL, from page: URL?) {
        guard let host, !externalPromptShowing else { return }
        // Another app would open the link with its own connection, outside Tor.
        if host.security.blockExternalApps || host.profile.isTor {
            host.noteSecurityBlock(.externalApp(url.scheme ?? "app"))
            return
        }
        let scheme = url.scheme ?? "this"
        guard let appURL = NSWorkspace.shared.urlForApplication(toOpen: url) else {
            host.post(Notice(text: "No app on this Mac can open \(scheme): links", symbol: .badgeHelp, kind: .error))
            return
        }
        let appName = FileManager.default.displayName(atPath: appURL.path).replacingOccurrences(of: ".app", with: "")
        let site = page?.host() ?? "This page"
        externalPromptShowing = true
        host.prompter.confirm(
            title: "Open “\(appName)”?",
            message: "\(site) wants to open a \(scheme): link in \(appName).\n\n\(url.absoluteString.prefix(300))",
            confirmTitle: "Open \(appName)", cancelTitle: "Cancel", style: .informational
        ) { [weak self] ok in
            self?.externalPromptShowing = false
            if ok { NSWorkspace.shared.open(url) }
        }
    }

    static func describe(_ origin: WKSecurityOrigin) -> String {
        let defaultPort = (origin.protocol == "https" && origin.port == 443) || (origin.protocol == "http" && origin.port == 80)
        if origin.host.isEmpty { return "This page" }
        return origin.port == 0 || defaultPort ? origin.host : "\(origin.host):\(origin.port)"
    }
}
