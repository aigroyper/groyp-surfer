import XCTest
@testable import Parallax

final class SecurityHardeningTests: XCTestCase {
    func testDangerousDownloadNames() {
        XCTAssertTrue(DownloadSafety.isDangerous(filename: "Setup.DMG"))
        XCTAssertTrue(DownloadSafety.isDangerous(filename: "page.html"))
        XCTAssertTrue(DownloadSafety.isDangerous(filename: "run.command"))
        XCTAssertFalse(DownloadSafety.isDangerous(filename: "notes.txt"))
        XCTAssertFalse(DownloadSafety.isDangerous(filename: "archive.tar.gz"))
    }

    func testQuarantineAttributeNamesTheHost() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("px-\(UUID().uuidString).txt")
        try Data("hi".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let when = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertTrue(DownloadSafety.applyQuarantine(to: url, host: "Example.com", at: when))
        XCTAssertEqual(DownloadSafety.readSourceHost(url), "example.com")
        XCTAssertNotNil(DownloadSafety.readQuarantine(url))
    }

    func testSiteDataMatchStaysOnTheHost() {
        XCTAssertTrue(SiteDataMatch.sameSite("example.com", host: "www.example.com"))
        XCTAssertTrue(SiteDataMatch.sameSite("example.com", host: "mail.example.com"))
        XCTAssertTrue(SiteDataMatch.sameSite("cdn.example.com", host: "example.com"))
        XCTAssertFalse(SiteDataMatch.sameSite("notexample.com", host: "example.com"))
        XCTAssertFalse(SiteDataMatch.sameSite("", host: "example.com"))
    }

    @MainActor
    func testHistoryBrowseListsNewestFirstAndClearUsesTheLastVisit() {
        let older = HistoryEntry(url: URL(string: "https://old.example/")!, title: "Old", visitCount: 1,
                                  lastVisit: Date().addingTimeInterval(-86_400))
        let newer = HistoryEntry(url: URL(string: "https://new.example/")!, title: "New", visitCount: 1,
                                  lastVisit: Date())
        let listed = HistoryRank.browse([older, newer], matching: "")
        XCTAssertEqual(listed.map(\.title), ["New", "Old"])
        XCTAssertEqual(HistoryRank.browse([older, newer], matching: "old").map(\.title), ["Old"])
        let store = HistoryStore(entries: [older, newer])
        store.clear(.today)
        XCTAssertEqual(store.entries.map(\.title), ["Old"])
        store.clear(.everything)
        XCTAssertTrue(store.entries.isEmpty)
    }

    func testWebSearchBuildsAResultsURL() {
        let url = WebSearch.url(for: "  cats & dogs  ")
        XCTAssertEqual(url?.host(), "www.perplexity.ai", "Perplexity is the default engine")
        XCTAssertTrue(url?.query?.contains("cats") == true)
        let duck = WebSearch.url(for: "  cats & dogs  ", engine: .duckDuckGo)
        XCTAssertEqual(duck?.host(), "duckduckgo.com")
        let google = WebSearch.url(for: "  cats & dogs  ", engine: .google)
        XCTAssertEqual(google?.host(), "www.google.com")
        XCTAssertTrue(google?.query?.contains("cats") == true)
        let perplexity = WebSearch.url(for: "cats & dogs", engine: .perplexity)
        XCTAssertEqual(perplexity?.absoluteString, "https://www.perplexity.ai/search?q=cats%20%26%20dogs")
        XCTAssertNil(WebSearch.url(for: "   "))
    }

    func testOldSitePolicyKeepsNewPermissionsOnAsk() throws {
        let data = Data(#"{"camera":"allow","zoom":1.25}"#.utf8)
        let policy = try JSONDecoder().decode(SitePolicy.self, from: data)
        XCTAssertEqual(policy.camera, .allow)
        XCTAssertEqual(policy.zoom, 1.25)
        XCTAssertEqual(policy.location, .ask)
        XCTAssertEqual(policy.notifications, .ask)
        XCTAssertFalse(policy.allowHTTP)
    }

    func testTrackerListIsJSONAndSkipsTwitter() throws {
        let data = Data(WebAdBlock.rulesJSON.utf8)
        let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        XCTAssertGreaterThan(rows?.count ?? 0, 50)
        XCTAssertFalse(WebAdBlock.rulesJSON.lowercased().contains("twitter"))
        XCTAssertFalse(WebAdBlock.rulesJSON.contains("ads.twitter"))
        XCTAssertEqual(WebAdBlock.ruleIdentifier, "parallax.trackers")
    }

    @MainActor
    func testBlockTrackersDefaultsOn() {
        let defaults = UserDefaults(suiteName: "parallax.tests.trackers.\(UUID().uuidString)")!
        let settings = BrowserSettings(defaults: defaults)
        XCTAssertTrue(settings.blockTrackers)
        settings.blockTrackers = false
        XCTAssertFalse(BrowserSettings(defaults: defaults).blockTrackers)
    }

    /// Download pages (opera.com) start the file from a hidden iframe. The first one per page downloads
    /// (through the save panel); later iframe downloads on the same page are dropped.
    func testIframeDownloadsAreAllowedOncePerPage() {
        let policy = TabWebController.responsePolicy
        XCTAssertEqual(policy(true, true, nil, 0), .allow)
        XCTAssertEqual(policy(true, false, nil, 0), .allow)
        XCTAssertEqual(policy(false, true, nil, 5), .download)
        XCTAssertEqual(policy(true, true, "attachment; filename=a.txt", 0), .download)
        XCTAssertEqual(policy(true, true, "inline", 0), .allow)
        XCTAssertEqual(policy(false, false, nil, 0), .download, "opera.com's hidden download iframe")
        XCTAssertEqual(policy(true, false, " Attachment; filename=a.txt", 0), .download)
        XCTAssertEqual(policy(false, false, nil, 1), .cancel, "a second iframe download on one page is dropped")
    }

    /// The upgrade reloads in the main frame, so an iframe, a POST, or a history step must never be rewritten.
    func testOnlyMainFrameGetsAreRewritten() {
        XCTAssertTrue(TabWebController.mayReplace(isMainFrame: true, method: "GET", type: .other))
        XCTAssertTrue(TabWebController.mayReplace(isMainFrame: true, method: nil, type: .linkActivated))
        XCTAssertFalse(TabWebController.mayReplace(isMainFrame: false, method: "GET", type: .other))
        XCTAssertFalse(TabWebController.mayReplace(isMainFrame: nil, method: "GET", type: .linkActivated))
        XCTAssertFalse(TabWebController.mayReplace(isMainFrame: true, method: "POST", type: .formSubmitted))
        XCTAssertFalse(TabWebController.mayReplace(isMainFrame: true, method: "GET", type: .backForward))
        XCTAssertFalse(TabWebController.mayReplace(isMainFrame: true, method: "GET", type: .formResubmitted))
    }
}
