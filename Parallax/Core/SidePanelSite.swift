import Foundation

/// The website the side panel shows, and the rules that keep it in the panel. Pure, so it is tested
/// without a web view.
enum SidePanelSite {
    static let defaultURL = URL(string: "https://grok.com/")!

    /// A typed address as the panel's website: "chatgpt.com", "https://chat.openai.com/", or
    /// "http://localhost:3000". Nil unless it is http or https with a host.
    static func url(from typed: String) -> URL? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        if !text.contains("://") {
            // Only a bare address gets https:// in front. "javascript:x" or "mailto:x" are refused,
            // while "example.com:8080" and "localhost:3000" are a host and a port.
            if let colon = text.firstIndex(of: ":") {
                let before = text[..<colon].lowercased()
                let port = text[text.index(after: colon)...].prefix { $0.isNumber }
                guard !port.isEmpty, before.contains(".") || before == "localhost" else { return nil }
            }
            text = "https://" + text
        }
        guard var parts = URLComponents(string: text),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = parts.host, !host.isEmpty,
              host.allSatisfy({ $0.isLetter || $0.isNumber || ".-:[]".contains($0) }),
              host.contains(".") || host.lowercased() == "localhost" || host.hasPrefix("[") else { return nil }
        parts.scheme = scheme
        parts.host = host.lowercased()
        if parts.path.isEmpty { parts.path = "/" }
        return parts.url
    }

    /// What the toolbar button says: the site's registrable domain (`RegistrableDomain`), nothing else.
    /// `https://grok.com/c/abc?x=1` → "grok.com", `https://news.bbc.co.uk` → "bbc.co.uk".
    static func label(for url: URL) -> String {
        RegistrableDomain.site(of: url) ?? url.absoluteString
    }

    /// True when `url` is on the panel's site: the same registrable domain, or the same host for an
    /// address without one (an IP address or localhost, where the port must match too).
    static func isOnSite(_ url: URL?, site: URL) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(percentEncoded: false)?.lowercased(),
              let siteHost = site.host(percentEncoded: false)?.lowercased() else { return false }
        let domain = RegistrableDomain.site(of: siteHost)
        if !siteHost.contains(".") || RegistrableDomain.isIPAddress(domain) {
            return RegistrableDomain.site(of: host) == domain && url.port == site.port
        }
        return host == domain || host.hasSuffix("." + domain)
    }

    /// A short name for the site, from its domain: "Grok" for grok.com, "Openai" for openai.com.
    static func shortName(for url: URL) -> String {
        let domain = label(for: url)
        guard let first = domain.split(separator: ".").first, !RegistrableDomain.isIPAddress(domain) else { return domain }
        return first.prefix(1).uppercased() + first.dropFirst()
    }

    // MARK: Sign-in pages

    /// Sign-in hosts whose names don't say so (most do: `accounts.`, `login.`, `auth.`).
    static let signInHosts: Set<String> = ["appleid.apple.com", "idmsa.apple.com"]

    private static let signInLabels: Set<String> = ["accounts", "account", "auth", "login", "signin", "sso", "id", "identity", "oauth"]
    private static let signInPathParts = ["/oauth", "/authorize", "/login", "/signin", "/sign-in", "/sso", "/auth/", "/i/flow/login", "/dialog/oauth"]

    /// A sign-in page or OAuth step: a known provider's sign-in page, a host such as `accounts.` or
    /// `auth.` of any site, or a path such as `/oauth/authorize` or `/login`.
    static func isSignIn(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https",
              let host = url.host(percentEncoded: false)?.lowercased() else { return false }
        let path = url.path.lowercased()
        let looksLikeSignIn = signInPathParts.contains { path.contains($0) }
        if let first = host.split(separator: ".").first, signInLabels.contains(String(first)), host.contains(".") {
            return true
        }
        return signInHosts.contains(host) || looksLikeSignIn
    }

    // MARK: Navigation

    enum Placement: Equatable {
        /// Load it in the panel.
        case panel
        /// Open it in a normal tab instead.
        case tab
    }

    /// Where a link the person clicked in the panel opens. The site and sign-in pages stay; any other
    /// site opens in a tab. Redirects, form posts and script navigations are not link clicks and
    /// stay in the panel, so a sign-in flow that bounces through other hosts finishes.
    static func placement(forLinkTo url: URL, site: URL) -> Placement {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return .panel }
        if isOnSite(url, site: site) || isSignIn(url) { return .panel }
        return .tab
    }

    /// A new window the panel's page asked for: a sign-in popup gets a small window of its own (so
    /// `window.opener` keeps working and the sign-in can finish), anything else opens in a tab.
    /// A blank popup sized by the page is a sign-in window that loads its address afterwards.
    static func placement(forPopupTo url: URL?, sized: Bool) -> PopupPlacement {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return sized ? .window : .refuse
        }
        return isSignIn(url) ? .window : .tab
    }

    enum PopupPlacement: Equatable {
        case window, tab, refuse
    }
}
