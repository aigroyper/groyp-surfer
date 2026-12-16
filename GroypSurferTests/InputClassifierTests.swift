import XCTest
@testable import GroypSurfer

final class InputClassifierTests: XCTestCase {

    private func assertURL(_ input: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        guard case .navigate(let url) = InputClassifier.classify(input) else {
            return XCTFail("\(input.debugDescription) → \(InputClassifier.classify(input)), expected URL \(expected)", file: file, line: line)
        }
        XCTAssertEqual(url.absoluteString, expected, "input: \(input.debugDescription)", file: file, line: line)
    }

    private func assertPrompt(_ input: String, _ expected: String? = nil, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(InputClassifier.classify(input), .prompt(expected ?? input.trimmingCharacters(in: .whitespacesAndNewlines)),
                       "input: \(input.debugDescription)", file: file, line: line)
    }

    private func assertRejected(_ input: String, file: StaticString = #filePath, line: UInt = #line) {
        guard case .rejected = InputClassifier.classify(input) else {
            return XCTFail("\(input.debugDescription) → \(InputClassifier.classify(input)), expected rejection", file: file, line: line)
        }
    }

    // MARK: Explicit URLs

    func testExplicitHTTPAndHTTPS() {
        assertURL("https://example.com", "https://example.com")
        assertURL("http://example.com/path?q=1#frag", "http://example.com/path?q=1#frag")
        assertURL("HTTPS://Example.com/A", "HTTPS://Example.com/A")
        assertURL("https://sub.domain.example.co.uk:8443/x", "https://sub.domain.example.co.uk:8443/x")
        assertURL("  https://example.com  ", "https://example.com")
        assertURL("http://localhost:3000/api", "http://localhost:3000/api")
        assertURL("http://192.168.0.1", "http://192.168.0.1")
        assertURL("http://[::1]:8080/", "http://[::1]:8080/")
        assertURL("https://intranet/", "https://intranet/") // explicit scheme: single-label host is allowed
    }

    func testExplicitURLSpacesInPathAreEncoded() {
        assertURL("https://example.com/a b", "https://example.com/a%20b")
    }

    func testExplicitURLFollowedByProseIsAPrompt() {
        assertPrompt("https://example.com is my favorite site")
    }

    func testMalformedExplicitURLsAreRejected() {
        assertRejected("http://")
        assertRejected("https://")
        assertRejected("https:///path")
        assertRejected("https://-bad-.com")
    }

    // MARK: Bare domains

    func testBareDomainsPreferHTTPS() {
        assertURL("example.com", "https://example.com/")
        assertURL("x.com", "https://x.com/")
        assertURL("www.youtube.com", "https://www.youtube.com/")
        assertURL("Amazon.COM", "https://amazon.com/")
        assertURL("news.ycombinator.com/item?id=1", "https://news.ycombinator.com/item?id=1")
        assertURL("example.com/path/to/page", "https://example.com/path/to/page")
        assertURL("example.com#top", "https://example.com/#top")
        assertURL("example.com:8443/admin", "https://example.com:8443/admin")
        assertURL("bbc.co.uk", "https://bbc.co.uk/")
        assertURL("grok.com", "https://grok.com/")
        assertURL("my-site.dev", "https://my-site.dev/")
        assertURL("example.com.", "https://example.com/")
        assertURL("xn--bcher-kva.de", "https://xn--bcher-kva.de/")
    }

    func testLocalhostAndIPsUseHTTP() {
        assertURL("localhost", "http://localhost/")
        assertURL("localhost:3000", "http://localhost:3000/")
        assertURL("localhost:8080/api/v1?x=y", "http://localhost:8080/api/v1?x=y")
        assertURL("app.localhost:5173", "http://app.localhost:5173/")
        assertURL("127.0.0.1", "http://127.0.0.1/")
        assertURL("192.168.1.20:8080/admin", "http://192.168.1.20:8080/admin")
        assertURL("10.0.0.1/", "http://10.0.0.1/")
        assertURL("[::1]", "http://[::1]/")
        assertURL("[::1]:3000", "http://[::1]:3000/")
        assertURL("[2001:db8::1]:443/x", "http://[2001:db8::1]:443/x")
    }

