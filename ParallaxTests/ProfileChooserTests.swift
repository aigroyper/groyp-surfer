import XCTest
@testable import Parallax

@MainActor
final class ProfileChooserTests: XCTestCase {
    private let a = URL(string: "https://a.example/")!
    private let b = URL(string: "https://b.example/")!

    private func app() -> AppModel {
        let document = SessionDocument(windows: [
            .init(profile: "personal", tabs: [.init(url: a, title: "A")], selectedIndex: 0),
            .init(profile: "work", tabs: [.init(url: b, title: "B")], selectedIndex: 0),
        ])
        return AppModel(settings: BrowserSettings(defaults: UserDefaults(suiteName: "parallax.tests.chooser.\(UUID().uuidString)")!),
                        personalHistory: HistoryStore(), workHistory: HistoryStore(),
                        personalSites: SiteSettingsStore(), workSites: SiteSettingsStore(),
                        document: document, restore: true, persistsWindows: false)
    }

    func testChooserOnlyWithMoreThanOneProfileAndTheToggleOn() {
        let defaults = UserDefaults(suiteName: "parallax.tests.chooser.\(UUID().uuidString)")!
        let two = ProfileStore(profiles: ProfileStore.standardSeed(), preferences: defaults)
        XCTAssertTrue(two.showsChooserOnStartup, "On until turned off, as in Chrome")
        XCTAssertTrue(two.opensChooserAtLaunch)
        two.showsChooserOnStartup = false
        XCTAssertFalse(two.opensChooserAtLaunch)
        XCTAssertFalse(ProfileStore(profiles: ProfileStore.standardSeed(), preferences: defaults).showsChooserOnStartup,
                       "The choice is saved")
        let one = ProfileStore(profiles: [ProfileStore.standardSeed()[0]])
        XCTAssertFalse(one.opensChooserAtLaunch)
    }

    func testPickingAProfileRestoresOnlyItsWindows() {
        let app = app()
        let profile = app.chooseProfile(.work)
        XCTAssertFalse(app.isChoosingProfile)
        let store = app.claim(requested: profile)
        XCTAssertEqual(store.profile, .work)
        XCTAssertEqual(store.tabs.first?.displayURL, b)
        // Personal's window waits for Personal and stays in the session file.
        let saved = app.sessionWindows()
        XCTAssertEqual(saved.map(\.profile), ["work", "personal"])
        XCTAssertEqual(saved.last?.tabs.first?.url, a)
    }

    func testPrivatePickKeepsEverySavedWindow() {
        let app = app()
        let store = app.claim(requested: app.chooseProfile(.private))
        XCTAssertEqual(store.profile, .private)
        XCTAssertEqual(Set(app.sessionWindows().map(\.profile)), ["personal", "work"])
    }

    func testDeletingAProfileDropsItsHeldBackWindows() {
        let app = app()
        _ = app.claim(requested: app.chooseProfile(.personal))
        XCTAssertTrue(app.deleteProfile(.work))
        XCTAssertEqual(app.sessionWindows().map(\.profile), ["personal"])
    }
}
