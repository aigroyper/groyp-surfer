import Foundation
import WebKit

/// A navigation failure, translated into something a person can act on.
struct PageLoadError: Equatable {
    var title: String
    var message: String
    var symbol: String
    var failingURL: URL?
    var code: Int
    var isSecurityError: Bool
    /// Whether a plain retry might help (false for certificate problems).
    var canRetry: Bool

    /// Errors that aren't really failures and shouldn't replace the page.
    static func isIgnorable(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return true }
        // "Frame load interrupted": a navigation turned into a download or was cancelled by policy.
        if ns.domain == "WebKitErrorDomain" && (ns.code == 102 || ns.code == 204) { return true }
        return false
    }

    init(title: String, message: String, symbol: String, failingURL: URL?, code: Int,
         isSecurityError: Bool = false, canRetry: Bool = true) {
        self.title = title; self.message = message; self.symbol = symbol
        self.failingURL = failingURL; self.code = code
        self.isSecurityError = isSecurityError; self.canRetry = canRetry
    }

    init(error: Error, url: URL?) {
        let ns = error as NSError
        let failing = (ns.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? url
        let host = failing?.host() ?? "the site"
        self.failingURL = failing
        self.code = ns.code
        self.isSecurityError = false
        self.canRetry = true

        if ns.domain == "WebKitErrorDomain" && ns.code == 103 {
            title = "This port is blocked"
            message = "WebKit refuses to connect to \(failing?.port.map { "port \($0)" } ?? "this port") because it's reserved for non-web services. This is a standard browser safety restriction."
            symbol = "nosign"
            isSecurityError = true
            canRetry = false
            return
        }
        guard ns.domain == NSURLErrorDomain else {
            title = "This page couldn’t be loaded"
            message = ns.localizedDescription
            symbol = "exclamationmark.triangle"
            return
        }

        switch ns.code {
        case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorDataNotAllowed:
            title = "You’re offline"
            message = "Check your Wi-Fi or network connection, then try again."
            symbol = "wifi.slash"
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            title = "Can’t find \(host)"
            message = "The server’s address couldn’t be found. Check the spelling, or the site may be down."
            symbol = "questionmark.circle"
        case NSURLErrorCannotConnectToHost:
            title = "Can’t connect to \(host)"
            message = "The server refused the connection. If this is a local server, make sure it’s running."
            symbol = "bolt.horizontal.circle"
        case NSURLErrorTimedOut:
            title = "\(host) took too long to respond"
            message = "The server may be busy or unreachable."
            symbol = "clock.badge.exclamationmark"
        case NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasBadDate,
             NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid,
             NSURLErrorClientCertificateRejected, NSURLErrorClientCertificateRequired,
             NSURLErrorSecureConnectionFailed:
            title = "This connection isn’t private"
            message = "\(host)’s identity couldn’t be verified, so Parallax stopped loading the page. Someone could be impersonating the site. Parallax doesn’t offer a way to bypass certificate errors."
            symbol = "lock.trianglebadge.exclamationmark"
            isSecurityError = true
            canRetry = false
        case NSURLErrorAppTransportSecurityRequiresSecureConnection:
            title = "Insecure connection blocked"
            message = "This page requires a secure connection."
            symbol = "lock.slash"
            isSecurityError = true
        case NSURLErrorBadURL, NSURLErrorUnsupportedURL:
            title = "That address isn’t valid"
            message = ns.localizedDescription
            symbol = "link.badge.plus"
            canRetry = false
        case NSURLErrorHTTPTooManyRedirects:
            title = "Too many redirects"
            message = "\(host) redirected too many times. Clearing the site’s cookies may help."
            symbol = "arrow.triangle.2.circlepath"
        default:
            title = "This page couldn’t be loaded"
            message = ns.localizedDescription
            symbol = "exclamationmark.triangle"
        }
    }

    static func webContentCrashed(url: URL?) -> PageLoadError {
        PageLoadError(title: "This page stopped working", message: "The web content process ended unexpectedly. Reload to try again.",
                      symbol: "exclamationmark.octagon", failingURL: url, code: -1)
    }
}
