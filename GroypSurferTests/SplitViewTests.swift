import XCTest
import WebKit
@testable import GroypSurfer

/// Split View: two to four tabs side by side. Restored tabs stay pending, so nothing here
/// touches the network.
@MainActor
final class SplitViewTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "groyp.tests.split-view"

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    private func makeStore(_ urls: [String], selected: Int = 0, tabs edit: ((inout [SessionSnapshot.Tab]) -> Void)? = nil) -> TabStore {
        let session = SessionStore(defaults: defaults)
        var tabs = urls.map { SessionSnapshot.Tab(url: URL(string: $0)!, title: $0) }
        edit?(&tabs)
        session.save(SessionSnapshot(tabs: tabs, selectedIndex: selected))
        return TabStore(session: session, prompter: ScriptedPrompter(), restore: true)
    }

    private let abcd = ["https://a.example/", "https://b.example/", "https://c.example/", "https://d.example/"]

    // MARK: Model

    func testSharesAreEvenUntilADividerMoves() {
        let ids = [UUID(), UUID(), UUID()]
        var split = TabSplit(tabIDs: ids)
        XCTAssertEqual(split.shares(ids), [1 / 3, 1 / 3, 1 / 3])
        split.moveDivider(after: 0, by: 0.1, ordered: ids)
        let shares = split.shares(ids)
        XCTAssertEqual(shares[0], 1 / 3 + 0.1, accuracy: 0.0001)
        XCTAssertEqual(shares[1], 1 / 3 - 0.1, accuracy: 0.0001)
        XCTAssertEqual(shares[2], 1 / 3, accuracy: 0.0001, "only the two panes beside the divider change")
        split.equalize()
        XCTAssertEqual(split.shares(ids)[0], 1 / 3, accuracy: 0.0001)
    }

    func testADividerStopsAtTheNarrowestPane() {
        let ids = [UUID(), UUID()]
        var split = TabSplit(tabIDs: ids)
        split.moveDivider(after: 0, by: -0.9, ordered: ids)
        XCTAssertEqual(split.shares(ids)[0], TabSplit.minShare, accuracy: 0.0001)
        split.moveDivider(after: 0, by: 2, ordered: ids)
        XCTAssertEqual(split.shares(ids)[1], TabSplit.minShare, accuracy: 0.0001)
    }

    func testASplitHoldsFourPanes() {
        var split = TabSplit(tabIDs: [UUID(), UUID()])
        split.add(UUID())
        split.add(UUID())
        XCTAssertTrue(split.isFull)
        split.add(UUID())
        XCTAssertEqual(split.tabIDs.count, TabSplit.maxPanes)
    }

    // MARK: Making a split

    func testNewSplitViewAddsANewTabBesideTheSelectedOne() {
        let store = makeStore(abcd, selected: 1)
        let b = store.tabs[1]
        store.addSplitPane()
        let new = store.tabs[2]
        XCTAssertTrue(new.isStartPage)
        XCTAssertEqual(store.selectedID, new.id, "the new pane takes focus")
        XCTAssertEqual(store.visiblePanes.map(\.id), [b.id, new.id])
        XCTAssertTrue(store.isShowing(b))
        XCTAssertFalse(store.isShowing(store.tabs[0]))
    }

    func testOpenInSplitViewMovesTheTabBesideTheSelectedOne() {
        let store = makeStore(abcd, selected: 0)
        let (a, d) = (store.tabs[0], store.tabs[3])
        store.openInSplit(d)
        XCTAssertEqual(store.tabs.map(\.id).prefix(2), [a.id, d.id], "the panes sit together in the strip")
        XCTAssertEqual(store.visiblePanes.map(\.id), [a.id, d.id])
        XCTAssertEqual(store.selectedID, d.id)
    }

    func testAFifthPaneIsRefused() {
        let store = makeStore(abcd, selected: 0)
        store.openSplit(store.tabs)
        XCTAssertEqual(store.visiblePanes.count, 4)
        store.addSplitPane()
        XCTAssertEqual(store.visiblePanes.count, 4)
        XCTAssertEqual(store.tabs.count, 4, "no tab is opened for a full split")
        XCTAssertNotNil(store.notice)
    }

    // MARK: Moving around

    func testPickingATabOutsideTheSplitShowsItAloneAndComingBackShowsTheSplit() {
        let store = makeStore(abcd, selected: 0)
        let (a, b, c) = (store.tabs[0], store.tabs[1], store.tabs[2])
        store.openSplit([a, b])
        store.select(c)
        XCTAssertEqual(store.visiblePanes.map(\.id), [c.id])
        XCTAssertFalse(store.isShowing(a))
        store.select(b)
        XCTAssertEqual(store.visiblePanes.map(\.id), [a.id, b.id])
    }

    func testFocusMovesBetweenPanesAndWraps() {
        let store = makeStore(abcd, selected: 0)
        let (a, b, c) = (store.tabs[0], store.tabs[1], store.tabs[2])
        store.openSplit([a, b, c])
        XCTAssertEqual(store.selectedID, a.id)
        store.focusAdjacentPane(1)
        XCTAssertEqual(store.selectedID, b.id)
        store.focusAdjacentPane(-1)
        store.focusAdjacentPane(-1)
        XCTAssertEqual(store.selectedID, c.id)
    }

    func testPanesFollowTheStripOrder() {
        let store = makeStore(abcd, selected: 0)
        let (a, b) = (store.tabs[0], store.tabs[1])
        store.openSplit([a, b])
        store.moveTab(b.id, to: 0)
        XCTAssertEqual(store.visiblePanes.map(\.id), [b.id, a.id])
    }

    func testVisiblePanesAreNotSleptForBeingIdle() {
        let store = makeStore(abcd, selected: 0)
        let (a, b) = (store.tabs[0], store.tabs[1])
        store.openSplit([a, b])
        XCTAssertTrue(store.isShowing(b))
        b.lastActiveAt = .distantPast
        store.settings.sleepTabsAfterMinutes = 1
        store.sleepIdleTabs(now: Date())
        XCTAssertFalse(b.isAsleep, "a pane on screen is never put to sleep")
    }

    // MARK: Leaving

    func testClosingTheFocusedPaneFocusesItsPartner() {
        let store = makeStore(abcd, selected: 0)
        let (a, b, c) = (store.tabs[0], store.tabs[1], store.tabs[2])
        store.openSplit([a, b, c])
        store.select(c)
        store.closeTab(c)
        XCTAssertEqual(store.selectedID, b.id, "the pane on its left, since it was the last one")
        XCTAssertEqual(store.visiblePanes.map(\.id), [a.id, b.id])
        store.closeTab(a)
        XCTAssertEqual(store.selectedID, b.id)
        XCTAssertTrue(store.splits.isEmpty, "one pane left is just a tab")
    }

    func testSeparateKeepsEveryTabAndTheFocusedOneSelected() {
        let store = makeStore(abcd, selected: 0)
        let (a, b) = (store.tabs[0], store.tabs[1])
        store.openSplit([a, b])
        store.select(b)
        store.separateSplit()
        XCTAssertTrue(store.splits.isEmpty)
        XCTAssertEqual(store.tabs.count, 4)
        XCTAssertEqual(store.selectedID, b.id)
        XCTAssertEqual(store.visiblePanes.map(\.id), [b.id])
    }

    func testRemovingOnePaneLeavesTheRestSplit() {
        let store = makeStore(abcd, selected: 0)
        let (a, b, c) = (store.tabs[0], store.tabs[1], store.tabs[2])
        store.openSplit([a, b, c])
        store.select(b)
        store.removeFromSplit(b)
        XCTAssertEqual(store.split(of: a)?.tabIDs.sorted { $0.uuidString < $1.uuidString },
                       [a.id, c.id].sorted { $0.uuidString < $1.uuidString })
        XCTAssertNil(store.split(of: b))
        XCTAssertNotEqual(store.selectedID, b.id, "focus moves to a pane still in the split")
    }

    func testHidingAPaneTakesItOutOfTheSplit() {
        let store = makeStore(abcd, selected: 0)
        let (a, b) = (store.tabs[0], store.tabs[1])
        store.openSplit([a, b])
        store.hideTab(b)
        XCTAssertTrue(store.splits.isEmpty)
    }

    // MARK: Session

    func testASplitAndItsWidthsComeBackAfterARestart() {
        let store = makeStore(abcd, selected: 0)
        let (a, b) = (store.tabs[0], store.tabs[1])
        store.openSplit([a, b])
        store.moveSplitDivider(store.splits[0].id, after: 0, by: 200, total: 1000)
        store.select(b)
        store.saveNow()

        let back = TabStore(session: SessionStore(defaults: defaults), prompter: ScriptedPrompter(), restore: true)
        XCTAssertEqual(back.splits.count, 1)
        XCTAssertEqual(back.visiblePanes.map(\.displayURL), [a.displayURL, b.displayURL])
        let shares = back.splits[0].shares(back.visiblePanes.map(\.id))
        XCTAssertEqual(shares[0], 0.7, accuracy: 0.001)
    }

    func testARestoredSplitWithOnePaneLeftIsDropped() {
        let id = UUID()
        let store = makeStore(abcd, selected: 0) { tabs in
            tabs[0].split = .init(id: id, width: 0.5)
        }
        XCTAssertTrue(store.splits.isEmpty)
    }
}
