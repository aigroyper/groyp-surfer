import AppKit
import WebKit
import XCTest
@testable import GroypSurfer

/// Dragging a tab off its strip: the geometry that decides when it leaves and where it lands.
final class TabTearOutGeometryTests: XCTestCase {
    func testDistanceFromTheStrip() {
        let band = NSRect(x: 100, y: 700, width: 800, height: 42)
        XCTAssertEqual(TabDrag.distance(from: NSPoint(x: 400, y: 720), to: band), 0)
        XCTAssertEqual(TabDrag.distance(from: NSPoint(x: 400, y: 650), to: band), 50)
        XCTAssertEqual(TabDrag.distance(from: NSPoint(x: 400, y: 752), to: band), 10)
        XCTAssertEqual(TabDrag.distance(from: NSPoint(x: 60, y: 720), to: band), 40)
        XCTAssertEqual(TabDrag.distance(from: NSPoint(x: 950, y: 600), to: band), 100)
    }

    func testLeavingAndComingBackUseDifferentDistances() {
        // Still in the strip until well past it…
        XCTAssertTrue(TabDrag.staysInStrip(distance: 20, wasInStrip: true))
        XCTAssertFalse(TabDrag.staysInStrip(distance: 30, wasInStrip: true))
        // …and once off, it has to come back closer before it reorders again.
        XCTAssertFalse(TabDrag.staysInStrip(distance: 20, wasInStrip: false))
        XCTAssertTrue(TabDrag.staysInStrip(distance: 10, wasInStrip: false))
    }

    func testStripBandIsTheTopOfTheFrame() {
        let band = TabDrag.stripBand(of: NSRect(x: 10, y: 20, width: 500, height: 400))
        XCTAssertEqual(band, NSRect(x: 10, y: 420 - TabMetrics.barHeight, width: 500, height: TabMetrics.barHeight))
    }

    func testInsertionIndexStaysInTheTabsGroup() {
        // Two pins, then three tabs. Middles at 20, 70 | 200, 400, 600.
        let pinned = [true, true, false, false, false]
        let mids: [CGFloat?] = [20, 70, 200, 400, 600]
        XCTAssertEqual(TabDrag.insertionIndex(pointerX: 0, pinnedFlags: pinned, mids: mids, pinned: false), 2)
        XCTAssertEqual(TabDrag.insertionIndex(pointerX: 300, pinnedFlags: pinned, mids: mids, pinned: false), 3)
        XCTAssertEqual(TabDrag.insertionIndex(pointerX: 9_000, pinnedFlags: pinned, mids: mids, pinned: false), 5)
        XCTAssertEqual(TabDrag.insertionIndex(pointerX: 50, pinnedFlags: pinned, mids: mids, pinned: true), 1)
        XCTAssertEqual(TabDrag.insertionIndex(pointerX: 9_000, pinnedFlags: pinned, mids: mids, pinned: true), 2)
        XCTAssertEqual(TabDrag.insertionIndex(pointerX: 300, pinnedFlags: [], mids: [], pinned: false), 0)
        // A tab scrolled out of view has no middle and is not counted.
        XCTAssertEqual(TabDrag.insertionIndex(pointerX: 300, pinnedFlags: pinned, mids: [20, 70, nil, 400, 600], pinned: false), 2)
    }

    func testNewWindowPutsTheTabUnderThePointer() {
        let size = NSSize(width: 1000, height: 700)
        let grab = NSPoint(x: 30, y: 12)
        let frame = TabDrag.windowFrame(pointer: NSPoint(x: 600, y: 500), grab: grab, size: size, visible: nil)
        XCTAssertEqual(frame.size, size)
        // The tab's top-left is the pointer minus the grab offset.
        XCTAssertEqual(frame.minX + TabMetrics.leadingInset + grab.x, 600)
        XCTAssertEqual(frame.maxY - TabMetrics.verticalInset - grab.y, 500)
    }

    func testNewWindowKeepsItsStripOnScreen() {
        let visible = NSRect(x: 0, y: 0, width: 1440, height: 875)
        let size = NSSize(width: 1000, height: 700)
        let high = TabDrag.windowFrame(pointer: NSPoint(x: 600, y: 900), grab: .zero, size: size, visible: visible)
        XCTAssertLessThanOrEqual(high.maxY, visible.maxY)
        let low = TabDrag.windowFrame(pointer: NSPoint(x: 600, y: -400), grab: .zero, size: size, visible: visible)
        XCTAssertGreaterThanOrEqual(low.maxY, visible.minY + TabMetrics.barHeight)
        let right = TabDrag.windowFrame(pointer: NSPoint(x: 5_000, y: 500), grab: .zero, size: size, visible: visible)
        XCTAssertLessThan(right.minX, visible.maxX)
    }

    func testWindowRequestValue() {
        XCTAssertEqual(WindowRequest(value: "work#abc"), WindowRequest(profile: .work, token: "abc"))
        XCTAssertEqual(WindowRequest(value: "private"), WindowRequest(profile: .private, token: nil))
        XCTAssertEqual(WindowRequest(value: nil).profile, .personal)
        // Any id parses; the app model maps an unknown profile to the default one.
        XCTAssertEqual(WindowRequest(value: "nonsense#x").profile.rawValue, "nonsense")
        XCTAssertEqual(WindowRequest(profile: .work, token: "t").value, "work#t")
        XCTAssertEqual(WindowRequest(value: WindowRequest(profile: .personal, token: "9").value).token, "9")
    }
}

