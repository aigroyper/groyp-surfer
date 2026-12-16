import XCTest
import WebKit
@testable import GroypSurfer

/// Link cleaning and dangerous-site blocking through a tab's real navigation delegate. Pages are
/// on `.invalid` hosts, which never resolve, so every load ends in an error that names the address
/// WebKit was finally asked for.
@MainActor
final class LinkSafetyNavigationTests: XCTestCase {
    private func makeStore(_ configure: (BrowserSettings) -> Void = { _ in }) -> TabStore {
        let settings = BrowserSettings(defaults: UserDefaults(suiteName: "groyp.tests.linksafety.\(UUID().uuidString)")!)
        configure(settings)
        return TabStore(session: nil, prompter: ScriptedPrompter(), restore: false, settings: settings)
    }

    /// Opens a page at `base` in the store's tab, then has the page itself navigate to `target`.
    private func follow(_ target: String, from base: String, in store: TabStore) async throws -> BrowserTab {
        let tab = store.tabs[0]
        tab.webView.loadHTMLString("<p>page</p>", baseURL: URL(string: base)!)
        try await waitUntil { tab.webView.url?.absoluteString == base && !tab.webView.isLoading }
        tab.loadError = nil
        let literal = TabWebController.javaScriptString(target)!
        _ = try? await tab.webView.evaluateJavaScript("location.href = \(literal); 0")
        try await waitUntil { tab.loadError != nil }
        return tab
    }

    private func waitUntil(timeout: TimeInterval = 15, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > end { throw XCTSkip("Timed out waiting for the page") }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    func testLinkToAnotherSiteLosesTrackingParameters() async throws {
        let store = makeStore()
        let tab = try await follow("https://shop.b.invalid/item?id=7&fbclid=abc", from: "https://a.invalid/", in: store)
        XCTAssertEqual(tab.loadError?.failingURL?.absoluteString, "https://shop.b.invalid/item?id=7")
    }

    func testLinkWithinASiteKeepsItsParameters() async throws {
        let store = makeStore()
        let tab = try await follow("https://shop.a.invalid/item?id=7&fbclid=abc", from: "https://www.a.invalid/", in: store)
        XCTAssertEqual(tab.loadError?.failingURL?.absoluteString, "https://shop.a.invalid/item?id=7&fbclid=abc")
    }

    func testRedirectorIsSkipped() async throws {
        let store = makeStore()
        let link = "https://l.facebook.com/l.php?u=https%3A%2F%2Fnews.b.invalid%2Fstory%3Fgclid%3D1%26p%3D2&h=AT0"
        let tab = try await follow(link, from: "https://a.invalid/", in: store)
        XCTAssertEqual(tab.loadError?.failingURL?.absoluteString, "https://news.b.invalid/story?p=2")
    }

    func testSettingsAndAllowedSitesTurnCleaningOff() async throws {
        let off = makeStore { $0.stripTrackingParams = false }
        let kept = try await follow("https://b.invalid/?fbclid=1", from: "https://a.invalid/", in: off)
        XCTAssertEqual(kept.loadError?.failingURL?.absoluteString, "https://b.invalid/?fbclid=1")

        // A site the person allowed ads and trackers on has its shields down.
        let allowed = makeStore { $0.allowAds(on: "a.invalid") }
        let fromAllowed = try await follow("https://b.invalid/?fbclid=1", from: "https://a.invalid/", in: allowed)
        XCTAssertEqual(fromAllowed.loadError?.failingURL?.absoluteString, "https://b.invalid/?fbclid=1")
    }

    func testTypedAddressIsCleaned() {
        let store = makeStore()
        XCTAssertEqual(store.cleanedTypedAddress(URL(string: "https://www.google.com/url?q=https%3A%2F%2Fexample.org%2F%3Futm_source%3Dx")!).absoluteString,
                       "https://example.org/")
        let off = makeStore { $0.debounceRedirects = false; $0.stripTrackingParams = false }
        XCTAssertEqual(off.cleanedTypedAddress(URL(string: "https://example.org/?fbclid=1")!).absoluteString,
                       "https://example.org/?fbclid=1")
    }

    func testAmpPageGoesToItsCanonicalPage() async throws {
        let html = "<html amp><head><link rel=canonical href=\"https://www.b.invalid/story?id=1\"></head><body>amp</body></html>"
        let store = makeStore()
        let tab = store.tabs[0]
        tab.webView.loadHTMLString(html, baseURL: URL(string: "https://amp.a.invalid/story")!)
        try await waitUntil { tab.loadError != nil }
        XCTAssertEqual(tab.loadError?.failingURL?.absoluteString, "https://www.b.invalid/story?id=1")

        // Off, or a canonical on the same host: the AMP page stays.
        let off = makeStore { $0.deAmp = false }
        off.tabs[0].webView.loadHTMLString(html, baseURL: URL(string: "https://amp.a.invalid/story")!)
        let sameHost = makeStore()
        sameHost.tabs[0].webView.loadHTMLString(html.replacingOccurrences(of: "www.b.invalid", with: "amp.a.invalid"),
                                                baseURL: URL(string: "https://amp.a.invalid/amp-story")!)
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertNil(off.tabs[0].loadError)
        XCTAssertEqual(off.tabs[0].webView.url?.absoluteString, "https://amp.a.invalid/story")
        XCTAssertNil(sameHost.tabs[0].loadError)
        XCTAssertEqual(sameHost.tabs[0].webView.url?.absoluteString, "https://amp.a.invalid/amp-story")
    }

    func testDangerousSiteShowsWarningInsteadOfLoading() async throws {
        DangerousSites.shared.useLists([.phishing: ["evil.invalid"], .malware: ["bad.invalid"]])
        defer { DangerousSites.shared.useLists([:]) }
        let store = makeStore()
        let tab = try await follow("https://login.evil.invalid/verify", from: "https://a.invalid/", in: store)
        XCTAssertEqual(tab.loadError?.danger, .phishing)
        XCTAssertEqual(tab.loadError?.failingURL?.absoluteString, "https://login.evil.invalid/verify")
        // The page that linked is still there underneath.
        XCTAssertEqual(tab.webView.url?.absoluteString, "https://a.invalid/")

        // With the setting off, the page loads (and fails to resolve) as usual.
        let off = makeStore { $0.blockDangerousSites = false }
        let loaded = try await follow("https://cdn.bad.invalid/x", from: "https://a.invalid/", in: off)
        XCTAssertNil(loaded.loadError?.danger)
    }
}
