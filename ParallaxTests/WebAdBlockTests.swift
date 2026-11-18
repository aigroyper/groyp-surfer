import XCTest
import WebKit
@testable import Parallax

/// The built-in ad and tracker blocker: rules, per-site exceptions, and what WebKit does with them.
@MainActor
final class WebAdBlockTests: XCTestCase {
    private var suite = ""

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func makeStore() -> TabStore {
        suite = "WebAdBlockTests.\(UUID().uuidString)"
        let settings = BrowserSettings(defaults: UserDefaults(suiteName: suite)!)
        return TabStore(session: nil, prompter: ScriptedPrompter(), restore: false, settings: settings)
    }

    private static let page = """
    <html><body>
    <p id="story">Story</p>
    <ins class="adsbygoogle" id="slot" style="display:block;width:300px;height:250px"></ins>
    <div id="div-gpt-ad-123" style="width:300px;height:250px"></div>
    <img src="https://securepubads.g.doubleclick.net/pixel.gif">
    <img src="https://www.facebook.com/tr?id=1&ev=PageView">
    <script src="https://www.googletagmanager.com/gtm.js?id=GTM-X"></script>
    </body></html>
    """

    /// Loads the test page as `host` once the rule list for the current settings is installed.
    private func load(_ store: TabStore, as host: String) async throws -> BrowserTab {
        let tab = store.tabs[0]
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            store.pageScripts.whenAdRulesReady { cont.resume() }
        }
        tab.webView.loadHTMLString(Self.page, baseURL: URL(string: "https://\(host)/article"))
        for _ in 0..<60 {
            try await Task.sleep(nanoseconds: 100_000_000)
            if !tab.webView.isLoading { break }
        }
        try await Task.sleep(nanoseconds: 500_000_000)
        return tab
    }

    private func display(_ id: String, in tab: BrowserTab) async throws -> String {
        try await tab.webView.evaluateJavaScript("getComputedStyle(document.getElementById('\(id)')).display") as? String ?? ""
    }

    func testListWithExceptionsCompilesAndEndsWithIgnoreRule() async throws {
        let json = WebAdBlock.rulesJSON(exceptions: ["www.News.example", "news.example", "blog.example"])
        let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
        let last = try XCTUnwrap(rules.last)
        XCTAssertEqual((last["action"] as? [String: Any])?["type"] as? String, "ignore-previous-rules")
        XCTAssertEqual(((last["trigger"] as? [String: Any])?["if-top-url"] as? [String])?.count, 2, "deduplicated")
        let store = try XCTUnwrap(WKContentRuleListStore.default())
        let id = "parallax.test.exceptions.\(UUID().uuidString)"
        let error: String? = await withCheckedContinuation { cont in
            store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: json) { list, error in
                cont.resume(returning: list == nil ? (error.map { String(describing: $0) } ?? "no list") : nil)
            }
        }
        XCTAssertNil(error)
        store.removeContentRuleList(forIdentifier: id) { _ in }
    }

    func testIdentifiersFollowTheExceptions() {
        XCTAssertEqual(WebAdBlock.identifier(exceptions: []), "parallax.trackers")
        let a = WebAdBlock.identifier(exceptions: ["a.example", "b.example"])
        XCTAssertEqual(a, WebAdBlock.identifier(exceptions: ["www.b.example", "a.example"]))
        XCTAssertNotEqual(a, WebAdBlock.identifier(exceptions: ["a.example"]))
        XCTAssertTrue(a.hasPrefix("parallax.trackers."))
    }

    func testExceptionKeysAndMatching() {
        XCTAssertEqual(WebAdBlock.exceptionKey(for: URL(string: "https://www.Example.com/x")), "example.com")
        XCTAssertNil(WebAdBlock.exceptionKey(for: URL(string: "parallax://settings")))
        XCTAssertTrue(WebAdBlock.isAllowed(URL(string: "https://news.example.com/"), exceptions: ["example.com"]))
        XCTAssertFalse(WebAdBlock.isAllowed(URL(string: "https://notexample.com/"), exceptions: ["example.com"]))
    }

    func testSettingsSaveExceptionsPerProfile() {
        let store = makeStore()
        XCTAssertEqual(store.settings.allowAds(on: " https://www.News.example/path "), "news.example")
        XCTAssertNil(store.settings.allowAds(on: "not a site"))
        XCTAssertEqual(store.settings.adBlockExceptions, ["news.example"])
        XCTAssertEqual(BrowserSettings(defaults: UserDefaults(suiteName: suite)!).adBlockExceptions, ["news.example"])
        store.settings.blockAds(on: "news.example")
        XCTAssertEqual(store.settings.adBlockExceptions, [])
    }

    func testAdsAreBlockedCountedAndTheirBoxesHidden() async throws {
        let store = makeStore()
        let tab = try await load(store, as: "news.example")
        XCTAssertGreaterThanOrEqual(tab.blockedCount, 3, "doubleclick, the Facebook pixel and Tag Manager: \(tab.blockedHosts)")
        XCTAssertNotNil(tab.blockedHosts["www.facebook.com"])
        let slot = try await display("slot", in: tab)
        let gpt = try await display("div-gpt-ad-123", in: tab)
        let story = try await display("story", in: tab)
        XCTAssertEqual(slot, "none")
        XCTAssertEqual(gpt, "none")
        XCTAssertEqual(story, "block", "the page's own content stays")
    }

    func testAnAllowedSiteLoadsEverything() async throws {
        let store = makeStore()
        store.settings.allowAds(on: "news.example")
        let tab = try await load(store, as: "news.example")
        XCTAssertEqual(tab.blockedCount, 0, "\(tab.blockedHosts)")
        let slot = try await display("slot", in: tab)
        XCTAssertEqual(slot, "block")

        // Another site still blocks.
        let other = try await load(store, as: "other.example")
        XCTAssertGreaterThanOrEqual(other.blockedCount, 3)
    }

    func testTurningTheBlockerOffBlocksNothing() async throws {
        let store = makeStore()
        store.settings.blockTrackers = false
        let tab = try await load(store, as: "news.example")
        XCTAssertEqual(tab.blockedCount, 0)
    }
}
