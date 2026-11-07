import XCTest
import WebKit
@testable import Parallax

/// Tab lifecycle tests. These create real WKWebViews (hosted in the app) but use
/// restored/pending tabs, which don't touch the network until activated.
@MainActor
final class TabStoreTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "parallax.tests.tabs"

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    private func makeStore(restoring urls: [String] = [], selected: Int = 0) -> TabStore {
        let session = SessionStore(defaults: defaults)
        if !urls.isEmpty {
            session.save(SessionSnapshot(tabs: urls.map { .init(url: URL(string: $0)!, title: $0) }, selectedIndex: selected))
        }
        return TabStore(session: session, prompter: ScriptedPrompter(), restore: !urls.isEmpty)
    }

    func testStartsWithOneStartPageTab() {
        let store = makeStore()
        XCTAssertEqual(store.tabs.count, 1)
        XCTAssertTrue(store.selectedTab?.isStartPage ?? false)
    }

    func testEachTabHasItsOwnWebViewAndSharedPersistentDataStore() {
        let store = makeStore()
        let a = store.tabs[0]
        let b = store.newTab()
        XCTAssertFalse(a.webView === b.webView)
        XCTAssertTrue(a.webView.configuration.websiteDataStore.isPersistent)
        XCTAssertTrue(a.webView.configuration.websiteDataStore === b.webView.configuration.websiteDataStore)
        XCTAssertTrue(a.webView.configuration.websiteDataStore === WKWebsiteDataStore.default())
    }

    func testNoCustomUserAgentAndKnownPageScripts() {
        let tab = makeStore().tabs[0]
        XCTAssertTrue((tab.webView.customUserAgent ?? "").isEmpty)
        let suffix = tab.webView.configuration.applicationNameForUserAgent ?? ""
        XCTAssertTrue(suffix.hasPrefix("Version/"))
        XCTAssertTrue(suffix.contains("Safari/605.1.15"))
        XCTAssertTrue(suffix.hasSuffix("Parallax/0.1"))
        // Password manager (isolated world) and the YouTube ad blocker (page world). Both default on.
        let sources = Set(tab.webView.configuration.userContentController.userScripts.map(\.source))
        XCTAssertEqual(sources, [PasswordBridge.pageScript, YouTubeAdBlock.pageSource, PrimeVideoAdBlock.pageSource, ViewportMetrics.pageSource])
    }

    func testNewTabSelectsIt() {
        let store = makeStore()
        let t = store.newTab()
        XCTAssertEqual(store.tabs.count, 2)
        XCTAssertEqual(store.selectedID, t.id)
    }

    func testRestoreIsLazyAndSwitchingNeverReloads() {
        let store = makeStore(restoring: ["https://a.example/", "https://b.example/", "https://c.example/"], selected: 1)
        XCTAssertEqual(store.tabs.count, 3)
        XCTAssertEqual(store.selectedIndex, 1)
        // Only the selected restored tab has loaded.
        XCTAssertEqual(store.tabs.map(\.loadRequestCount), [0, 1, 0])
        XCTAssertEqual(store.tabs[0].displayURL?.absoluteString, "https://a.example/")

        store.select(index: 0)
        XCTAssertEqual(store.tabs.map(\.loadRequestCount), [1, 1, 0])
        let webViews = store.tabs.map(\.webView)

        // Switching back and forth repeatedly doesn't reload anything or swap web views.
        for _ in 0..<5 { store.select(index: 1); store.select(index: 0) }
        XCTAssertEqual(store.tabs.map(\.loadRequestCount), [1, 1, 0])
        XCTAssertTrue(zip(webViews, store.tabs.map(\.webView)).allSatisfy { $0 === $1 })
    }

    func testCloseSelectsRightNeighborThenLeft() {
        let store = makeStore(restoring: ["https://a.example/", "https://b.example/", "https://c.example/"], selected: 1)
        let (a, _, c) = (store.tabs[0], store.tabs[1], store.tabs[2])
        store.closeSelected()
        XCTAssertEqual(store.selectedID, c.id)
        store.closeSelected()
        XCTAssertEqual(store.selectedID, a.id)
        XCTAssertEqual(store.tabs.count, 1)
    }

    func testClosingNonSelectedTabKeepsSelection() {
        let store = makeStore(restoring: ["https://a.example/", "https://b.example/"], selected: 0)
        let a = store.tabs[0]
        store.closeTab(store.tabs[1])
        XCTAssertEqual(store.selectedID, a.id)
    }

    func testClosingLastTabLeavesFreshStartPage() {
        let store = makeStore(restoring: ["https://a.example/"])
        let old = store.tabs[0]
        store.closeSelected()
        XCTAssertEqual(store.tabs.count, 1)
        XCTAssertNotEqual(store.tabs[0].id, old.id)
        XCTAssertTrue(store.tabs[0].isStartPage)
        XCTAssertNil(old.webView.navigationDelegate, "closed tab should be torn down")
    }

    func testClosingLastStartPageQuits() {
        let store = makeStore(restoring: ["https://a.example/"])
        var quits = 0
        store.onCloseLastStartPage = { quits += 1 }
        store.closeSelected() // last real tab → fresh start page, no quit
        XCTAssertEqual(quits, 0)
        XCTAssertTrue(store.tabs[0].isStartPage)
        store.newTab()
        store.closeSelected() // one start page still left → no quit
        XCTAssertEqual(quits, 0)
        store.closeSelected() // the only tab is a start page → quit
        XCTAssertEqual(quits, 1)
    }

    func testReopenClosedTabsInLIFOOrderAtOriginalPosition() {
        let store = makeStore(restoring: ["https://a.example/", "https://b.example/", "https://c.example/"], selected: 0)
        store.closeTab(store.tabs[1]) // b
        store.closeTab(store.tabs[1]) // c
        XCTAssertEqual(store.closedTabs.map(\.url.absoluteString), ["https://b.example/", "https://c.example/"])

        store.reopenLastClosed()
        XCTAssertEqual(store.selectedTab?.displayURL?.absoluteString, "https://c.example/")
        store.reopenLastClosed()
        XCTAssertEqual(store.tabs.map { $0.displayURL?.absoluteString ?? "" },
                       ["https://a.example/", "https://b.example/", "https://c.example/"])
        XCTAssertTrue(store.closedTabs.isEmpty)
        store.reopenLastClosed() // no-op
        XCTAssertEqual(store.tabs.count, 3)
    }

    func testStartPageTabsAreNotRecordedAsClosed() {
        let store = makeStore()
        store.newTab()
        store.closeSelected()
        XCTAssertTrue(store.closedTabs.isEmpty)
    }

    func testClosedTabStackIsBounded() {
        let store = makeStore(restoring: (0..<30).map { "https://t\($0).example/" })
        for _ in 0..<30 { store.closeSelected() }
        XCTAssertEqual(store.closedTabs.count, TabStore.maxClosedTabs)
    }

    func testNextPreviousAndNumberedSelectionWrap() {
        let store = makeStore(restoring: ["https://a.example/", "https://b.example/", "https://c.example/"])
        store.selectPrevious()
        XCTAssertEqual(store.selectedIndex, 2)
        store.selectNext()
        XCTAssertEqual(store.selectedIndex, 0)
        store.selectNumbered(2)
        XCTAssertEqual(store.selectedIndex, 1)
        store.selectNumbered(9)
        XCTAssertEqual(store.selectedIndex, 2)
        store.selectNumbered(7) // out of range: unchanged
        XCTAssertEqual(store.selectedIndex, 2)
    }

    func testSnapshotPersistsOnlyWebURLsAndSelection() {
        let store = makeStore(restoring: ["https://a.example/", "https://user:pw@b.example/secret"], selected: 1)
        store.newTab() // start page: not persisted
        store.select(index: 1)
        let snap = store.snapshot()
        XCTAssertEqual(snap.tabs.map(\.url.absoluteString), ["https://a.example/", "https://b.example/secret"])
        XCTAssertEqual(snap.selectedIndex, 1)
    }

    func testSessionSurvivesRelaunch() {
        let first = makeStore(restoring: ["https://a.example/", "https://b.example/"], selected: 1)
        first.saveNow()
        let second = TabStore(session: SessionStore(defaults: defaults), prompter: ScriptedPrompter(), restore: true)
        XCTAssertEqual(second.tabs.map { $0.displayURL?.absoluteString ?? "" }, ["https://a.example/", "https://b.example/"])
        XCTAssertEqual(second.selectedIndex, 1)
    }

    func testSubmitAddressRoutesToURLGrokOrRejection() {
        let store = makeStore()
        let tab = store.tabs[0]

        XCTAssertEqual(store.submitAddress("javascript:alert(1)"), .rejected("javascript: addresses are blocked for your safety."))
        XCTAssertEqual(tab.loadRequestCount, 0, "rejected input must not navigate")
        XCTAssertNotNil(store.notice)

        store.submitAddress("example.com")
        XCTAssertEqual(tab.displayURL?.absoluteString, "https://example.com/")

        let before = tab.loadRequestCount
        XCTAssertEqual(store.submitAddress("what is a monad?"), .prompt("what is a monad?"))
        XCTAssertEqual(tab.loadRequestCount, before, "a question must not navigate the current tab")
        XCTAssertEqual(tab.displayURL?.absoluteString, "https://example.com/")
    }

    func testAskGrokSendsURLLookingTextAsPrompt() async {
        let store = makeStore()
        let result = await store.askInPanel("example.com", includePage: false)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertTrue(store.settings.grokPanelOpen)
        XCTAssertNotEqual(store.tabs[0].displayURL?.host(), "example.com")
        let method = result["method"] as? String
        if method == "url" {
            XCTAssertTrue((result["url"] as? String ?? "").contains("q=example.com"))
        } else {
            XCTAssertEqual(method, "composer")
        }
    }

    func testStartPageShortcutsTargetTheRightSites() {
        let hosts = StartShortcut.defaults.map { $0.url.host() ?? "" }
        XCTAssertEqual(hosts, ["x.com", "www.youtube.com", "www.amazon.com"])
        XCTAssertTrue(StartShortcut.defaults.allSatisfy { $0.url.scheme == "https" })
    }

    func testElementFullscreenIsEnabled() {
        let webView = WebViewFactory.makeWebView(configuration: nil)
        XCTAssertTrue(webView.configuration.preferences.isElementFullscreenEnabled)
        let given = WKWebViewConfiguration()
        given.preferences.isElementFullscreenEnabled = false
        let popup = WebViewFactory.makeWebView(configuration: given)
        XCTAssertTrue(popup.configuration.preferences.isElementFullscreenEnabled)
    }

    func testPopupTabIsInsertedAfterOpenerAndUsesGivenConfiguration() {
        let store = makeStore(restoring: ["https://a.example/", "https://b.example/"])
        let opener = store.tabs[0]
        let config = WebViewFactory.makeConfiguration()
        let popup = store.openPopupTab(configuration: config, from: opener, initialURL: URL(string: "https://p.example/"))
        XCTAssertEqual(store.tabs.firstIndex { $0.id == popup.id }, 1)
        XCTAssertEqual(store.selectedID, popup.id)
        XCTAssertFalse(popup.isStartPage)
        XCTAssertEqual(popup.loadRequestCount, 0, "WebKit performs the popup's load itself")
    }
}
