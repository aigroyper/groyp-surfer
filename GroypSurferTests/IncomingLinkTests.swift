import XCTest
@testable import GroypSurfer

/// Links from other apps (Groyp Surfer as the default browser) open as a tab in the window used
/// last, not in a new window.
@MainActor
final class IncomingLinkTests: XCTestCase {
    private func app() -> AppModel {
        AppModel(settings: BrowserSettings(defaults: UserDefaults(suiteName: "groyp.tests.links.\(UUID().uuidString)")!),
                 personalHistory: HistoryStore(), workHistory: HistoryStore(),
                 personalSites: SiteSettingsStore(), workSites: SiteSettingsStore(),
                 document: nil, restore: false, persistsWindows: false)
    }

    private func hosts(_ store: TabStore) -> [String?] { store.tabs.map { $0.displayURL?.host() } }

    func testLinkOpensAsATabInTheWindowUsedLast() {
        let app = app()
        let a = app.claim(requested: .personal)
        let b = app.claim(requested: .work)
        a.newTab(url: URL(string: "https://first.example/")!)
        b.newTab(url: URL(string: "https://second.example/")!)
        app.windowDidBecomeKey(b)
        app.windowDidBecomeKey(a)
        let before = (a.tabs.count, b.tabs.count)
        app.openIncoming(URL(string: "https://link.example/")!)
        XCTAssertEqual(app.stores.count, 2, "no new window")
        XCTAssertEqual(a.tabs.count, before.0 + 1)
        XCTAssertEqual(b.tabs.count, before.1)
        XCTAssertEqual(a.selectedTab?.displayURL?.host(), "link.example")
        XCTAssertEqual(a.ownerProfile, .personal, "the link goes to the profile of the window used last")
    }

    func testLoneNewTabIsReusedForTheLink() {
        let app = app()
        let store = app.claim(requested: .personal)
        XCTAssertTrue(store.tabs.count == 1 && store.tabs[0].isStartPage)
        app.windowDidBecomeKey(store)
        app.openIncoming(URL(string: "https://link.example/")!)
        XCTAssertEqual(hosts(store), ["link.example"], "no blank tab left behind")
    }

    func testLinkSkipsPrivateWindows() {
        let app = app()
        let regular = app.claim(requested: .personal)
        app.windowDidBecomeKey(regular)
        app.openWindow(profile: .private)  // no openHandler in tests: queued, then claimed below
        let priv = app.claim(requested: .private, token: nil)
        app.windowDidBecomeKey(priv)
        let privateTabs = priv.tabs.count
        app.openIncoming(URL(string: "https://link.example/")!)
        XCTAssertEqual(priv.tabs.count, privateTabs, "outside links never land in a private window")
        XCTAssertTrue(hosts(regular).contains("link.example"))
    }

    func testOnlyPrivateWindowsOpenANewRegularWindow() {
        let app = app()
        var opened: [String] = []
        app.openHandler = { opened.append($0) }
        let priv = app.claim(requested: .private)
        app.windowDidBecomeKey(priv)
        app.openIncoming(URL(string: "https://link.example/")!)
        XCTAssertEqual(opened.count, 1)
        XCTAssertEqual(WindowRequest(value: opened.first).profile, priv.ownerProfile)
    }

    func testLinkBeforeAnyWindowOpensInTheFirstWindow() {
        let app = app()
        app.openIncoming(URL(string: "https://early.example/")!)
        XCTAssertTrue(app.stores.isEmpty)
        let store = app.claim(requested: .personal)
        XCTAssertEqual(hosts(store), ["early.example"], "one window, showing the link")
    }

    func testTheSameLinkTwiceAtOnceOpensOnce() {
        // AppKit's delegate and SwiftUI's onOpenURL can both report one click.
        let app = app()
        let store = app.claim(requested: .personal)
        app.windowDidBecomeKey(store)
        let url = URL(string: "https://link.example/")!
        app.openIncoming(url)
        app.openIncoming(url)
        XCTAssertEqual(hosts(store).filter { $0 == "link.example" }.count, 1)
    }

    func testNonWebLinksAreIgnored() {
        let app = app()
        let store = app.claim(requested: .personal)
        app.openIncoming(URL(string: "file:///etc/hosts")!)
        app.openIncoming(URL(string: "javascript:alert(1)")!)
        XCTAssertEqual(store.tabs.count, 1)
    }
}
