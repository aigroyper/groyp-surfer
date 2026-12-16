import AppKit
import WebKit
import XCTest
@testable import GroypSurfer

/// The Site Map panel: its fetch rules (SiteMapFetch.swift) and its page (SiteMap/Web).
@MainActor
final class SiteMapTests: XCTestCase {
    /// A gzip'd urlset: /docs/intro, /docs/guide/start (lastmod), www.example.com/blog/ and an off-site URL.
    static let gzipSitemap = Data(base64Encoded: "H4sIAAAAAAAC/4WQMW7DMAxFr2Jot6h4KNJCVraeIDmAIxO2AEk0RKbO8Ws7HtIh6cjP/z74aU/3FKsfLBwot+qgjaowe+pDHlp1OX/XR3Vy9lYio1SLN3OrRpHpC2CeZ81BMHUTayoDsB+XgWEXwehPtbHORvJuxXjh8N6lKaL2lKAnzxCyFLKweixs9v+Z4RZ6BJauyE7GjiVR7xrTfNTmUJtmWezaq9i1wnP0NdIA7y8hGbFsdTNN+McLjze5X4UyX81VAQAA")!

    override func tearDown() async throws {
        SiteMapStubProtocol.reset()
    }

    // MARK: Same site

    func testSameSiteIsTheTabsRegistrableDomain() {
        let page = URL(string: "https://www.example.com/docs/a")!
        let same = ["https://www.example.com/robots.txt", "https://example.com/sitemap.xml",
                    "http://cdn.example.com/sitemaps/1.xml.gz", "https://WWW.EXAMPLE.COM/x"]
        for address in same {
            XCTAssertTrue(SiteMapNetwork.isSameSite(URL(string: address)!, as: page), address)
        }
        let other = ["https://example.org/", "https://notexample.com/", "https://example.com.evil.net/",
                     "ftp://example.com/x", "file:///etc/passwd", "javascript:alert(1)"]
        for address in other {
            XCTAssertFalse(SiteMapNetwork.isSameSite(URL(string: address)!, as: page), address)
        }
        XCTAssertFalse(SiteMapNetwork.isSameSite(URL(string: "https://example.com/")!, as: nil))
        XCTAssertFalse(SiteMapNetwork.isSameSite(URL(string: "https://example.com/")!,
                                                 as: URL(string: "groyp://settings")!))
    }

    func testRegistrableDomains() {
        XCTAssertEqual(SiteMapNetwork.registrableDomain("www.example.com"), "example.com")
        XCTAssertEqual(SiteMapNetwork.registrableDomain("a.b.shop.example.co.uk"), "example.co.uk")
        XCTAssertEqual(SiteMapNetwork.registrableDomain("alice.github.io"), "alice.github.io")
        XCTAssertEqual(SiteMapNetwork.registrableDomain("bucket.s3.amazonaws.com"), "bucket.s3.amazonaws.com")
        XCTAssertNil(SiteMapNetwork.registrableDomain("localhost"))
        XCTAssertNil(SiteMapNetwork.registrableDomain("192.168.1.10"))
        XCTAssertNil(SiteMapNetwork.registrableDomain("::1"))
        // Someone else's site on the same hosting service is another site.
        XCTAssertFalse(SiteMapNetwork.isSameSite(URL(string: "https://bob.github.io/")!,
                                                 as: URL(string: "https://alice.github.io/")!))
        XCTAssertFalse(SiteMapNetwork.isSameSite(URL(string: "https://other.co.uk/")!,
                                                 as: URL(string: "https://example.co.uk/")!))
        // An address without a registrable domain only matches itself.
        XCTAssertTrue(SiteMapNetwork.isSameSite(URL(string: "http://localhost:8080/sitemap.xml")!,
                                                as: URL(string: "http://localhost:3000/")!))
        XCTAssertFalse(SiteMapNetwork.isSameSite(URL(string: "http://10.0.0.2/")!,
                                                 as: URL(string: "http://10.0.0.1/")!))
    }

    // MARK: Fetching

    private func makeFetcher(maxRunning: Int = SiteMapNetwork.maxRunning,
                             maxBytes: Int = SiteMapNetwork.maxBytes) -> SiteMapFetcher {
        let config = SiteMapNetwork.cookielessConfiguration()
        config.protocolClasses = [SiteMapStubProtocol.self]
        let session = URLSession(configuration: config)
        return SiteMapFetcher(maxRunning: maxRunning, maxBytes: maxBytes) { session }
    }

    private let page = URL(string: "https://www.example.com/docs/a")!