    func testSingleLabelHostRequiresPort() {
        assertURL("devbox:8080", "http://devbox:8080/")
        assertPrompt("devbox")
        assertPrompt("intranet")
    }

    // MARK: Prompts

    func testPlainTextIsAPrompt() {
        assertPrompt("what is the weather in Paris")
        assertPrompt("hello")
        assertPrompt("Rust vs Go")
        assertPrompt("why?")
        assertPrompt("  explain monads  ", "explain monads")
        assertPrompt("2+2")
        assertPrompt("3.14")
        assertPrompt("1.2.3")
        assertPrompt("e.g")
    }

    func testFileNamesAndCodeTokensAreNotURLs() {
        assertPrompt("node.js")
        assertPrompt("index.html")
        assertPrompt("file.txt")
        assertPrompt("main.swift")
        assertPrompt("how.do.i")
        assertPrompt("app.js")
        assertPrompt("styles.css")
        assertURL("readme.md", "https://readme.md/") // .md is Moldova: documented ambiguity
    }

    func testURLLookalikesInSentencesArePrompts() {
        assertPrompt("summarize example.com for me")
        assertPrompt("is x.com down")
        assertPrompt("localhost 3000 not working")
    }

    func testEmailAddressesAndColonsArePrompts() {
        assertPrompt("someone@example.com")
        assertPrompt("foo:bar")
        assertPrompt("note:remember milk")
        assertPrompt("example.com:99999")   // invalid port
        assertPrompt("example.com:abc")
        assertPrompt("256.1.1.1")           // not a valid IPv4, and "1" isn't a TLD
        assertPrompt("01.02.03.04")         // leading zeros aren't accepted as IPv4
    }

    func testPromptPreservesInternalContent() {
        let p = "Explain C++ templates & SFINAE — 100% detail? #cpp"
        assertPrompt(p)
        assertPrompt("line one\nline two")
    }

    // MARK: Unsafe

    func testDangerousSchemesAreRejected() {
        assertRejected("javascript:alert(1)")
        assertRejected("JavaScript:alert(document.cookie)")
        assertRejected("  javascript:void(0)")
        assertRejected("javascript: alert(1) // with spaces")
        assertRejected("vbscript:msgbox")
        assertRejected("data:text/html,<script>alert(1)</script>")
        assertRejected("data:text/html;base64,PHNjcmlwdD4=")
        assertRejected("file:/Users")
        assertRejected("file://evil.example.com/share/a.html")
        assertRejected("blob:https://example.com/uuid")
    }

    /// A typed path or file:// address goes to the Open dialog instead of a web search.
    func testTypedFilePathsOpenTheFile() {
        let file = { (text: String) -> String? in
            guard case .localFile(let url) = InputClassifier.classify(text) else { return nil }
            return url.path
        }
        XCTAssertEqual(file("/Users/me/Projects/site/design concepts/a.html"), "/Users/me/Projects/site/design concepts/a.html")
        XCTAssertEqual(file("  /Volumes/Disk/page.html "), "/Volumes/Disk/page.html")
        XCTAssertEqual(file("file:///Users/me/a%20b.html"), "/Users/me/a b.html")
        XCTAssertEqual(file("file://localhost/tmp/x.pdf"), "/tmp/x.pdf")
        XCTAssertEqual(file("/tmp/../Users/me/a.html"), "/Users/me/a.html")
        XCTAssertEqual(InputClassifier.localFileURL("~/Downloads/a.pdf", home: "/Users/me")?.path, "/Users/me/Downloads/a.pdf")
        XCTAssertTrue(InputClassifier.realHomeDirectory.hasPrefix("/Users/"), "not the sandbox container")
        XCTAssertFalse(InputClassifier.realHomeDirectory.contains("/Library/Containers/"))
        // Not files: slash commands, subreddit shortcuts, and file:// on another host.
        assertPrompt("/imagine a cat")
        assertPrompt("/r/politics")
        XCTAssertNil(file("file:///"))
        XCTAssertNil(InputClassifier.localFileURL("file://evil.example.com/share/a.html"))
    }

