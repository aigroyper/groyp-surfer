import Foundation

/// The Site Map panel's network: robots.txt, sitemaps and (with Scan) the site's own pages.
///
/// The rules are the Chromium build's (`sitemap_ui.cc` there): only the site in the selected tab, at
/// most `maxRunning` requests at once (more are answered "busy" and the page tries again), at most
/// `maxBytes` per answer, and never any cookies or credentials. A crawl that was signed in could
/// follow a "Sign out" or "Delete" link; sitemaps and public pages don't need cookies, and the links
/// on the page in the tab already show what a signed-in person sees.
enum SiteMapNetwork {
    static let maxRunning = 12
    /// Sitemaps can be big: Google's limit is 50 MB uncompressed, most are far smaller.
    static let maxBytes = 20 * 1024 * 1024
    static let timeout: TimeInterval = 20

    // MARK: - The session hook

    /// **Every Site Map request goes through the session this returns**, given the window the panel
    /// is in. It is the one place to change how Site Map reaches the network for a kind of window:
    /// a Tor window should return a session whose configuration sends traffic through Tor's proxy
    /// (`connectionProxyDictionary` with the SOCKS host and port), so Site Map never leaks a request
    /// around Tor. Whatever it returns must stay cookie-less and credential-less, like `cookieless`.
    @MainActor
    static func urlSession(for store: TabStore?) -> URLSession {
        guard let store, store.isTor else { return cookieless }
        // A Tor window: through tor on that window's circuits. Like its web views, it fails
        // instead of going direct while tor isn't listening. Kept per window, and made again
        // if tor had to move to another port.
        let port = TorLauncher.shared.currentPort
        if let cached = torSessions.object(forKey: store), cached.port == port { return cached.session }
        torSessions.object(forKey: store)?.session.finishTasksAndInvalidate()
        let config = TorLauncher.shared.routeThroughTor(cookielessConfiguration(), like: store.dataStore)
        let entry = TorSession(port: port, session: URLSession(configuration: config))
        torSessions.setObject(entry, forKey: store)
        return entry.session
    }

    /// Tor windows' Site Map sessions. Held weakly by window, so a new window never inherits a
    /// closed one's circuits.
    @MainActor private static let torSessions = NSMapTable<TabStore, TorSession>.weakToStrongObjects()

    private final class TorSession {
        let port: Int
        let session: URLSession
        init(port: Int, session: URLSession) { self.port = port; self.session = session }
        deinit { session.finishTasksAndInvalidate() }
    }

    /// Ephemeral, and told explicitly to keep and send nothing: no cookies, no credentials, no cache.
    static let cookieless: URLSession = URLSession(configuration: cookielessConfiguration())

