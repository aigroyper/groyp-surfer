import Foundation

/// Decides what to do with a navigation a *web page* initiates (links, redirects, window.open).
/// Address-bar input goes through `InputClassifier` first; this is the second gate.
enum NavigationPolicy {
    enum Decision: Equatable {
        /// Load inside the web view.
        case allow
        /// Hand off to another app, but only after the user approves.
        case askToOpenExternally(URL)
        /// Refuse silently.
        case block
    }

    /// Schemes WebKit handles in-page. `data:`/`blob:` here are page-created resources
    /// (WebKit itself blocks top-level data: navigations); they're never typed by the user.
    static let inWebViewSchemes: Set<String> = ["http", "https", "about", "data", "blob", "javascript"]

    /// Schemes that must never be opened, either in-page or externally.
    static let blockedSchemes: Set<String> = ["file", "filesystem", "vbscript", "x-apple-data-detectors"]

    static func decide(for url: URL) -> Decision {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { return .block }
        if inWebViewSchemes.contains(scheme) { return .allow }
        if blockedSchemes.contains(scheme) { return .block }
        return .askToOpenExternally(url)
    }
}