    func testOtherSchemesAreRejected() {
        assertRejected("ftp://example.com")
        assertRejected("ws://example.com/socket")
        assertRejected("chrome://settings")
        assertRejected("myapp://open")
        assertRejected("mailto:someone@example.com")
        assertRejected("tel:+15551234567")
        assertRejected("about:blank")
        assertRejected("view-source:https://example.com")
    }

    func testEmpty() {
        XCTAssertEqual(InputClassifier.classify(""), .empty)
        XCTAssertEqual(InputClassifier.classify("   \n\t "), .empty)
    }

    func testClassificationIsDeterministic() {
        for input in ["example.com", "hello world", "javascript:x", "localhost:3000", "node.js"] {
            XCTAssertEqual(InputClassifier.classify(input), InputClassifier.classify(input))
        }
    }
}

final class GrokLinkTests: XCTestCase {
    func testPromptURLShape() {
        let url = GrokLink.promptURL("hello world")
        XCTAssertEqual(url.absoluteString, "https://grok.com/?q=hello%20world")
    }

    func testEverythingReservedIsEncoded() {
        let url = GrokLink.promptURL("C++ & you? a=b #1 100% / ok")
        XCTAssertEqual(url.absoluteString, "https://grok.com/?q=C%2B%2B%20%26%20you%3F%20a%3Db%20%231%20100%25%20%2F%20ok")
    }

    func testRoundTripPreservesPromptExactly() {
        let prompts = [
            "What is 2+2?",
            "naïve café — “quotes” 日本語 🚀",
            "line1\nline2\ttabbed",
            "javascript:alert(1)",
            "https://example.com?a=1&b=2",
            String(repeating: "long prompt ", count: 300),
        ]
        for p in prompts {
            let url = GrokLink.promptURL(p)
            let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value
            XCTAssertEqual(q, p)
            XCTAssertEqual(url.host(), "grok.com")
            XCTAssertEqual(url.scheme, "https")
        }
    }

    func testIsGrok() {
        XCTAssertTrue(GrokLink.isGrok(URL(string: "https://grok.com/c/123")))
        XCTAssertTrue(GrokLink.isGrok(URL(string: "https://www.grok.com/")))
        XCTAssertFalse(GrokLink.isGrok(URL(string: "https://notgrok.com/")))
        XCTAssertFalse(GrokLink.isGrok(nil))
    }
}

final class NavigationPolicyTests: XCTestCase {
    func testWebSchemesAllowed() {
        for s in ["https://a.com", "http://a.com", "about:blank", "blob:https://a.com/x", "data:image/png;base64,AA=="] {
            XCTAssertEqual(NavigationPolicy.decide(for: URL(string: s)!), .allow, s)
        }
    }

    func testExternalSchemesNeedApproval() {
        for s in ["mailto:a@b.com", "tel:123", "zoommtg://zoom.us/join", "spotify:track:1", "itms-apps://x"] {
            let u = URL(string: s)!
            XCTAssertEqual(NavigationPolicy.decide(for: u), .askToOpenExternally(u), s)
        }
    }

    func testLocalSchemesBlocked() {
        XCTAssertEqual(NavigationPolicy.decide(for: URL(string: "file:///etc/hosts")!), .block)
        XCTAssertEqual(NavigationPolicy.decide(for: URL(string: "vbscript:x")!), .block)
        XCTAssertEqual(NavigationPolicy.decide(for: URL(string: "javascript:alert(1)")!), .block)
    }

    func testHTTPSUpgradeLeavesLocalAndTypedExceptionsToTheCaller() {
        XCTAssertEqual(NavigationPolicy.httpsUpgrade(of: URL(string: "http://example.com/a?b=1")!)?.absoluteString,
                       "https://example.com/a?b=1")
        XCTAssertNil(NavigationPolicy.httpsUpgrade(of: URL(string: "https://example.com/")!))
        for raw in ["http://localhost:3000/a", "http://app.localhost/", "http://printer.local/",
                    "http://127.0.0.1/", "http://192.168.1.20:8080/", "http://[::1]/"] {
            XCTAssertNil(NavigationPolicy.httpsUpgrade(of: URL(string: raw)!), raw)
            XCTAssertTrue(NavigationPolicy.allowsPlainHTTP(URL(string: raw)!.host()!), raw)
        }
        XCTAssertFalse(NavigationPolicy.allowsPlainHTTP("08.1.1.1"))
        XCTAssertFalse(NavigationPolicy.allowsPlainHTTP("example.com"))
    }