/// A tab moved between windows is the same live tab: same web view, now answering to its new window.
@MainActor
final class TabTransferTests: XCTestCase {
    private func app() -> AppModel {
        AppModel(settings: BrowserSettings(defaults: UserDefaults(suiteName: "groyp.tests.transfer.\(UUID().uuidString)")!),
                 personalHistory: HistoryStore(), workHistory: HistoryStore(),
                 personalSites: SiteSettingsStore(), workSites: SiteSettingsStore(),
                 document: nil, restore: false, persistsWindows: false)
    }

    private func window(_ app: AppModel, _ profile: BrowserProfile, tabs: Int) -> TabStore {
        let store = app.claim(requested: profile)
        while store.tabs.count < tabs { store.newTab(url: URL(string: "https://t\(store.tabs.count).example/")!) }
        return store
    }

    func testReleaseAndAdoptKeepTheLiveTab() {
        let app = app()
        let source = window(app, .personal, tabs: 3)
        let target = window(app, .personal, tabs: 2)
        let tab = source.tabs[1]
        source.select(tab)
        let webView = tab.webView
        let closedBefore = source.closedTabs.count

        XCTAssertTrue(source.release(tab))
        XCTAssertFalse(source.tabs.contains { $0.id == tab.id })
        XCTAssertEqual(source.selectedID, source.tabs[1].id, "selection goes to the right-hand neighbor")
        XCTAssertEqual(source.closedTabs.count, closedBefore, "a moved tab is not a closed tab")

        target.adopt(tab, at: 1, select: true)
        XCTAssertEqual(target.tabs[1].id, tab.id)
        XCTAssertEqual(target.selectedID, tab.id)
        XCTAssertTrue(tab.webView === webView, "the page moved, it was not rebuilt")
        XCTAssertTrue(tab.controller.host === target)
        XCTAssertTrue(tab.scriptHost === source.pageScripts, "the page keeps its own content controller")
    }

    func testAdoptedPinStaysWithThePins() {
        let app = app()
        let source = window(app, .personal, tabs: 2)
        let target = window(app, .personal, tabs: 3)
        target.togglePin(target.tabs[0])
        let tab = source.tabs[0]
        source.togglePin(tab)
        XCTAssertTrue(app.transfer(tab, from: source, to: target, at: 3))
        XCTAssertTrue(target.tabs[1].id == tab.id, "a pin dropped among the tabs lands at the end of the pins")
        XCTAssertTrue(target.tabs[1].isPinned)
    }

    func testTransferClosesAnEmptiedWindow() {
        let app = app()
        let source = window(app, .personal, tabs: 1)
        let target = window(app, .personal, tabs: 1)
        let tab = source.tabs[0]
        XCTAssertTrue(app.transfer(tab, from: source, to: target, at: 1))
        XCTAssertEqual(target.tabs.map(\.id).last, tab.id)
        XCTAssertFalse(app.stores.contains { $0 === source })
    }

    func testTabsOnlyMoveWithinOneSession() {
        let app = app()
        let personal = window(app, .personal, tabs: 2)
        let personal2 = window(app, .personal, tabs: 1)
        let work = window(app, .work, tabs: 1)
        let private1 = window(app, .private, tabs: 2)
        let private2 = window(app, .private, tabs: 1)
        XCTAssertTrue(AppModel.canMerge(personal, into: personal2))
        XCTAssertFalse(AppModel.canMerge(personal, into: work))
        XCTAssertFalse(AppModel.canMerge(private1, into: private2), "each private window is its own session")
        XCTAssertFalse(app.transfer(personal.tabs[0], from: personal, to: work, at: 0))
        XCTAssertEqual(personal.tabs.count, 2)
    }

    func testDetachOpensAWindowWithTheTab() throws {
        let app = app()
        let source = window(app, .private, tabs: 2)
        let tab = source.tabs[1]
        let frame = NSRect(x: 100, y: 100, width: 900, height: 600)
        let made = try XCTUnwrap(app.detach(tab, from: source, frame: frame))
        XCTAssertEqual(made.tabs.map(\.id), [tab.id], "no extra start page next to the torn-off tab")
        XCTAssertEqual(made.selectedID, tab.id)
        XCTAssertEqual(made.pendingFrame, frame)
        XCTAssertEqual(made.profile, .private)
        XCTAssertTrue(made.dataStore === source.dataStore, "a torn-off private tab keeps its private session")
        XCTAssertTrue(AppModel.canMerge(made, into: source), "and can go back")
        XCTAssertEqual(source.tabs.count, 1)
        XCTAssertNil(app.detach(source.tabs[0], from: source, frame: nil), "the last tab moves its window instead")
    }

    func testMovedPageStillFindsItsTabAfterItsWindowIsGone() {
        let app = app()
        AppModel.current = app
        var source: TabStore? = window(app, .personal, tabs: 2)
        let target = window(app, .personal, tabs: 1)
        let tab = source!.tabs[1]
        let scripts = source!.pageScripts
        XCTAssertTrue(app.transfer(tab, from: source!, to: target, at: 1))
        XCTAssertTrue(app.transfer(source!.tabs[0], from: source!, to: target, at: 2))
        source = nil
        XCTAssertTrue(scripts.tabForWebView?(tab.webView) === tab)
    }
}
