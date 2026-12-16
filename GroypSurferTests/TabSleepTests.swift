import XCTest
import WebKit
@testable import GroypSurfer

/// Memory Saver: idle background tabs unload and come back on selection.
@MainActor
final class TabSleepTests: XCTestCase {
    private func makeStore() -> TabStore {
        TabStore(session: nil, prompter: ScriptedPrompter(), restore: false)
    }

    /// Puts a page in the tab without the network, then waits for WebKit to finish.
    private func loadPage(_ tab: BrowserTab, path: String) async {
        tab.webView.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        tab.webView.loadHTMLString("<html><head><title>\(path)</title></head><body>\(path)</body></html>",
                                   baseURL: URL(string: "https://example.test/\(path)"))
        for _ in 0..<100 {
            try? await Task.sleep(for: .milliseconds(50))
            if !tab.webView.isLoading, tab.url != nil, !tab.isLoading { break }
        }
    }

    func testIdleBackgroundTabSleepsAndWakesOnSelect() async {
        let store = makeStore()
        let first = store.tabs[0]
        await loadPage(first, path: "one")
        let second = store.newTab(focusAddressBar: false)
        XCTAssertEqual(store.selectedID, second.id)
        XCTAssertTrue(first.canSleep)
        let oldWebView = first.webView

        first.lastActiveAt = Date().addingTimeInterval(-3 * 3600)
        store.settings.sleepTabsAfterMinutes = 60
        store.sleepIdleTabs()

        XCTAssertTrue(first.isAsleep)
        XCTAssertFalse(first.webView === oldWebView, "a sleeping tab drops its web view")
        XCTAssertEqual(first.displayURL?.absoluteString, "https://example.test/one")
        XCTAssertEqual(first.sessionRecord()?.url.absoluteString, "https://example.test/one")

        store.select(first)
        XCTAssertFalse(first.isAsleep)
    }

    func testRecentAndSelectedTabsStayAwake() async {
        let store = makeStore()
        let first = store.tabs[0]
        await loadPage(first, path: "one")
        store.settings.sleepTabsAfterMinutes = 60
        store.sleepIdleTabs(now: Date().addingTimeInterval(10 * 3600))
        XCTAssertFalse(first.isAsleep, "the selected tab never sleeps")

        let second = store.newTab(focusAddressBar: false)
        XCTAssertEqual(store.selectedID, second.id)
        store.sleepIdleTabs()
        XCTAssertFalse(first.isAsleep, "a tab left a moment ago stays loaded")
    }

    func testNeverSettingAndKeepAwakeSites() async {
        let store = makeStore()
        let first = store.tabs[0]
        await loadPage(first, path: "one")
        store.newTab(focusAddressBar: false)
        first.lastActiveAt = .distantPast

        store.settings.sleepTabsAfterMinutes = 0
        store.sleepIdleTabs()
        XCTAssertFalse(first.isAsleep)

        store.settings.sleepTabsAfterMinutes = 15
        store.settings.keepAwakeSites = ["example.test"]
        store.sleepIdleTabs()
        XCTAssertFalse(first.isAsleep)
        store.sleepIdleTabs(force: true)
        XCTAssertFalse(first.isAsleep, "keep-awake sites stay loaded even under memory pressure")

        store.settings.keepAwakeSites = []
        store.sleepIdleTabs()
        XCTAssertTrue(first.isAsleep)
    }

    func testStartPagesAndUnloadedTabsCannotSleep() {
        let store = makeStore()
        XCTAssertFalse(store.tabs[0].canSleep)
        let pending = BrowserTab(pendingURL: URL(string: "https://example.test/later"), host: store)
        XCTAssertFalse(pending.canSleep)
    }

    func testKeepAwakeSiteKeyParsing() {
        XCTAssertEqual(PerformanceSettings.siteKey("https://www.Example.com/path"), "example.com")
        XCTAssertEqual(PerformanceSettings.siteKey("music.youtube.com"), "music.youtube.com")
        XCTAssertNil(PerformanceSettings.siteKey("not a site"))
        XCTAssertNil(PerformanceSettings.siteKey(""))
    }
}