    func testOtherSitesAreRefusedWithoutARequest() async {
        let fetcher = makeFetcher()
        SiteMapStubProtocol.respond { _ in (200, ["Content-Type": "text/plain"], Data("hi".utf8)) }
        for address in ["https://example.org/robots.txt", "not a url", "file:///etc/hosts"] {
            let result = await fetcher.fetch(address, page: page)
            XCTAssertEqual(result, .failure("not the site in the tab"), address)
        }
        let noPage = await fetcher.fetch("https://example.com/robots.txt", page: nil)
        XCTAssertEqual(noPage.error, "not the site in the tab")
        XCTAssertEqual(SiteMapStubProtocol.requests.count, 0)
    }

    func testFetchAnswersLikeChromiumBuild() async {
        let fetcher = makeFetcher()
        SiteMapStubProtocol.respond { request in
            (request.url!.path == "/missing" ? 404 : 200,
             ["Content-Type": "text/plain; charset=utf-8"], Data("Sitemap: https://example.com/s.xml\n".utf8))
        }
        let ok = await fetcher.fetch("https://example.com/robots.txt", page: page)
        XCTAssertTrue(ok.ok)
        XCTAssertEqual(ok.status, 200)
        XCTAssertEqual(ok.url, "https://example.com/robots.txt")
        XCTAssertEqual(ok.type, "text/plain")
        XCTAssertEqual(ok.body, "Sitemap: https://example.com/s.xml\n")
        XCTAssertNil(ok.gzip)
        XCTAssertEqual(ok.message["status"] as? Int, 200)
        // HTTP errors are answers, not failures: the page shows the code.
        let missing = await fetcher.fetch("https://example.com/missing", page: page)
        XCTAssertTrue(missing.ok)
        XCTAssertEqual(missing.status, 404)
    }

    func testNoCookiesOrCredentialsAreSent() async throws {
        let config = SiteMapNetwork.cookielessConfiguration()
        XCTAssertNil(config.httpCookieStorage)
        XCTAssertNil(config.urlCredentialStorage)
        XCTAssertFalse(config.httpShouldSetCookies)
        XCTAssertEqual(config.httpCookieAcceptPolicy, .never)
        XCTAssertNil(config.urlCache)

        let cookie = try XCTUnwrap(HTTPCookie(properties: [
            .domain: ".example.com", .path: "/", .name: "session", .value: "secret", .secure: "TRUE",
        ]))
        HTTPCookieStorage.shared.setCookie(cookie)
        defer { HTTPCookieStorage.shared.deleteCookie(cookie) }
        let fetcher = makeFetcher()
        SiteMapStubProtocol.respond { _ in (200, ["Content-Type": "text/html", "Set-Cookie": "tracker=1; Path=/"], Data()) }
        _ = await fetcher.fetch("https://example.com/", page: page)
        _ = await fetcher.fetch("https://example.com/again", page: page)
        XCTAssertEqual(SiteMapStubProtocol.requests.count, 2)
        for request in SiteMapStubProtocol.requests {
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertEqual(request.httpMethod, "GET")
        }
    }

    func testAtMostTwelveFetchesRunAtOnce() async throws {
        XCTAssertEqual(SiteMapNetwork.maxRunning, 12)
        let fetcher = makeFetcher()
        SiteMapStubProtocol.hold = true
        SiteMapStubProtocol.respond { _ in (200, ["Content-Type": "text/plain"], Data("x".utf8)) }
        var held: [Task<SiteMapNetwork.Result, Never>] = []
        for i in 0..<12 {
            held.append(Task { await fetcher.fetch("https://example.com/p\(i)", page: self.page) })
        }
        for _ in 0..<200 where fetcher.running < 12 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(fetcher.running, 12)
        let busy = await fetcher.fetch("https://example.com/one-more", page: page)
        XCTAssertEqual(busy, .failure("busy"))

        SiteMapStubProtocol.releaseHeld()
        for task in held {
            let result = await task.value
            XCTAssertTrue(result.ok)
        }
        XCTAssertEqual(fetcher.running, 0)
        let after = await fetcher.fetch("https://example.com/one-more", page: page)
        XCTAssertTrue(after.ok)
    }

    func testAnswersOverTheSizeCapAreDropped() async {
        XCTAssertEqual(SiteMapNetwork.maxBytes, 20 * 1024 * 1024)
        let fetcher = makeFetcher(maxBytes: 1000)
        // Announced too big, and too big without saying so.
        SiteMapStubProtocol.respond { request in
            let headers = request.url!.path == "/announced"
                ? ["Content-Type": "text/xml", "Content-Length": "5000"] : ["Content-Type": "text/xml"]
            return (200, headers, Data(repeating: 0x41, count: 5000))
        }
        let announced = await fetcher.fetch("https://example.com/announced", page: page)
        XCTAssertEqual(announced, .failure("too big"))
        let streamed = await fetcher.fetch("https://example.com/streamed", page: page)
        XCTAssertEqual(streamed, .failure("too big"))
        SiteMapStubProtocol.respond { _ in (200, ["Content-Type": "text/xml"], Data(repeating: 0x41, count: 1000)) }
        let fits = await fetcher.fetch("https://example.com/fits", page: page)
        XCTAssertTrue(fits.ok)
        XCTAssertEqual(fits.body?.count, 1000)
    }

