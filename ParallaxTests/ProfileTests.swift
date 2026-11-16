import XCTest
import WebKit
@testable import Parallax

@MainActor
final class ProfileStoreTests: XCTestCase {
    private func tempFile() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("parallax-profiles-\(UUID().uuidString).json")
    }

    func testCreateRenameRecolorAndReload() throws {
        let url = tempFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let store = ProfileStore(profiles: ProfileStore.standardSeed(), fileURL: url)
        let made = store.create(name: "  School  ")
        XCTAssertEqual(made.name, "School")
        XCTAssertNotNil(UUID(uuidString: made.id.rawValue), "new profiles get a UUID id")
        XCTAssertNotNil(made.id.dataStoreIdentifier)
        store.rename(made.id, to: "Uni")
        store.rename(made.id, to: "   ")
        store.recolor(made.id, to: .pink)

        let data = try Data(contentsOf: url)
        let reloaded = ProfileStore(profiles: try JSONDecoder().decode([ProfileInfo].self, from: data))
        XCTAssertEqual(reloaded.profiles.map(\.name), ["Personal", "Work", "Uni"], "a blank rename keeps the name")
        XCTAssertEqual(reloaded.info(for: made.id)?.color, .pink)
    }

    func testBlankNameGetsNumberedDefault() {
        let store = ProfileStore(profiles: ProfileStore.standardSeed())
        XCTAssertEqual(store.create(name: "").name, "Profile 3")
        XCTAssertEqual(store.create(name: "").name, "Profile 4")
    }

    func testLastProfileStays() {
        let store = ProfileStore(profiles: ProfileStore.standardSeed())
        XCTAssertTrue(store.remove(.work))
        XCTAssertFalse(store.remove(.personal))
        XCTAssertEqual(store.profiles.map(\.id), [.personal])
    }

    func testResolveFallsBackToDefault() {
        let store = ProfileStore(profiles: ProfileStore.standardSeed())
        XCTAssertEqual(store.resolve(.work), .work)
        XCTAssertEqual(store.resolve(.private), .private)
        XCTAssertEqual(store.resolve(BrowserProfile(rawValue: "gone")!), .personal)
        store.remove(.personal)
        XCTAssertEqual(store.defaultProfile, .work, "the first profile left is the default")
    }

    func testInitials() {
        XCTAssertEqual(ProfileInfo(id: .personal, name: "Side project", color: .blue, created: .now).initials, "SP")
        XCTAssertEqual(ProfileInfo(id: .personal, name: "work", color: .blue, created: .now).initials, "W")
    }
}

final class BrowserProfileTests: XCTestCase {
    func testLegacyIdsKeepTheirStoresAndFiles() {
        XCTAssertNil(BrowserProfile.personal.dataStoreIdentifier, "Personal stays on WebKit's default store")
        XCTAssertEqual(BrowserProfile.work.dataStoreIdentifier, BrowserProfile.workIdentifier)
        XCTAssertEqual(BrowserProfile.personal.dataFile("history").lastPathComponent, "history-personal.json")
        XCTAssertEqual(BrowserProfile.work.dataFile("bookmarks").lastPathComponent, "bookmarks-work.json")
        XCTAssertNil(BrowserProfile.personal.defaultsSuiteName, "Personal keeps the standard defaults")
        XCTAssertNotNil(BrowserProfile.work.defaultsSuiteName)

        let made = BrowserProfile.make()
        XCTAssertEqual(made.dataFile("history").deletingLastPathComponent().lastPathComponent, made.rawValue)
        XCTAssertEqual(made.dataFile("history").lastPathComponent, "history.json")
    }

    func testCodesAsPlainString() throws {
        let data = try JSONEncoder().encode([BrowserProfile.work])
        XCTAssertEqual(String(data: data, encoding: .utf8), "[\"work\"]")
        XCTAssertEqual(try JSONDecoder().decode([BrowserProfile].self, from: data), [.work])
        XCTAssertNil(BrowserProfile(rawValue: "  "))
    }
}

@MainActor
final class ProfileAppTests: XCTestCase {
    private var made: [BrowserProfile] = []

    override func tearDown() {
        // New profiles in tests get real WebKit stores. Remove them once their tabs are gone.
        for profile in made {
            if let id = profile.dataStoreIdentifier { WKWebsiteDataStore.remove(forIdentifier: id) { _ in } }
        }
        made = []
        super.tearDown()
    }

    private func app() -> AppModel {
        AppModel(settings: BrowserSettings(defaults: UserDefaults(suiteName: "parallax.tests.profiles.\(UUID().uuidString)")!),
                 personalHistory: HistoryStore(), workHistory: HistoryStore(),
                 personalSites: SiteSettingsStore(), workSites: SiteSettingsStore(),
                 document: nil, restore: false, persistsWindows: false)
    }

    private func newProfile(_ app: AppModel, _ name: String) -> BrowserProfile {
        let id = app.createProfile(name: name, openWindow: false).id
        made.append(id)
        return id
    }

    func testNewProfileKeepsItsOwnData() {
        let app = app()
        let school = newProfile(app, "School")
        let personal = app.claim(requested: .personal)
        let window = app.claim(requested: school)
        XCTAssertEqual(window.profile, school)
        XCTAssertEqual(window.dataStore.identifier, school.dataStoreIdentifier)
        XCTAssertFalse(window.dataStore === personal.dataStore)

        window.recordVisit(url: URL(string: "https://school.example/")!, title: "School")
        XCTAssertEqual(window.history?.entries.map(\.url.host), ["school.example"])
        XCTAssertTrue(personal.history?.entries.isEmpty ?? false, "history stays in its profile")
        XCTAssertFalse(window.history === personal.history)
        XCTAssertFalse(window.bookmarks === personal.bookmarks)
        XCTAssertFalse(window.siteSettings === personal.siteSettings)
    }

