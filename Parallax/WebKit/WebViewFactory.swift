import WebKit

/// Creates WKWebView configurations with stock WebKit security behavior.
///
/// Deliberately *not* done here: no custom user agent (WebKit's own UA is used, with an
/// honest app-name suffix), no certificate handling, no disabled fraud warnings. Page scripts
/// are installed by `PasswordBridge`: the password manager's (isolated world, when that
/// feature is on) and the YouTube and Prime Video ad blockers (page world, those sites only).
@MainActor
enum WebViewFactory {
    static let applicationName = "Parallax/0.1"

    static func makeConfiguration(contentController: WKUserContentController? = nil) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        if let contentController { config.userContentController = contentController }
        // Persistent cookies, local storage and logins, shared by every tab.
        config.websiteDataStore = .default()
        config.applicationNameForUserAgent = applicationName
        config.preferences.isFraudulentWebsiteWarningEnabled = true
        // Popups only from user gestures (WebKit default, stated explicitly).
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        if #available(macOS 15.0, *) {
            config.upgradeKnownHostsToHTTPS = true
        }
        config.allowsAirPlayForMediaPlayback = true
        return config
    }

    /// Builds a web view from `configuration`. When WebKit hands us a configuration in
    /// `createWebViewWith`, it must be used as-is so `window.opener` keeps working.
    static func makeWebView(configuration: WKWebViewConfiguration?) -> WKWebView {
        let wv = WKWebView(frame: .zero, configuration: configuration ?? makeConfiguration())
        wv.allowsBackForwardNavigationGestures = true
        wv.allowsMagnification = true
        wv.allowsLinkPreview = true
        #if DEBUG
        if #available(macOS 13.3, *) { wv.isInspectable = true }
        #endif
        return wv
    }
}
