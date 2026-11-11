import XCTest
@testable import Parallax

final class SecurityHardeningTests: XCTestCase {
    func testProfilesDoNotShareLogins() {
        var vault = VaultContents()
        vault.upsert(site: "example.com", username: "a", password: "personal")
        vault.upsert(site: "example.com", username: "a", password: "work", profile: "work")
        XCTAssertEqual(vault.logins.count, 2)
        XCTAssertEqual(vault.logins(forSite: "example.com", window: .personal).map(\.password), ["personal"])
        XCTAssertEqual(vault.logins(forSite: "example.com", window: .work).map(\.password), ["work"])
        XCTAssertTrue(vault.logins(forSite: "example.com", window: .private).isEmpty)
        if case .offerUpdate(let existing) = vault.decide(
            LoginCandidate(site: "example.com", username: "a", password: "new"), window: .work) {
            XCTAssertEqual(existing.password, "work")
        } else {
            XCTFail("work window should offer an update of the work login")
        }
    }

    func testOldLoginDecodesAsPersonal() throws {
        let data = Data(#"{"site":"example.com","username":"a","password":"b"}"#.utf8)
        let login = try JSONDecoder().decode(SavedLogin.self, from: data)
        XCTAssertNil(login.profile)
        XCTAssertTrue(login.offered(in: .personal))
        XCTAssertFalse(login.offered(in: .work))
    }

    func testImportDoesNotOverwriteTheOtherProfile() {
        var vault = VaultContents()
        vault.upsert(site: "example.com", username: "a", password: "personal")
        let result = vault.importEntries(
            [LoginCSV.Entry(site: "example.com", username: "a", password: "from-work")],
            skipped: 0,
            profile: "work")
        XCTAssertEqual(result.added, 1)
        XCTAssertEqual(result.updated, 0)
        XCTAssertEqual(vault.logins(forSite: "example.com", window: .personal).map(\.password), ["personal"])
        XCTAssertEqual(vault.logins(forSite: "example.com", window: .work).map(\.password), ["from-work"])
    }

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
        XCTAssertEqual(url?.host(), "www.google.com")
        XCTAssertTrue(url?.query?.contains("cats") == true)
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
        let data = Data(TrackerBlock.rulesJSON.utf8)
        let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        XCTAssertGreaterThan(rows?.count ?? 0, 50)
        XCTAssertFalse(TrackerBlock.rulesJSON.lowercased().contains("twitter"))
        XCTAssertFalse(TrackerBlock.rulesJSON.contains("ads.twitter"))
        XCTAssertEqual(TrackerBlock.ruleIdentifier, "parallax.trackers")
    }

    @MainActor
    func testBlockTrackersDefaultsOn() {
        let defaults = UserDefaults(suiteName: "parallax.tests.trackers.\(UUID().uuidString)")!
        let settings = BrowserSettings(defaults: defaults)
        XCTAssertTrue(settings.blockTrackers)
        settings.blockTrackers = false
        XCTAssertFalse(BrowserSettings(defaults: defaults).blockTrackers)
    }
}