    func testGzipSitemapsArePassedPackedForThePage() async throws {
        let fetcher = makeFetcher()
        let packed = Self.gzipSitemap
        SiteMapStubProtocol.respond { _ in (200, ["Content-Type": "application/x-gzip"], packed) }
        let result = await fetcher.fetch("https://example.com/sitemap.xml.gz", page: page)
        XCTAssertTrue(result.ok)
        XCTAssertNil(result.body)
        XCTAssertEqual(result.gzip, packed.base64EncodedString())
        XCTAssertTrue(SiteMapNetwork.isGzip(packed))
        XCTAssertFalse(SiteMapNetwork.isGzip(Data("<?xml".utf8)))
        XCTAssertFalse(SiteMapNetwork.isGzip(Data([0x1f])))
    }

    func testBodiesAreDecodedByCharset() {
        let latin = "café".data(using: .isoLatin1)!
        XCTAssertEqual(SiteMapNetwork.text(latin, encodingName: "iso-8859-1"), "café")
        XCTAssertEqual(SiteMapNetwork.text(Data("café".utf8), encodingName: nil), "café")
        // Not UTF-8 and no charset: Latin-1 rather than nothing.
        XCTAssertEqual(SiteMapNetwork.text(latin, encodingName: nil), "café")
    }

    // MARK: The page

