import XCTest
import WebKit
@testable import Parallax

/// Hidden tabs: off the strip, still running, back on request. Restored tabs stay pending,
/// so nothing here touches the network.
@MainActor
final class HiddenTabsTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "parallax.tests.hidden-tabs"

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    private func makeStore(_ urls: [String], selected: Int = 0, hidden: Set<Int> = []) -> TabStore {
        let session = SessionStore(defaults: defaults)
        let tabs = urls.enumerated().map { i, url in
            SessionSnapshot.Tab(url: URL(string: url)!, title: url, hidden: hidden.contains(i))
        }
        session.save(SessionSnapshot(tabs: tabs, selectedIndex: selected))
        return TabStore(session: session, prompter: ScriptedPrompter(), restore: true)
    }

    private let abc = ["https://a.example/", "https://b.example/", "https://c.example/"]

    func testHidingTheSelectedTabSelectsItsRightNeighborAndLeavesTheStrip() {
        let store = makeStore(abc, selected: 1)
        let (a, b, c) = (store.tabs[0], store.tabs[1], store.tabs[2])
        let webView = b.webView
        store.hideTab(b)

        XCTAssertTrue(b.isHiddenFromStrip)
        XCTAssertEqual(store.selectedID, c.id)
        XCTAssertEqual(store.visibleTabs.map(\.id), [a.id, c.id])
        XCTAssertEqual(store.hiddenTabs.map(\.id), [b.id])
        XCTAssertFalse(store.stripItems.contains { if case .tab(let t) = $0 { t.id == b.id } else { false } })
        XCTAssertTrue(store.tabs.contains { $0.id == b.id }, "a hidden tab stays in the window")
        XCTAssertTrue(b.webView === webView, "hiding keeps the live web view")
        XCTAssertNotNil(b.webView.navigationDelegate, "a hidden tab is not torn down")
    }

    func testHidingTheLastTabOnTheRightSelectsTheLeftNeighbor() {
        let store = makeStore(abc, selected: 2)
        store.hideTab(store.tabs[2])
        XCTAssertEqual(store.selectedID, store.tabs[1].id)
    }

    func testHidingTheOnlyShownTabLeavesANewTab() {
        let store = makeStore(["https://a.example/"])
        let a = store.tabs[0]
        var closes = 0
        store.onCloseLastTab = { closes += 1 }
        store.hideTab(a)
        XCTAssertEqual(closes, 0)
        XCTAssertEqual(store.tabs.count, 2)
        XCTAssertTrue(store.selectedTab?.isStartPage == true)
        XCTAssertFalse(store.selectedTab?.isHiddenFromStrip ?? true)
    }

    func testUnhideReturnsTheTabToTheEndOfTheStripAndSelectsIt() {
        let store = makeStore(abc)
        let (a, b, c) = (store.tabs[0], store.tabs[1], store.tabs[2])
        store.hideTab(b)
        store.isHiddenTabsVisible = true
        store.unhideTab(b)
        XCTAssertFalse(b.isHiddenFromStrip)
        XCTAssertEqual(store.selectedID, b.id)
        XCTAssertEqual(store.tabs.map(\.id), [a.id, c.id, b.id])
        XCTAssertFalse(store.isHiddenTabsVisible, "picking a tab closes the list")
    }

    func testSelectingAHiddenTabFromSearchBringsItBack() {
        let store = makeStore(abc)
        let b = store.tabs[1]
        store.hideTab(b)
        let hit = store.tabSearchHits().first { $0.tab.id == b.id }
        XCTAssertNotNil(hit, "tab search still finds hidden tabs")
        store.selectSearchHit(hit!)
        XCTAssertFalse(b.isHiddenFromStrip)
        XCTAssertEqual(store.selectedID, b.id)
    }

    func testShowAllKeepsTheSelectionAndOrder() {
        let store = makeStore(abc + ["https://d.example/"])
        let (a, b, c, d) = (store.tabs[0], store.tabs[1], store.tabs[2], store.tabs[3])
        store.hideTab(b)
        store.hideTab(c)
        store.unhideAllTabs()
        XCTAssertTrue(store.hiddenTabs.isEmpty)
        XCTAssertEqual(store.selectedID, a.id)
        XCTAssertEqual(store.tabs.map(\.id), [a.id, d.id, b.id, c.id])
    }

    func testClosingAHiddenTabCanBeReopened() {
        let store = makeStore(abc)
        let b = store.tabs[1]
        store.hideTab(b)
        store.closeHiddenTab(b)
        XCTAssertFalse(store.tabs.contains { $0.id == b.id })
        XCTAssertEqual(store.closedTabs.last?.url.absoluteString, "https://b.example/")
        XCTAssertEqual(store.selectedID, store.tabs[0].id)
    }

    func testClosingTheLastShownTabKeepsTheWindowForHiddenTabs() {
        let store = makeStore(["https://a.example/", "https://b.example/"])
        let (a, b) = (store.tabs[0], store.tabs[1])
        var closes = 0
        store.onCloseLastTab = { closes += 1 }
        store.hideTab(b)
        store.closeTab(a)
        XCTAssertEqual(closes, 0)
        XCTAssertTrue(b.isHiddenFromStrip, "the hidden tab keeps running")
        XCTAssertTrue(store.selectedTab?.isStartPage == true)
    }

    func testHiddenTabsAreSkippedByNextPreviousAndNumbers() {
        let store = makeStore(abc)
        let (a, b, c) = (store.tabs[0], store.tabs[1], store.tabs[2])
        store.hideTab(b)
        store.selectNext()
        XCTAssertEqual(store.selectedID, c.id)
        store.selectNext()
        XCTAssertEqual(store.selectedID, a.id)
        store.selectPrevious()
        XCTAssertEqual(store.selectedID, c.id)
        store.selectNumbered(2)
        XCTAssertEqual(store.selectedID, c.id)
        store.selectNumbered(9)
        XCTAssertEqual(store.selectedID, c.id)
        XCTAssertTrue(b.isHiddenFromStrip)
    }

    func testCloseOtherTabsLeavesHiddenTabs() {
        let store = makeStore(abc)
        let (a, b) = (store.tabs[0], store.tabs[1])
        store.hideTab(b)
        store.closeOtherTabs(keeping: a)
        XCTAssertEqual(store.tabs.map(\.id), [a.id, b.id])
    }

    func testHiddenTabsNeverSleep() {
        let store = makeStore(abc)
        let b = store.tabs[1]
        store.hideTab(b)
        XCTAssertFalse(store.mayAutoSleep(b))
    }

    func testHidingAGroupedTabLeavesTheGroup() {
        let store = makeStore(abc)
        let (a, b) = (store.tabs[0], store.tabs[1])
        let group = store.addToNewGroup(a)!
        store.addTab(b, to: group.id)
        store.hideTab(b)
        XCTAssertNil(b.groupID)
        XCTAssertEqual(store.tabs(in: group.id).map(\.id), [a.id])
        store.hideTab(a)
        XCTAssertTrue(store.groups.isEmpty, "a group with no tabs left on the strip goes away")
    }

    func testPinnedTabComesBackAmongThePins() {
        let store = makeStore(abc)
        let (a, b, c) = (store.tabs[0], store.tabs[1], store.tabs[2])
        store.togglePin(c)
        XCTAssertEqual(store.tabs.map(\.id), [c.id, a.id, b.id])
        store.hideTab(c)
        store.unhideTab(c)
        XCTAssertTrue(c.isPinned)
        XCTAssertEqual(store.tabs.map(\.id), [c.id, a.id, b.id])
    }

    func testHiddenTabsSurviveSessionRestore() {
        let store = makeStore(abc)
        store.hideTab(store.tabs[1])
        let snap = store.snapshot()
        XCTAssertEqual(snap.tabs.map(\.hidden), [false, true, false])

        let session = SessionStore(defaults: defaults)
        session.save(snap)
        XCTAssertEqual(session.load()?.tabs.map(\.hidden), [false, true, false])
        let restored = TabStore(session: session, prompter: ScriptedPrompter(), restore: true)
        XCTAssertEqual(restored.hiddenTabs.map { $0.displayURL?.absoluteString }, ["https://b.example/"])
        XCTAssertEqual(restored.hiddenTabs.first?.loadRequestCount, 0, "a restored hidden tab loads when shown")
    }

    func testRestoringWithTheSelectionOnAHiddenTabSelectsAShownOne() {
        let store = makeStore(abc, selected: 1, hidden: [1])
        XCTAssertEqual(store.selectedID, store.tabs[0].id)
        let onlyHidden = makeStore(["https://a.example/"], hidden: [0])
        XCTAssertEqual(onlyHidden.tabs.count, 2)
        XCTAssertTrue(onlyHidden.selectedTab?.isStartPage == true)
    }

    func testOlderSessionsWithoutTheFlagDecodeAsShown() throws {
        let json = #"{"tabs":[{"url":"https://a.example/","title":"A","pinned":false,"trail":[],"trailIndex":0}],"selectedIndex":0}"#
        let snap = try JSONDecoder().decode(SessionSnapshot.self, from: Data(json.utf8))
        XCTAssertEqual(snap.tabs.first?.hidden, false)
        let encoded = String(decoding: try JSONEncoder().encode(snap), as: UTF8.self)
        XCTAssertFalse(encoded.contains("hidden"), "shown tabs don't write the flag")
    }

    func testHideButtonHitTestHasSlack() {
        let store = makeStore(abc)
        XCTAssertFalse(store.isOverHideButton(windowPoint: CGPoint(x: 10, y: 10)), "no frame yet")
        store.hideButtonFrame = CGRect(x: 900, y: 6, width: 28, height: 28)
        XCTAssertTrue(store.isOverHideButton(windowPoint: CGPoint(x: 914, y: 20)))
        XCTAssertTrue(store.isOverHideButton(windowPoint: CGPoint(x: 896, y: 20)))
        XCTAssertFalse(store.isOverHideButton(windowPoint: CGPoint(x: 880, y: 20)))
    }
}
