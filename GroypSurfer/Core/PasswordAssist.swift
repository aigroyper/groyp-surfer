import Foundation

/// Small page rules shared by address autofill and the password manager. No AppKit or WebKit here,
/// so it's unit-testable.
enum PasswordAssist {
    /// How long a password copied from Settings stays on the clipboard before it is cleared
    /// (only if the clipboard still holds that same item).
    static let clipboardClearDelay: TimeInterval = 30

    /// What to search for in the Passwords app: the host, lowercased, without a leading `www.`.
    /// Returns nil for anything that isn't an http(s) page.
    static func searchTerm(for url: URL?) -> String? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("www."), host.count > 4 { host.removeFirst(4) }
        return host
    }

    enum FillRefusal: Error, Equatable {
        case notAWebPage
        case insecurePage

        var message: String {
            switch self {
            case .notAWebPage: return "There’s no web page to fill."
            case .insecurePage: return "Not filled: this page uses plain HTTP."
            }
        }
    }

    /// Whether a page may receive a credential: HTTPS, or plain HTTP only for this machine
    /// (localhost, 127.0.0.1, ::1) where nothing crosses the network.
    static func pageAllowsFill(_ url: URL?) -> FillRefusal? {
        guard let url, let scheme = url.scheme?.lowercased(), let host = url.host()?.lowercased() else {
            return .notAWebPage
        }
        switch scheme {
        case "https": return nil
        case "http":
            let local = host == "localhost" || host.hasSuffix(".localhost") || host == "127.0.0.1"
                || host == "::1" || host == "[::1]"
            return local ? nil : .insecurePage
        default: return .notAWebPage
        }
    }
}