    func testSettingsAndThemeArePerProfileButAssistantSetupIsShared() {
        let app = app()
        let school = newProfile(app, "School")
        let personal = app.claim(requested: .personal)
        let window = app.claim(requested: school)
        XCTAssertFalse(window.settings === personal.settings)

        window.settings.searchEngine = .google
        XCTAssertNotEqual(personal.settings.searchEngine, .google, "search engine is per profile")
        window.settings.blockTrackers = false
        XCTAssertTrue(personal.settings.blockTrackers)

        personal.settings.appearance = .dark
        window.settings.appearance = .light
        XCTAssertEqual(personal.settings.appearance, .dark, "light or dark is per profile")
        window.settings.readerFontSize = 26
        XCTAssertNotEqual(personal.settings.readerFontSize, 26, "reader text size is per profile")
        XCTAssertFalse(window.settings.theme === personal.settings.theme)
        window.settings.theme.update { $0.cornerRadius = 22 }
        XCTAssertNotEqual(personal.settings.theme.spec.cornerRadius, 22, "the theme is per profile")
        personal.settings.assistantPreamble = "Shared note"
        XCTAssertEqual(window.settings.assistantPreamble, "Shared note", "assistant setup is app-wide")
    }

    func testWindowsOfOneProfileShareDownloadsAndSettings() {
        let app = app()
        let school = newProfile(app, "School")
        let a = app.claim(requested: school)
        let b = app.claim(requested: school)
        let personal = app.claim(requested: .personal)
        XCTAssertTrue(a.downloads === b.downloads, "one downloads list per profile")
        XCTAssertFalse(a.downloads === personal.downloads)
        XCTAssertTrue(a.settings === b.settings)
        XCTAssertTrue(a.history === b.history)
    }

    func testPrivateWindowBorrowsTheKeyProfilesSettings() {
        let app = app()
        let school = newProfile(app, "School")
        let window = app.claim(requested: school)
        app.windowDidBecomeKey(window)
        window.settings.searchEngine = .google
        app.openWindow(profile: .private)
        let priv = app.stores.last!
        XCTAssertEqual(priv.profile, .private)
        XCTAssertEqual(priv.ownerProfile, school)
        XCTAssertTrue(priv.settings === window.settings)
        XCTAssertFalse(priv.dataStore.isPersistent)
        XCTAssertNil(priv.history)
        XCTAssertFalse(priv.downloads === window.downloads, "private downloads stay with the private window")
    }

    func testWindowThemeFollowsItsProfile() {
        let app = app()
        let school = newProfile(app, "School")
        let personal = app.claim(requested: .personal)
        let window = app.claim(requested: school)
        app.windowDidBecomeKey(window)
        XCTAssertTrue(app.theme(forWindowValue: school.rawValue) === window.settings.theme)
        XCTAssertTrue(app.theme(forWindowValue: BrowserProfile.personal.rawValue) === personal.settings.theme)
        XCTAssertTrue(app.theme(forWindowValue: BrowserProfile.private.rawValue) === window.settings.theme,
                      "a private window takes the theme of the profile in front")
    }

    func testDeleteClosesItsWindowsAndKeepsTheLastProfile() {
        let app = app()
        let school = newProfile(app, "School")
        _ = app.claim(requested: .personal)
        let window = app.claim(requested: school)
        app.windowDidBecomeKey(window)
        app.openWindow(profile: .private)
        XCTAssertEqual(app.windowCount(of: school), 2, "its private window counts too")

        XCTAssertTrue(app.deleteProfile(school))
        XCTAssertFalse(app.profiles.contains(school))
        XCTAssertEqual(app.windowCount(of: school), 0)
        XCTAssertEqual(app.stores.map(\.profile), [.personal])

        XCTAssertTrue(app.deleteProfile(.work))
        XCTAssertFalse(app.deleteProfile(.personal), "the last profile can't be deleted")
        XCTAssertFalse(app.deleteProfile(.private))
    }

    func testDeletingTheOnlyOpenProfileOpensAnotherWindow() {
        let app = app()
        let school = newProfile(app, "School")
        _ = app.claim(requested: school)
        XCTAssertTrue(app.deleteProfile(school))
        XCTAssertEqual(app.stores.map(\.profile), [.personal])
    }

    func testUnknownProfileOpensInTheDefault() {
        let app = app()
        let store = app.claim(requested: BrowserProfile(rawValue: "deleted-long-ago")!)
        XCTAssertEqual(store.profile, .personal)
    }

    func testRestoredWindowOfDeletedProfileOpensInDefault() {
        let tabs = [SessionSnapshot.Tab(url: URL(string: "https://a.example/")!, title: "A")]
        let app = AppModel(settings: BrowserSettings(defaults: UserDefaults(suiteName: "parallax.tests.profiles.\(UUID().uuidString)")!),
                           personalHistory: HistoryStore(), workHistory: HistoryStore(),
                           personalSites: SiteSettingsStore(), workSites: SiteSettingsStore(),
                           document: SessionDocument(windows: [.init(profile: "gone", tabs: tabs, selectedIndex: 0)]),
                           restore: true, persistsWindows: false)
        let store = app.claim(requested: .work)
        XCTAssertEqual(store.profile, .personal)
        XCTAssertEqual(store.tabs.first?.displayURL?.host, "a.example")
    }
}
