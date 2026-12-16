import Foundation
import WebKit

/// A navigation failure, translated into something a person can act on.
struct PageLoadError: Equatable {
    var title: String
    var message: String
    var symbol: Lucide
    var failingURL: URL?
    var code: Int
    var isSecurityError: Bool
    /// Whether a plain retry might help (false for certificate problems).
    var canRetry: Bool
    /// Set when Groyp Surfer stopped the page itself because its site is on a phishing or malware
    /// list. The error page then offers Go Back and Visit Anyway instead of Try Again.
    var danger: SiteDanger?

    /// Errors that aren't really failures and shouldn't replace the page.
    static func isIgnorable(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return true }
        // "Frame load interrupted": a navigation turned into a download or was cancelled by policy.
        if ns.domain == "WebKitErrorDomain" && (ns.code == 102 || ns.code == 204) { return true }
        return false
    }

    init(title: String, message: String, symbol: Lucide, failingURL: URL?, code: Int,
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
            symbol = .ban
            isSecurityError = true
            canRetry = false
            return
        }
        guard ns.domain == NSURLErrorDomain else {
            title = "This page couldn’t be loaded"
            message = ns.localizedDescription
            symbol = .triangleAlert
            return
        }

        switch ns.code {
        case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorDataNotAllowed:
            title = "You’re offline"
            message = "Check your Wi-Fi or network connection, then try again."
            symbol = .wifiOff
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            title = "Can’t find \(host)"
            message = "The server’s address couldn’t be found. Check the spelling, or the site may be down."
            symbol = .circleHelp
        case NSURLErrorCannotConnectToHost:
            title = "Can’t connect to \(host)"
            message = "The server refused the connection. If this is a local server, make sure it’s running."
            symbol = .unplug
        case NSURLErrorTimedOut:
            title = "\(host) took too long to respond"
            message = "The server may be busy or unreachable."
            symbol = .clockAlert
        case NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasBadDate,
             NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid,
             NSURLErrorClientCertificateRejected, NSURLErrorClientCertificateRequired,
             NSURLErrorSecureConnectionFailed:
            title = "This connection isn’t private"
            message = "\(host)’s identity couldn’t be verified, so Groyp Surfer stopped loading the page. Someone could be impersonating the site. Groyp Surfer doesn’t offer a way to bypass certificate errors."
            symbol = .shieldAlert
            isSecurityError = true
            canRetry = false
        case NSURLErrorAppTransportSecurityRequiresSecureConnection:
            title = "Insecure connection blocked"
            message = "This page requires a secure connection."
            symbol = .shieldOff
            isSecurityError = true
        case NSURLErrorBadURL, NSURLErrorUnsupportedURL:
            title = "That address isn’t valid"
            message = ns.localizedDescription
            symbol = .linkPlus
            canRetry = false
        case NSURLErrorHTTPTooManyRedirects:
            title = "Too many redirects"
            message = "\(host) redirected too many times. Clearing the site’s cookies may help."
            symbol = .refreshCw
        default:
            title = "This page couldn’t be loaded"
            message = ns.localizedDescription
            symbol = .triangleAlert
        }
    }

    /// Settings ▸ Security ▸ Block dangerous sites stopped `url` before it loaded.
    static func dangerousSite(_ danger: SiteDanger, url: URL) -> PageLoadError {
        let host = url.host() ?? "This site"
        let title: String
        let message: String
        switch danger {
        case .phishing:
            title = "This site may try to steal your information"
            message = "\(host) is on a public list of phishing sites: pages that pretend to be another site to get your passwords, card numbers or other details. The list comes from OpenPhish, IPThreat and PhishTank. Groyp Surfer checked the address on this Mac; it wasn’t sent anywhere."
        case .malware:
            title = "This site may harm your Mac"
            message = "\(host) is on a public list of sites that spread malware: software that can steal your information or damage your Mac. The list comes from abuse.ch’s URLhaus. Groyp Surfer checked the address on this Mac; it wasn’t sent anywhere."
        }
        var error = PageLoadError(title: title, message: message, symbol: .shieldAlert, failingURL: url,
                                  code: NSURLErrorCancelled, isSecurityError: true, canRetry: false)
        error.danger = danger
        return error
    }

    static func webContentCrashed(url: URL?) -> PageLoadError {
        PageLoadError(title: "This page stopped working", message: "The web content process ended unexpectedly. Reload to try again.",
                      symbol: .octagonAlert, failingURL: url, code: -1)
    }
}
