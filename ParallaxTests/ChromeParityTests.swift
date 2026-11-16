import XCTest
import WebKit
@testable import Parallax

/// Site search keywords, inline completion, clear-data ranges, autofill and privacy defaults.
@MainActor
final class ChromeParityTests: XCTestCase {
    func testSiteSearchKeywords() {
        let list = SiteSearch.defaults
        let match = SiteSearch.match("yt  lo-fi beats", in: list)
        XCTAssertEqual(match?.search.name, "YouTube")
        XCTAssertEqual(match?.search.url(for: match!.query)?.absoluteString,
                       "https://www.youtube.com/results?search_query=lo-fi%20beats")
        XCTAssertNil(SiteSearch.match("yt", in: list), "a keyword alone is not a search")
        XCTAssertNil(SiteSearch.match("youtube cats", in: list))
        XCTAssertEqual(SiteSearch(keyword: "q", name: "Q", template: "https://q.test/?s=%s").url(for: "a&b=c")?.query(),
                       "s=a%26b%3Dc")
        XCTAssertNil(SiteSearch.make(keyword: "x y", name: "", template: "https://x.test/?q=%s"))
        XCTAssertNil(SiteSearch.make(keyword: "x", name: "", template: "javascript:alert(%s)"))
        XCTAssertEqual(SiteSearch.make(keyword: " MDN ", name: "", template: "https://developer.mozilla.org/search?q=%s")?.keyword, "mdn")
    }

    func testSubmittingAKeywordSearchNavigates() {
        let store = TabStore(session: nil, prompter: ScriptedPrompter(), restore: false)
        let input = store.submitAddress("wiki swift")
        XCTAssertEqual(input, .navigate(URL(string: "https://en.wikipedia.org/wiki/Special:Search?search=swift")!))
    }

    func testCompletionForms() {
        let forms = TabStore.completionForms(of: URL(string: "https://www.youtube.com/feed?x=1")!)
        XCTAssertEqual(forms, ["youtube.com", "www.youtube.com", "youtube.com/feed?x=1", "www.youtube.com/feed?x=1"])
        XCTAssertEqual(TabStore.tabMatchKey(URL(string: "https://www.Example.com/a/#top")!), "https://example.com/a")
    }

    func testClearDataRanges() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(ClearDataRange.lastHour.since(now: now), now.addingTimeInterval(-3600))
        XCTAssertEqual(ClearDataRange.allTime.since(now: now), .distantPast)
        let types = BrowsingDataClearer.websiteTypes(for: ClearDataChoice(history: true, downloads: true, cookies: false, cache: true))
        XCTAssertTrue(types.contains(WKWebsiteDataTypeDiskCache))
        XCTAssertFalse(types.contains(WKWebsiteDataTypeCookies))
    }

    func testAutofillAddressFields() {
        let address = AutofillAddress(givenName: "Ada", familyName: "Lovelace", street1: "1 Main St", street2: "Apt 2")
        XCTAssertEqual(address.fields["name"], "Ada Lovelace")
        XCTAssertEqual(address.fields["street"], "1 Main St\nApt 2")
        XCTAssertFalse(address.isEmpty)
        XCTAssertTrue(AutofillAddress().isEmpty)
        XCTAssertEqual(address.summary, "Ada Lovelace, 1 Main St")
    }

    func testPrivacyDefaultsAndAutoplayPolicy() {
        let store = TabStore(session: nil, prompter: ScriptedPrompter(), restore: false)
        XCTAssertTrue(store.settings.sendGlobalPrivacyControl)
        XCTAssertTrue(store.settings.preventCrossSiteTracking)
        XCTAssertTrue(store.allowsAudibleAutoplay(host: "video.test"))
        store.settings.blockAutoplaySound = true
        XCTAssertFalse(store.allowsAudibleAutoplay(host: "video.test"))
        store.siteSettings.setAutoplay(.allow, host: "video.test")
        XCTAssertTrue(store.allowsAudibleAutoplay(host: "www.video.test"))
        XCTAssertFalse(store.siteSettings.policy(for: "video.test").isDefault)
    }

    func testTaskManagerAndSettingsAddresses() {
        XCTAssertEqual(InternalPage(url: URL(string: "parallax://task-manager")!), .taskManager)
        XCTAssertEqual(InternalPage(url: URL(string: "parallax://settings/privacy")!), .settings(.privacy))
        XCTAssertEqual(InternalPage(url: URL(string: "parallax://settings/autofill")!), .settings(.autofill))
        XCTAssertEqual(InternalPage(url: URL(string: "parallax://settings/performance")!), .settings(.performance))
    }
}