    /// The configuration `cookieless` uses. A proxied session (Tor) should start from this one.
    static func cookielessConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout * 3
        config.httpMaximumConnectionsPerHost = 6
        return config
    }

    /// Safari's user agent, as the tabs send it: some sites refuse CFNetwork's own.
    @MainActor static var userAgent: String { "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) "
        + WebViewFactory.applicationNameForUserAgent }

    // MARK: - Same site

    /// Whether `url` belongs to the site of `page` (the selected tab): an http(s) address whose host
    /// is the page's host or shares its registrable domain, so `cdn.example.com` serves sitemaps for
    /// `www.example.com`. Chrome asks its Public Suffix List; Groyp Surfer has none, so
    /// `registrableDomain` knows the common multi-part suffixes, and the hosting services where every
    /// subdomain is someone else's site.
    static func isSameSite(_ url: URL, as page: URL?) -> Bool {
        guard let page, isWeb(url), isWeb(page),
              let host = url.host()?.lowercased(), let pageHost = page.host()?.lowercased(),
              !host.isEmpty, !pageHost.isEmpty else { return false }
        if host == pageHost { return true }
        guard let a = registrableDomain(host), let b = registrableDomain(pageHost) else { return false }
        return a == b
    }

    static func isWeb(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased()
        return scheme == "http" || scheme == "https"
    }

    /// The part of `host` a person registers ("example.co.uk" for "www.shop.example.co.uk"). Nil for
    /// hosts that have none: IP addresses, single labels like "localhost", and bare suffixes.
    static func registrableDomain(_ host: String) -> String? {
        var host = host.lowercased()
        if host.hasSuffix(".") { host.removeLast() }
        if host.hasPrefix("[") || host.contains(":") { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard labels.count >= 2, !labels.contains(where: \.isEmpty) else { return nil }
        if labels.allSatisfy({ Int($0) != nil }) { return nil }
        // The longest known suffix wins, then one label more is the registrable domain.
        for take in stride(from: min(labels.count - 1, 3), through: 1, by: -1) {
            let suffix = labels.suffix(take).joined(separator: ".")
            if multiPartSuffixes.contains(suffix) || (take == 1) {
                guard labels.count > take else { return nil }
                return labels.suffix(take + 1).joined(separator: ".")
            }
        }
        return nil
    }

    /// Suffixes of more than one label under which people register names: country second levels, and
    /// hosting services whose subdomains belong to different people (Chrome's "private registries").
    static let multiPartSuffixes: Set<String> = [
        // Country second levels.
        "co.uk", "org.uk", "ac.uk", "gov.uk", "me.uk", "net.uk", "ltd.uk", "plc.uk", "sch.uk", "nhs.uk",
        "com.au", "net.au", "org.au", "edu.au", "gov.au", "asn.au", "id.au",
        "co.nz", "net.nz", "org.nz", "govt.nz", "ac.nz", "school.nz",
        "co.jp", "ne.jp", "or.jp", "ac.jp", "go.jp", "ad.jp", "ed.jp", "gr.jp", "lg.jp",
        "co.kr", "or.kr", "ne.kr", "go.kr", "ac.kr", "re.kr",
        "com.br", "net.br", "org.br", "gov.br", "edu.br",
        "com.cn", "net.cn", "org.cn", "gov.cn", "edu.cn", "ac.cn",
        "com.hk", "org.hk", "net.hk", "edu.hk", "gov.hk",
        "com.tw", "org.tw", "net.tw", "edu.tw", "gov.tw",
        "co.in", "net.in", "org.in", "firm.in", "gen.in", "ind.in", "ac.in", "edu.in", "gov.in",
        "co.za", "org.za", "net.za", "gov.za", "ac.za",
        "com.mx", "org.mx", "gob.mx", "edu.mx",
        "com.ar", "org.ar", "gob.ar", "com.co", "org.co", "gov.co", "com.pe", "com.ve", "com.ec", "com.uy",
        "com.sg", "org.sg", "edu.sg", "gov.sg", "com.my", "org.my", "gov.my",
        "co.id", "or.id", "ac.id", "go.id", "com.ph", "org.ph", "gov.ph", "co.th", "or.th", "ac.th", "go.th",
        "com.vn", "com.tr", "org.tr", "gov.tr", "edu.tr", "com.sa", "com.eg", "com.pk", "com.ng", "co.ke",
        "co.il", "org.il", "ac.il", "gov.il", "com.ua", "co.ua", "org.ua", "com.pl", "net.pl", "org.pl",
        "co.at", "or.at", "ac.at", "gv.at", "com.es", "org.es", "com.pt", "com.gr", "com.ru", "org.ru", "net.ru",
        // Hosting where every subdomain is a different person's site.
        "github.io", "gitlab.io", "netlify.app", "vercel.app", "pages.dev", "workers.dev", "web.app",
        "firebaseapp.com", "appspot.com", "herokuapp.com", "blogspot.com", "wordpress.com", "tumblr.com",
        "substack.com", "glitch.me", "neocities.org", "azurewebsites.net", "cloudfront.net", "fly.dev",
        "onrender.com", "s3.amazonaws.com", "translate.goog", "myshopify.com", "wixsite.com", "squarespace.com",
        "readthedocs.io", "surge.sh", "now.sh", "repl.co", "replit.app", "ngrok.io", "ngrok-free.app",
    ]

    // MARK: - Results

    /// What the page gets back for a `fetch`, as the Chromium build sends it: `ok`, `status`, `url` (after
    /// redirects), `type` (the MIME type), and `error`, `body` (text) or `gzip` (base64, for a `.gz`
    /// sitemap the page unpacks itself with DecompressionStream).
    struct Result: Equatable {
        var ok = false
        var status = 0
        var url = ""
        var type = ""
        var error: String?
        var body: String?
        var gzip: String?

        static func failure(_ error: String) -> Result { Result(ok: false, error: error) }

        /// For the page, through `callAsyncJavaScript` (plain dictionary values only).
        var message: [String: Any] {
            var out: [String: Any] = ["ok": ok, "status": status, "url": url, "type": type]
            if let error { out["error"] = error }
            if let body { out["body"] = body }
            if let gzip { out["gzip"] = gzip }
            return out
        }
    }

    /// Error strings the page knows: "busy" makes it wait and try again.
    enum Refusal {
        static let notTheSite = "not the site in the tab"
        static let busy = "busy"
        static let tooBig = "too big"
    }

    /// The answer for a finished download. A body starting with gzip's magic bytes stays packed for
    /// the page: a `.xml.gz` sitemap is served as a file, not with `Content-Encoding` (which
    /// URLSession would have unpacked already).
    static func result(data: Data, response: URLResponse?, requested: URL) -> Result {
        let http = response as? HTTPURLResponse
        var result = Result(ok: true, status: http?.statusCode ?? 0,
                            url: (response?.url ?? requested).absoluteString,
                            type: response?.mimeType ?? "")
        if isGzip(data) {
            result.gzip = data.base64EncodedString()
        } else {
            result.body = text(data, encodingName: response?.textEncodingName)
        }
        return result
    }

    static func isGzip(_ data: Data) -> Bool {
        data.count >= 2 && data[data.startIndex] == 0x1f && data[data.startIndex + 1] == 0x8b
    }

    /// The body as text: the charset the server named, else UTF-8, else Latin-1 (which never fails).
    static func text(_ data: Data, encodingName: String?) -> String {
        if let name = encodingName {
            let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            if cf != kCFStringEncodingInvalidId {
                let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
                if let text = String(data: data, encoding: encoding) { return text }
            }
        }
        if let text = String(data: data, encoding: .utf8) { return text }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    /// A short name for a failed request, like Chrome's net error names.
    static func errorName(_ error: Error) -> String {
        guard let error = error as? URLError else { return "failed" }
        switch error.code {
        case .timedOut: return "timed out"
        case .cannotFindHost, .dnsLookupFailed: return "name not resolved"
        case .cannotConnectToHost: return "connection refused"
        case .networkConnectionLost: return "connection lost"
        case .notConnectedToInternet: return "offline"
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected:
            return "certificate error"
        case .httpTooManyRedirects, .redirectToNonExistentLocation: return "too many redirects"
        case .cancelled: return "cancelled"
        case .dataLengthExceedsMaximum: return Refusal.tooBig
        default: return "failed"
        }
    }
}

/// Runs one panel's fetches under `SiteMapNetwork`'s rules. One per Site Map panel (per window).
@MainActor
final class SiteMapFetcher {
    /// Picks the session for each request; see `SiteMapNetwork.urlSession(for:)`.
    private let session: () -> URLSession
    private let maxRunning: Int
    private let maxBytes: Int
    private var tasks: [Int: URLSessionDataTask] = [:]
    private var nextKey = 0

    /// Requests on the wire now.
    var running: Int { tasks.count }

    init(maxRunning: Int = SiteMapNetwork.maxRunning, maxBytes: Int = SiteMapNetwork.maxBytes,
         session: @escaping () -> URLSession) {
        self.maxRunning = maxRunning
        self.maxBytes = maxBytes
        self.session = session
    }

    /// GETs `address` if it is on the site of `page` (the selected tab's address) and a slot is free.
    /// Refusals answer at once, without touching the network.
    func fetch(_ address: String, page: URL?) async -> SiteMapNetwork.Result {
        guard let url = URL(string: address), SiteMapNetwork.isSameSite(url, as: page) else {
            return .failure(SiteMapNetwork.Refusal.notTheSite)
        }
        guard tasks.count < maxRunning else { return .failure(SiteMapNetwork.Refusal.busy) }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: SiteMapNetwork.timeout)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,text/xml;q=0.9,text/plain;q=0.8,*/*;q=0.5",
                         forHTTPHeaderField: "Accept")
        request.setValue(SiteMapNetwork.userAgent, forHTTPHeaderField: "User-Agent")

        let key = nextKey
        nextKey += 1
        let download = SiteMapDownload(limit: maxBytes)
        let task = session().dataTask(with: request)
        task.delegate = download
        tasks[key] = task
        let outcome = await withCheckedContinuation { (done: CheckedContinuation<SiteMapDownload.Outcome, Never>) in
            download.finish = { done.resume(returning: $0) }
            task.resume()
        }
        tasks[key] = nil
        switch outcome {
        case .tooBig:
            return .failure(SiteMapNetwork.Refusal.tooBig)
        case .failed(let error):
            return .failure(SiteMapNetwork.errorName(error))
        case .done(let data, let response):
            return SiteMapNetwork.result(data: data, response: response, requested: url)
        }
    }

    /// Stops every request (the panel's page went away).
    func cancelAll() {
        for task in tasks.values { task.cancel() }
    }
}

/// Collects one response, giving up as soon as it passes the size cap so a huge file is never held.
/// Credentials are never offered: a server asking for a password gets its 401 back.
private final class SiteMapDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Outcome {
        case done(Data, URLResponse?)
        case failed(Error)
        case tooBig
    }

    private let limit: Int
    private let lock = NSLock()
    private var data = Data()
    private var response: URLResponse?
    private var overLimit = false
    var finish: ((Outcome) -> Void)?

    init(limit: Int) { self.limit = limit }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.lock()
        self.response = response
        let tooBig = response.expectedContentLength > Int64(limit)
        if tooBig { overLimit = true }
        lock.unlock()
        completionHandler(tooBig ? .cancel : .allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        lock.lock()
        data.append(chunk)
        let tooBig = data.count > limit
        if tooBig {
            overLimit = true
            data = Data()
        }
        lock.unlock()
        if tooBig { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        // Server trust is checked as usual; a request for a password or client certificate is refused.
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
        } else {
            completionHandler(.rejectProtectionSpace, nil)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let outcome: Outcome
        if overLimit {
            outcome = .tooBig
        } else if let error {
            outcome = .failed(error)
        } else {
            outcome = .done(data, response ?? task.response)
        }
        let finish = self.finish
        self.finish = nil
        lock.unlock()
        finish?(outcome)
    }
}