    /// Loads SiteMap.html as the panel does, plays Groyp Surfer's side of the messages with a fake tab
    /// and fake fetch answers (robots.txt pointing at a .xml.gz sitemap), and checks the tree.
    func testPageRendersTheTreeFromFakeAnswers() async throws {
        let recorder = SiteMapMessageRecorder()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(SiteMapSchemeHandler(), forURLScheme: SiteMapController.scheme)
        let content = WKUserContentController()
        content.add(recorder, contentWorld: .page, name: SiteMapController.handlerName)
        content.addUserScript(WKUserScript(source: """
            window.__errors = [];
            window.addEventListener('error', (e) => window.__errors.push(String(e.message)));
            window.addEventListener('unhandledrejection', (e) => window.__errors.push('rejection: ' + String(e.reason)));
            """, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        config.userContentController = content
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 380, height: 700), configuration: config)
        let window = NSWindow(contentRect: webView.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = webView
        webView.load(URLRequest(url: SiteMapController.pageURL))

        _ = try await recorder.next("ready")
        let empty = try await webView.evaluateJavaScript("document.getElementById('empty').textContent") as? String
        XCTAssertEqual(empty, "Open a website to see its pages.")
        // Icons are the page's own inline Lucide SVGs.
        let icons = try await webView.evaluateJavaScript("document.querySelectorAll('#header svg path').length") as? Int
        XCTAssertGreaterThan(icons ?? 0, 3)

        // Theme variables reach the stylesheet.
        _ = try await webView.callAsyncJavaScript("pxSiteMapTheme(v, '', 'dark')", arguments: ["v": ["bg": "#123456"]],
                                                  in: nil, contentWorld: .page)
        let bg = try await webView.evaluateJavaScript("getComputedStyle(document.body).backgroundColor") as? String
        XCTAssertEqual(bg, "rgb(18, 52, 86)")

        _ = try await webView.callAsyncJavaScript(
            "pxSiteMap.tab(t)",
            arguments: ["t": ["url": "https://www.example.com/docs/guide/start", "title": "Start", "loading": false]],
            in: nil, contentWorld: .page)

        let reply = { (id: Any, value: Any) async throws in
            _ = try await webView.callAsyncJavaScript("pxSiteMap.reply(id, value)", arguments: ["id": id, "value": value],
                                                      in: nil, contentWorld: .page)
        }
        // robots.txt first, then the sitemap it names.
        let robots = try await recorder.next("fetch")
        XCTAssertEqual(robots[1] as? String, "https://www.example.com/robots.txt")
        try await reply(robots[0], ["ok": true, "status": 200, "url": "https://www.example.com/robots.txt",
                                    "type": "text/plain", "body": "User-agent: *\nDisallow: /private\nSitemap: https://www.example.com/sitemap.xml.gz\n"])
        let sitemap = try await recorder.next("fetch")
        XCTAssertEqual(sitemap[1] as? String, "https://www.example.com/sitemap.xml.gz")
        try await reply(sitemap[0], ["ok": true, "status": 200, "url": "https://www.example.com/sitemap.xml.gz",
                                     "type": "application/x-gzip", "gzip": Self.gzipSitemap.base64EncodedString()])
        // The page's own links, as the isolated-world script answers them.
        let links = try await recorder.next("links")
        try await reply(links[0], [#"[["https://www.example.com/about","About us"],["https://elsewhere.net/x","Off site"]]"#])

        var names: [String] = []
        for _ in 0..<100 {
            try await Task.sleep(nanoseconds: 50_000_000)
            // The page renders on requestAnimationFrame, which WebKit doesn't run for a window that
            // isn't on screen; draw directly, as the frame would.
            names = try await webView.evaluateJavaScript(
                "renderAll(); [...document.querySelectorAll('#tree .row .name')].map(n => n.textContent)") as? [String] ?? []
            if names.contains("about") && names.contains("intro") { break }
        }
        // docs/ and docs/guide/ are open down to the page in the tab, which is marked.
        XCTAssertEqual(Set(names), ["/", "about", "blog", "docs", "guide", "intro", "start"], "\(names)")
        let current = try await webView.evaluateJavaScript(
            "document.querySelector('#tree .row.current .name')?.textContent") as? String
        XCTAssertEqual(current, "start")
        let summary = try await webView.evaluateJavaScript("document.getElementById('site-summary').textContent") as? String
        XCTAssertEqual(summary, "4 pages")
        // The sitemap workers notice the queue is empty on their next 100 ms check.
        var status: String?
        for _ in 0..<60 {
            status = try await webView.evaluateJavaScript("document.getElementById('status').textContent") as? String
            if status?.hasPrefix("Reading") != true { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(status, "Sitemap: 1 file")

        // Rows open pages through Groyp Surfer: ⌘-click in the background, the button in a new tab.
        _ = try await webView.evaluateJavaScript("""
            [...document.querySelectorAll('#tree .row')].find(r => r.dataset.key === '/about')
              .querySelector('.name').dispatchEvent(new MouseEvent('click', {bubbles: true, metaKey: true}))
            """)
        let open = try await recorder.next("open")
        XCTAssertEqual(open[0] as? String, "https://www.example.com/about")
        XCTAssertEqual(open[1] as? String, "background")
        _ = try await webView.evaluateJavaScript("document.getElementById('close').click()")
        _ = try await recorder.next("close")

        let errors = try await webView.evaluateJavaScript("window.__errors") as? [String]
        XCTAssertEqual(errors, [])
    }
}

/// Records the page's chrome.send messages, in order.
@MainActor
private final class SiteMapMessageRecorder: NSObject, WKScriptMessageHandler {
    private var messages: [(name: String, args: [Any])] = []

    nonisolated func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let name = body["name"] as? String else { return }
        let args = body["args"] as? [Any] ?? []
        MainActor.assumeIsolated { messages.append((name, args)) }
    }

    /// The next message called `name`; others stay queued for their own `next`.
    func next(_ name: String, timeout: TimeInterval = 5) async throws -> [Any] {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let i = messages.firstIndex(where: { $0.name == name }) {
                let found = messages[i]
                messages.remove(at: i)
                return found.args
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("No \(name) message; got \(messages.map(\.name))")
        throw URLError(.timedOut)
    }
}

/// Answers the fetcher's requests in tests, and can hold them to fill every slot.
final class SiteMapStubProtocol: URLProtocol, @unchecked Sendable {
    typealias Answer = (status: Int, headers: [String: String], body: Data)
    private static let lock = NSLock()
    nonisolated(unsafe) private static var answer: ((URLRequest) -> Answer)?
    nonisolated(unsafe) private static var recorded: [URLRequest] = []
    nonisolated(unsafe) private static var waiting: [SiteMapStubProtocol] = []
    nonisolated(unsafe) static var hold = false

    static var requests: [URLRequest] { lock.withLock { recorded } }

    static func respond(_ answer: @escaping (URLRequest) -> Answer) { lock.withLock { self.answer = answer } }

    static func reset() {
        lock.withLock {
            answer = nil
            recorded = []
            waiting = []
            hold = false
        }
    }

    static func releaseHeld() {
        let held: [SiteMapStubProtocol] = lock.withLock {
            hold = false
            defer { waiting = [] }
            return waiting
        }
        held.forEach { $0.send() }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let holding: Bool = Self.lock.withLock {
            Self.recorded.append(request)
            if Self.hold { Self.waiting.append(self) }
            return Self.hold
        }
        if !holding { send() }
    }

    private func send() {
        guard let answer = Self.lock.withLock({ Self.answer })?(request), let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        // In pieces, as a network would deliver a big file.
        var offset = 0
        repeat {
            let end = min(offset + 400, answer.body.count)
            client?.urlProtocol(self, didLoad: answer.body.subdata(in: offset..<end))
            offset = end
        } while offset < answer.body.count
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
