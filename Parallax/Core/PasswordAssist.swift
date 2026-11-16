import Foundation

/// Pure rules for the Passwords helpers. No AppKit or WebKit here, so it's unit-testable.
///
/// Parallax can't read Apple Passwords (it lives in a keychain group only Apple's apps can
/// read), so the helpers are: open the Passwords app with the site's domain ready to search,
/// and fill a field on the page from the clipboard, then clear the clipboard.
enum PasswordAssist {
    /// How long a filled password stays on the clipboard before Parallax clears it
    /// (only if the clipboard still holds that same item).
    static let clipboardClearDelay: TimeInterval = 15

    /// Longest clipboard text we'll treat as a credential.
    static let maxCredentialLength = 512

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
        case emptyClipboard
        case notACredential

        var message: String {
            switch self {
            case .notAWebPage: return "There’s no web page to fill."
            case .insecurePage: return "Not filled: this page uses plain HTTP, so the password wouldn’t be protected."
            case .emptyClipboard: return "The clipboard is empty. Copy a username or password in the Passwords app first."
            case .notACredential: return "The clipboard doesn’t look like a username or password (it has line breaks or is too long)."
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

    /// Validates clipboard text as a single-line credential. Returns the value to fill
    /// (outer whitespace/newlines trimmed: copying often adds a trailing newline) or a refusal.
    static func credential(fromClipboard text: String?) -> Result<String, FillRefusal> {
        let value = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return .failure(.emptyClipboard) }
        if value.count > maxCredentialLength || value.contains(where: \.isNewline) {
            return .failure(.notACredential)
        }
        return .success(value)
    }

    /// What the in-page fill script reports back.
    enum FillOutcome: String {
        case password   // filled a password field
        case text       // filled the focused username/email/text field
        case textThenPassword // filled a username and moved focus to the empty password field
        case none       // no suitable field on the page
    }
}
