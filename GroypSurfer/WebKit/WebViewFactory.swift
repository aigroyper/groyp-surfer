import AppKit
import WebKit

/// Creates WKWebView configurations with stock WebKit security behavior.
///
/// The user agent stays WebKit's own string. The suffix adds the system WebKit version
/// token (`Version/… Safari/605.1.15`, the same frozen token Safari sends) and nothing
/// else. YouTube live chat refuses the request when that Safari token is missing and
/// returns an "older version of your browser" page. The product name stays out of the
/// string: an unknown token makes some sites treat this as an embedded web view and
/// refuse to load. No certificate handling, no disabled fraud warnings. Page scripts
/// are installed by `PageScriptHost`: viewport, link, selection quote, and paint scripts, plus the YouTube
/// and Prime Video ad blockers (page world, those sites only). There is no password script.
@MainActor
enum WebViewFactory {
    /// One offscreen web view that starts WebKit (its Networking and GPU processes, and the
    /// prewarmed Web Content process the first tab takes) before the first tab navigates.
    /// Released once a tab hands WebKit a page: its own about:blank process is never reused by
    /// a tab, so keeping it would hold a Web Content process (about 12 MB) for nothing.
    private(set) static var warmer: WKWebView?

    /// Appended to WebKit's default user agent. Not a replacement for it.
    static var applicationNameForUserAgent: String {
        "Version/\(engineMarketingVersion) Safari/605.1.15"
    }

    /// Starts WebKit before the first tab navigates. Safe to call more than once.
    static func warm() {
        guard warmer == nil else { return }
        let webView = makeWebView(configuration: makeConfiguration())
        webView.frame = CGRect(x: 0, y: 0, width: 1280, height: 820)
        if let blank = URL(string: "about:blank") {
            webView.load(URLRequest(url: blank))
        }
        warmer = webView
    }

    /// A tab has handed WebKit its first page: the warm-up web view has done its job.
    static func releaseWarmer() {
        guard let webView = warmer else { return }
        warmer = nil
        webView.stopLoading()
    }

    /// Safari's marketing version, which tracks the system WebKit this app is linked to.
    /// Falls back to the OS version when Safari.app can't be read.
    static var engineMarketingVersion: String {
        if let safari = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari"),
           let version = Bundle(url: safari)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
           !version.isEmpty {
            return version
        }
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    static func makeConfiguration(contentController: WKUserContentController? = nil,
                                  dataStore: WKWebsiteDataStore? = nil) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        if let contentController { config.userContentController = contentController }
        // Cookies and site data for this profile. Tabs in one window share the store.
        config.websiteDataStore = dataStore ?? .default()
        // The profile's web extensions (none in private windows). See WebExtensions.swift.
        if #available(macOS 15.4, *) {
            config.webExtensionController = ExtensionHub.shared.controller(for: config.websiteDataStore)
        }
        config.applicationNameForUserAgent = applicationNameForUserAgent
        config.preferences.isFraudulentWebsiteWarningEnabled = true
        // Popups only from user gestures (WebKit default, stated explicitly).
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        // Off by default. Without it, player fullscreen buttons (Rumble, YouTube, …)
        // call requestFullscreen() and nothing happens.
        config.preferences.isElementFullscreenEnabled = true
        // Detached idle tabs pause JavaScript. A tab that is loading or playing media stays awake.
        config.preferences.inactiveSchedulingPolicy = .suspend
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        // Default policy allows playback only while muted. Every site may play with sound
        // without a click on that document. Pages that set muted themselves stay muted.
        MediaAutoplay.allowAudiblePlayback(config)
        WebCapability.enable(config)
        if #available(macOS 15.0, *) {
            config.upgradeKnownHostsToHTTPS = true
        }
        config.allowsAirPlayForMediaPlayback = true
        // Tor windows: no WebRTC, Safe Browsing or AirPlay, which would go around the proxy.
        if TorLauncher.shared.isTorStore(config.websiteDataStore) { TorWindow.harden(config) }
        return config
    }

    /// Builds a web view from `configuration`. When WebKit hands us a configuration in
    /// `createWebViewWith`, it must be used as-is so `window.opener` keeps working.
    static func makeWebView(configuration: WKWebViewConfiguration?) -> WKWebView {
        let configuration = configuration ?? makeConfiguration()
        // Popup configurations are created by WebKit and do not pick up the defaults above.
        configuration.preferences.isElementFullscreenEnabled = true
        configuration.preferences.inactiveSchedulingPolicy = .suspend
        MediaAutoplay.allowAudiblePlayback(configuration)
        WebCapability.enable(configuration)
        let tor = TorLauncher.shared.isTorStore(configuration.websiteDataStore)
        if tor { TorWindow.harden(configuration) }
        // The subclass rewrites WebKit's right-click menu into Chrome's (see PageContextMenu).
        let wv = GroypWebView(frame: .zero, configuration: configuration)
        #if DEBUG
        LiveObjects.webViews.add(wv)
        #endif
        wv.allowsBackForwardNavigationGestures = true
        wv.allowsMagnification = true
        wv.allowsLinkPreview = true
        // Developer tools are always available, as in Chrome (View ▸ Developer, Inspect).
        if #available(macOS 13.3, *) { wv.isInspectable = true }
        if tor { TorWindow.harden(wv) }
        return wv
    }
}

/// Turns on WebKit features that stay off unless the app asks.
/// Missing selectors are skipped. Passkeys use the system sheet when a site asks.
enum WebCapability {
    static func enable(_ configuration: WKWebViewConfiguration) {
        setFlag("_setWebAuthenticationEnabled:", on: configuration.preferences)
        setFlag("setAllowsPictureInPictureMediaPlayback:", on: configuration)
        // The macOS switch for picture in picture. Off by default, and without it every
        // requestPictureInPicture() fails with NotSupportedError (the config flag above is iOS-only).
        setFlag("_setAllowsPictureInPictureMediaPlayback:", on: configuration.preferences)
        // Adds Inspect Element to the right-click menu and lets the in-app inspector open.
        setFlag("_setDeveloperExtrasEnabled:", on: configuration.preferences)
        // getDisplayMedia() (screen sharing). Each request still asks: see ScreenSharing.swift.
        setFlag("_setScreenCaptureEnabled:", on: configuration.preferences)
    }

    /// Sets a private WebKit switch, if this WebKit has it.
    static func setFlag(_ selector: String, _ value: Bool = true, on object: NSObject) {
        let sel = NSSelectorFromString(selector)
        guard let method = class_getInstanceMethod(object_getClass(object), sel) else { return }
        let function = unsafeBitCast(
            method_getImplementation(method),
            to: (@convention(c) (AnyObject, Selector, Bool) -> Void).self)
        function(object, sel, value)
    }
}