    func testTrackerParametersDropOnMainFrameURLs() {
        let messy = URL(string: "https://ex.com/a?utm_source=x&ok=1&fbclid=z&gclid=q")!
        XCTAssertEqual(NavigationPolicy.droppingTrackers(from: messy)?.absoluteString, "https://ex.com/a?ok=1")
        XCTAssertNil(NavigationPolicy.droppingTrackers(from: URL(string: "https://ex.com/a?ok=1")!))
        let only = URL(string: "https://ex.com/?utm_medium=cpc")!
        XCTAssertEqual(NavigationPolicy.droppingTrackers(from: only)?.absoluteString, "https://ex.com/")
    }

    func testMixedScriptHostsShowPunycode() {
        let mixed = "p\u{0430}ypal.com"
        XCTAssertTrue(HostDisplay.labelIsMixed("p\u{0430}ypal"))
        XCTAssertTrue(HostDisplay.shouldShowPunycode(mixed))
        XCTAssertTrue(HostDisplay.punycode(mixed).contains("xn--"))
        XCTAssertFalse(HostDisplay.shouldShowPunycode("münchen.de"))
        XCTAssertFalse(HostDisplay.shouldShowPunycode("日本.jp"))
        XCTAssertFalse(HostDisplay.string(for: URL(string: "https://münchen.de/path")!).contains("xn--"))
        XCTAssertTrue(HostDisplay.string(for: URL(string: "https://p\u{0430}ypal.com/")!).contains("xn--"))
    }

    func testOldSitePolicyStillDecodes() throws {
        let data = Data(#"{"example.com":{"camera":"allow","zoom":1.25}}"#.utf8)
        let decoded = try JSONDecoder().decode([String: SitePolicy].self, from: data)
        XCTAssertEqual(decoded["example.com"]?.camera, .allow)
        XCTAssertEqual(decoded["example.com"]?.allowHTTP, false)
        XCTAssertEqual(decoded["example.com"]?.zoom, 1.25)
    }
}

final class SessionStoreTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "groyp.tests.session"

    override func setUp() {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    func testRoundTrip() {
        let store = SessionStore(defaults: defaults)
        let snap = SessionSnapshot(tabs: [.init(url: URL(string: "https://a.com/")!, title: "A"),
                                          .init(url: URL(string: "https://b.com/x")!, title: "B")], selectedIndex: 1)
        store.save(snap)
        XCTAssertEqual(store.load(), snap)
    }

    func testSanitizeStripsCredentialsAndNonWebURLs() {
        XCTAssertEqual(SessionStore.sanitize(URL(string: "https://user:secret@example.com/p?x=1"))?.absoluteString,
                       "https://example.com/p?x=1")
        XCTAssertNil(SessionStore.sanitize(URL(string: "file:///etc/hosts")))
        XCTAssertNil(SessionStore.sanitize(URL(string: "about:blank")))
        XCTAssertNil(SessionStore.sanitize(URL(string: "data:text/plain,hi")))
        XCTAssertNil(SessionStore.sanitize(nil))
    }

    func testLoadClampsSelectionAndDropsBadEntries() throws {
        let raw = #"{"tabs":[{"url":"file:///x","title":"bad"},{"url":"https://ok.com/","title":"ok"}],"selectedIndex":7}"#
        defaults.set(raw.data(using: .utf8), forKey: "parallax.session.v1")
        let loaded = try XCTUnwrap(SessionStore(defaults: defaults).load())
        XCTAssertEqual(loaded.tabs.map(\.url.absoluteString), ["https://ok.com/"])
        XCTAssertEqual(loaded.selectedIndex, 0)
    }

    func testCorruptDataLoadsNothing() {
        defaults.set(Data("garbage".utf8), forKey: "parallax.session.v1")
        XCTAssertNil(SessionStore(defaults: defaults).load())
    }
}
