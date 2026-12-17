import XCTest
import AppKit
@testable import GroypSurfer

/// The side tab rail: its reorder math, the window-drag band it owns, row text, and a drag
/// through `RailDragModel` that commits a new order. Restored tabs stay pending, so nothing
/// here touches the network.
@MainActor
final class TabRailTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "groyp.tests.tab-rail"

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    private func makeStore(_ urls: [String], selected: Int = 0) -> TabStore {
        let session = SessionStore(defaults: defaults)
        let tabs = urls.map { SessionSnapshot.Tab(url: URL(string: $0)!, title: $0) }
        session.save(SessionSnapshot(tabs: tabs, selectedIndex: selected))
        return TabStore(session: session, prompter: ScriptedPrompter(), restore: true)
    }

    /// Four rows down a list, 44 tall with 2 between.
    private let rows = (0..<4).map { CGRect(x: 10, y: CGFloat($0) * 46, width: 228, height: 44) }

    // MARK: Reorder math

    func testTargetIsTheSlotNearestTheDraggedRowsMiddle() {
        XCTAssertEqual(RailReorder.target(from: 0, translation: .zero, slots: rows), 0)
        XCTAssertEqual(RailReorder.target(from: 0, translation: CGSize(width: 0, height: 22), slots: rows), 0,
                       "halfway to the next slot is not past it")
        XCTAssertEqual(RailReorder.target(from: 0, translation: CGSize(width: 0, height: 30), slots: rows), 1)
        XCTAssertEqual(RailReorder.target(from: 0, translation: CGSize(width: 0, height: 500), slots: rows), 3,
                       "past the end lands last")
        XCTAssertEqual(RailReorder.target(from: 3, translation: CGSize(width: 40, height: -100), slots: rows), 1)
        XCTAssertEqual(RailReorder.target(from: 7, translation: .zero, slots: rows), 7, "an unknown slot stays put")
    }

    func testRowsBetweenSlideOneSlotTowardTheGap() {
        // Row 0 dragged to slot 2: rows 1 and 2 move up one slot, row 3 stays.
        XCTAssertEqual(RailReorder.offset(index: 1, from: 0, target: 2, slots: rows), CGSize(width: 0, height: -46))
        XCTAssertEqual(RailReorder.offset(index: 2, from: 0, target: 2, slots: rows), CGSize(width: 0, height: -46))
        XCTAssertEqual(RailReorder.offset(index: 3, from: 0, target: 2, slots: rows), .zero)
        // Row 3 dragged to slot 1: rows 1 and 2 move down.
        XCTAssertEqual(RailReorder.offset(index: 1, from: 3, target: 1, slots: rows), CGSize(width: 0, height: 46))
        XCTAssertEqual(RailReorder.offset(index: 0, from: 3, target: 1, slots: rows), .zero)
        XCTAssertEqual(RailReorder.offset(index: 3, from: 3, target: 1, slots: rows), .zero, "the dragged row follows the pointer")
    }

    func testPinnedTilesReorderAcrossAGrid() {
        // Two columns, two lines of tiles.
        let tiles = [CGRect(x: 0, y: 0, width: 50, height: 38), CGRect(x: 56, y: 0, width: 50, height: 38),
                     CGRect(x: 0, y: 44, width: 50, height: 38), CGRect(x: 56, y: 44, width: 50, height: 38)]
        XCTAssertEqual(RailReorder.target(from: 0, translation: CGSize(width: 56, height: 44), slots: tiles), 3)
        XCTAssertEqual(RailReorder.target(from: 0, translation: CGSize(width: 50, height: 0), slots: tiles), 1)
        // Tile 2 wraps back up to where tile 1 was.
        XCTAssertEqual(RailReorder.offset(index: 2, from: 0, target: 3, slots: tiles), CGSize(width: 56, height: -44))
    }

    func testDroppedRowKeepsItsPixelsThenSlidesHome() {
        let residual = RailReorder.residual(translation: CGSize(width: 3, height: 100), from: 0, target: 2, slots: rows)
        XCTAssertEqual(residual, CGSize(width: 3, height: 8))
        let ids = (0..<4).map { _ in UUID() }
        XCTAssertEqual(RailReorder.realIndex(forSlot: 1, section: [ids[1], ids[3]], in: ids), 3,
                       "a slot maps past tabs the rail doesn't draw")
    }

    // MARK: Layout

    func testWindowDragBandIsTheRailAndTheGapAboveTheFrame() {
        let size = NSSize(width: 1200, height: 800)
        XCTAssertTrue(TabRailMetrics.isWindowDragBand(NSPoint(x: 100, y: 780), windowSize: size, railWidth: 248))
        XCTAssertTrue(TabRailMetrics.isWindowDragBand(NSPoint(x: 600, y: 795), windowSize: size, railWidth: 248),
                      "the thin gap above the page frame")
        XCTAssertFalse(TabRailMetrics.isWindowDragBand(NSPoint(x: 600, y: 780), windowSize: size, railWidth: 248),
                       "the toolbar keeps its clicks")
        XCTAssertFalse(TabRailMetrics.isWindowDragBand(NSPoint(x: 100, y: 780), windowSize: size, railWidth: 72))
    }

    func testWidthsAndTileColumns() {
        XCTAssertEqual(TabRailMetrics.width(collapsed: false), 248)
        XCTAssertEqual(TabRailMetrics.width(collapsed: true), 72)
        XCTAssertEqual(TabRailMetrics.tileColumns(pinnedCount: 2, collapsed: false), 2)
        XCTAssertEqual(TabRailMetrics.tileColumns(pinnedCount: 9, collapsed: false), 4)
        XCTAssertEqual(TabRailMetrics.tileColumns(pinnedCount: 9, collapsed: true), 1)
        XCTAssertEqual(TabRailMetrics.tileColumns(pinnedCount: 0, collapsed: false), 1)
    }

    func testRowSubtitleIsTheSite() {
        let store = makeStore(["https://www.example.com/a/b?c=1", "https://news.ycombinator.com/"])
        XCTAssertEqual(TabRailMetrics.subtitle(for: store.tabs[0]), "example.com")
        XCTAssertEqual(TabRailMetrics.subtitle(for: store.tabs[1]), "news.ycombinator.com")
        let blank = store.newTab()
        XCTAssertNil(TabRailMetrics.subtitle(for: blank), "a new tab is a single line")
        store.open(.history)
        XCTAssertEqual(TabRailMetrics.subtitle(for: store.selectedTab!), InternalPage.history.url.absoluteString)
    }

    func testHoverCardBesideTheRailStaysInTheWindow() {
        let window = CGSize(width: 1000, height: 700)
        let origin = TabHoverCard.origin(beside: CGRect(x: 10, y: 100, width: 38, height: 38), in: window)
        XCTAssertEqual(origin, CGPoint(x: 58, y: 100))
        let low = TabHoverCard.origin(beside: CGRect(x: 10, y: 680, width: 38, height: 38), in: window)
        XCTAssertLessThanOrEqual(low.y, 700 - 220)
    }

    // MARK: Drag

    func testDragDownTheRailCommitsTheNewOrder() {
        let store = makeStore(["https://a.example/", "https://b.example/", "https://c.example/"])
        let (a, b, c) = (store.tabs[0], store.tabs[1], store.tabs[2])
        let model = RailDragModel()
        for (index, tab) in store.tabs.enumerated() { model.frames[tab.id] = rows[index] }

        let origin = NSPoint(x: 100, y: 500)
        func event(_ phase: TabDragEvent.Phase, dy: CGFloat) -> TabDragEvent {
            // Screen y grows upward, so dragging down the rail lowers it.
            TabDragEvent(phase: phase, point: NSPoint(x: origin.x, y: origin.y - dy), origin: origin, grab: .zero, window: nil)
        }
        model.route(event(.lifted, dy: 5), tab: a, store: store)
        XCTAssertEqual(model.tabID, a.id)
        model.route(event(.moved, dy: 50), tab: a, store: store)
        XCTAssertEqual(model.translation, CGSize(width: 0, height: 50))
        XCTAssertEqual(model.offset(for: b, store: store), CGSize(width: 0, height: -46), "b slides up into a's slot")
        XCTAssertEqual(model.offset(for: c, store: store), .zero)
        XCTAssertFalse(model.detached, "no window, so the tab can't be torn off")

        model.route(event(.ended, dy: 50), tab: a, store: store)
        XCTAssertEqual(store.tabs.map(\.id), [b.id, a.id, c.id])
    }

    func testPinnedTabsReorderOnlyAmongPins() {
        let store = makeStore(["https://a.example/", "https://b.example/", "https://c.example/"])
        let (a, b, c) = (store.tabs[0], store.tabs[1], store.tabs[2])
        store.togglePin(c)
        XCTAssertEqual(RailDragModel.section(of: c, in: store).map(\.id), [c.id])
        XCTAssertEqual(RailDragModel.section(of: a, in: store).map(\.id), [a.id, b.id])
    }

    // MARK: Context menu

    func testRailMenuAddsDuplicateAndCloseOthersToTheStripsMenu() {
        let store = makeStore(["https://a.example/", "https://b.example/"])
        let strip = TabContextMenu.make(for: store.tabs[0], store: store).items.map(\.title)
        let rail = TabContextMenu.make(for: store.tabs[0], store: store, extended: true).items.map(\.title)
        XCTAssertFalse(strip.contains("Duplicate Tab"))
        XCTAssertFalse(strip.contains("Close Other Tabs"))
        for title in ["Add Tab to New Group", "Pin Tab", "Hide Tab", "Mute Site", "Close Tab"] {
            XCTAssertTrue(strip.contains(title), title)
            XCTAssertTrue(rail.contains(title), title)
        }
        XCTAssertTrue(rail.contains("Duplicate Tab"))
        XCTAssertTrue(rail.contains("Close Other Tabs"))
        XCTAssertEqual(rail.last, "Close Tab")
    }
}
