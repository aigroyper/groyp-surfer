import AppKit
import SwiftUI
import XCTest
import WebKit
@testable import Parallax

final class HistoryRankTests: XCTestCase {
    private func entry(_ url: String, title: String, count: Int, daysAgo: Double) -> HistoryEntry {
        HistoryEntry(url: URL(string: url)!, title: title, visitCount: count,
                     lastVisit: Date().addingTimeInterval(-daysAgo * 86_400))
    }

    func testEmptyQueryMatchesNothing() {
        let entries = [entry("https://example.com/", title: "Example", count: 3, daysAgo: 0)]
        XCTAssertTrue(HistoryRank.suggestions(entries, matching: "  ").isEmpty)
    }

    func testHostPrefixBeatsTitleAndOlderVisits() {
        let entries = [
            entry("https://news.example/", title: "Exam results", count: 9, daysAgo: 0),
            entry("https://example.com/docs", title: "Docs", count: 1, daysAgo: 3),
        ]
        let matches = HistoryRank.suggestions(entries, matching: "exam")
        XCTAssertEqual(matches.map(\.url.host), ["example.com", "news.example"])
    }

    func testSchemeAndWWWAreIgnored() {
        let entries = [entry("https://www.example.com/a", title: "A", count: 1, daysAgo: 0)]
        XCTAssertEqual(HistoryRank.suggestions(entries, matching: "https://example.com").count, 1)
        XCTAssertEqual(HistoryRank.normalize("https://www.Example.com/x"), "example.com/x")
    }
}

@MainActor
final class SiteAccessTests: XCTestCase {
    func testCameraAndMicrophone() {
        XCTAssertEqual(SiteAccess.decision(camera: .allow, microphone: .allow, wantsCamera: true, wantsMicrophone: true), .allow)
        XCTAssertEqual(SiteAccess.decision(camera: .allow, microphone: .ask, wantsCamera: true, wantsMicrophone: true), .ask)
        XCTAssertEqual(SiteAccess.decision(camera: .deny, microphone: .allow, wantsCamera: true, wantsMicrophone: true), .deny)
        XCTAssertEqual(SiteAccess.decision(camera: .ask, microphone: .deny, wantsCamera: true, wantsMicrophone: false), .ask)
    }

    func testHostStripsWWWAndIgnoresOtherSchemes() {
        XCTAssertEqual(SiteHost.key(for: URL(string: "https://www.Example.com/a")), "example.com")
        XCTAssertNil(SiteHost.key(for: URL(string: "file:///tmp/a")))
    }

    func testZoomAndMuteRoundTrip() {
        let store = SiteSettingsStore()
        store.set(.allow, kind: .popups, host: "www.video.test")
        store.setZoom(1.5, host: "video.test")
        store.setAudioMuted(true, host: "video.test")
        let policy = store.policy(for: "video.test")
        XCTAssertEqual(policy.popups, .allow)
        XCTAssertEqual(policy.zoom, 1.5)
        XCTAssertTrue(policy.audioMuted)
        store.reset(host: "video.test")
        XCTAssertTrue(store.policy(for: "video.test").isDefault)
    }
}

final class TrailStepTests: XCTestCase {
    func testStepBackAndForward() {
        let a = SessionSnapshot.Entry(url: URL(string: "https://a.example/")!, title: "A")
        let b = SessionSnapshot.Entry(url: URL(string: "https://b.example/")!, title: "B")
        XCTAssertEqual(TrailStep.destination(entries: [a, b], index: 1, delta: -1)?.url, a.url)
        XCTAssertNil(TrailStep.destination(entries: [a, b], index: 0, delta: -1))
        XCTAssertEqual(TrailStep.destination(entries: [a, b], index: 0, delta: 1)?.index, 1)
    }
}

final class SessionTrailTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "parallax.tests.session.trail"

    override func setUp() {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    func testOldSnapshotStillLoads() throws {
        let raw = #"{"tabs":[{"url":"https://ok.com/","title":"ok"}],"selectedIndex":0}"#
        defaults.set(raw.data(using: .utf8), forKey: "parallax.session.v1")
        let loaded = try XCTUnwrap(SessionStore(defaults: defaults).load())
        XCTAssertEqual(loaded.tabs.first?.url.absoluteString, "https://ok.com/")
        XCTAssertEqual(loaded.tabs.first?.trail, [])
        XCTAssertFalse(loaded.tabs.first?.pinned ?? true)
    }

    func testTrailSurvivesSave() throws {
        let store = SessionStore(defaults: defaults)
        let a = URL(string: "https://a.example/")!
        let b = URL(string: "https://user:pw@b.example/x")!
        let snap = SessionSnapshot(tabs: [
            .init(url: b, title: "B", pinned: true, trail: [.init(url: a, title: "A"), .init(url: b, title: "B")], trailIndex: 1)
        ], selectedIndex: 0)
        store.save(snap)
        let loaded = try XCTUnwrap(store.load())
        XCTAssertEqual(loaded.tabs[0].url.absoluteString, "https://b.example/x")
        XCTAssertEqual(loaded.tabs[0].trail.map(\.url.absoluteString), ["https://a.example/", "https://b.example/x"])
        XCTAssertEqual(loaded.tabs[0].trailIndex, 1)
        XCTAssertTrue(loaded.tabs[0].pinned)
    }
}

@MainActor
final class WindowModelTests: XCTestCase {
    private func store(restoring urls: [String] = [], profile: BrowserProfile = .personal,
                       history: HistoryStore? = nil) -> TabStore {
        let defaults = UserDefaults(suiteName: "parallax.tests.windows.\(UUID().uuidString)")!
        let session = SessionStore(defaults: defaults)
        if !urls.isEmpty {
            session.save(SessionSnapshot(tabs: urls.map { .init(url: URL(string: $0)!, title: $0) }, selectedIndex: 0))
        }
        return TabStore(session: session, prompter: ScriptedPrompter(), restore: !urls.isEmpty,
                        profile: profile, history: history)
    }

    func testPrivateWindowDoesNotShareCookiesOrHistory() {
        let history = HistoryStore()
        let personal = store()
        let work = store(profile: .work, history: history)
        let priv = store(profile: .private, history: history)
        XCTAssertTrue(personal.tabs[0].webView.configuration.websiteDataStore === WKWebsiteDataStore.default())
        XCTAssertEqual(work.dataStore.identifier, BrowserProfile.workIdentifier)
        XCTAssertFalse(work.dataStore === personal.dataStore)
        XCTAssertFalse(priv.dataStore.isPersistent)
        XCTAssertFalse(priv.dataStore === store(profile: .private).dataStore)
        priv.recordVisit(url: URL(string: "https://secret.example/")!, title: "Secret")
        XCTAssertTrue(history.entries.isEmpty)
        work.recordVisit(url: URL(string: "https://work.example/")!, title: "Work")
        XCTAssertEqual(history.entries.map(\.url.absoluteString), ["https://work.example/"])
    }

    func testPinsStayLeftAndReorderStaysInGroup() {
        let store = store(restoring: ["https://a.example/", "https://b.example/", "https://c.example/"])
        store.togglePin(store.tabs[2])
        XCTAssertEqual(store.tabs.map(\.displayURL?.host), ["c.example", "a.example", "b.example"])
        XCTAssertTrue(store.tabs[0].isPinned)
        let unpinned = store.tabs[2].id
        store.moveTab(unpinned, before: store.tabs[0].id)
        XCTAssertEqual(store.tabs[0].id == unpinned, false)
        store.moveTab(store.tabs[2].id, before: store.tabs[1].id)
        XCTAssertEqual(store.tabs.map(\.displayURL?.host), ["c.example", "b.example", "a.example"])
    }

    func testMoveTabToIndexKeepsPinsInTheirGroup() {
        let store = store(restoring: [
            "https://a.example/", "https://b.example/", "https://c.example/", "https://d.example/"
        ])
        store.moveTab(store.tabs[0].id, to: 2)
        XCTAssertEqual(store.tabs.map(\.displayURL?.host), ["b.example", "c.example", "a.example", "d.example"])
        store.moveTab(store.tabs[3].id, to: 0)
        XCTAssertEqual(store.tabs.map(\.displayURL?.host), ["d.example", "b.example", "c.example", "a.example"])
        store.togglePin(store.tabs[0])
        store.moveTab(store.tabs[3].id, to: 0)
        XCTAssertEqual(store.tabs.map(\.displayURL?.host), ["d.example", "a.example", "b.example", "c.example"])
        XCTAssertTrue(store.tabs[0].isPinned)
        XCTAssertFalse(store.tabs[1].isPinned)
        store.moveTab(store.tabs[0].id, to: 1)
        XCTAssertEqual(store.tabs.map(\.displayURL?.host), ["d.example", "a.example", "b.example", "c.example"])
    }

    func testRestoredTrailGoesBackWithoutWebKitHistory() {
        let defaults = UserDefaults(suiteName: "parallax.tests.trail.\(UUID().uuidString)")!
        let session = SessionStore(defaults: defaults)
        let a = URL(string: "https://a.example/")!
        let b = URL(string: "https://b.example/")!
        session.save(SessionSnapshot(tabs: [
            .init(url: b, title: "B", trail: [.init(url: a, title: "A"), .init(url: b, title: "B")], trailIndex: 1)
        ], selectedIndex: 0))
        let store = TabStore(session: session, prompter: ScriptedPrompter(), restore: true)
        XCTAssertEqual(store.selectedTab?.displayURL, b)
        XCTAssertTrue(store.selectedTab?.canGoBack ?? false)
        store.selectedTab?.goBack()
        XCTAssertEqual(store.selectedTab?.displayURL, a)
        XCTAssertTrue(store.selectedTab?.canGoForward ?? false)
        store.selectedTab?.goForward()
        XCTAssertEqual(store.selectedTab?.displayURL, b)
    }

    func testReopenKeepsTheTrail() {
        let store = store(restoring: ["https://a.example/", "https://b.example/"])
        store.closeTab(store.tabs[1])
        store.reopenLastClosed()
        XCTAssertEqual(store.selectedTab?.displayURL?.absoluteString, "https://b.example/")
    }

    func testClaimRestoresEachWindow() {
        let a = URL(string: "https://a.example/")!
        let b = URL(string: "https://b.example/")!
        let document = SessionDocument(windows: [
            .init(profile: "personal", tabs: [.init(url: a, title: "A")], selectedIndex: 0),
            .init(profile: "work", tabs: [.init(url: b, title: "B")], selectedIndex: 0),
        ])
        let app = AppModel(settings: BrowserSettings(defaults: UserDefaults(suiteName: "parallax.tests.app.\(UUID().uuidString)")!),
                            personalHistory: HistoryStore(), workHistory: HistoryStore(),
                            personalSites: SiteSettingsStore(), workSites: SiteSettingsStore(),
                            document: document, restore: true, persistsWindows: false)
        let first = app.claim(requested: .personal)
        let second = app.claim(requested: .work)
        XCTAssertEqual(first.profile, .personal)
        XCTAssertEqual(first.tabs.first?.displayURL, a)
        XCTAssertEqual(second.profile, .work)
        XCTAssertEqual(second.tabs.first?.displayURL, b)
        XCTAssertFalse(first.dataStore === second.dataStore)
        let extra = app.claim(requested: .private)
        XCTAssertEqual(extra.profile, .private)
        XCTAssertFalse(extra.dataStore.isPersistent)
    }
}

final class TabDragTests: XCTestCase {
    func testTargetIndexRoundsToTheNearestSlotAndStaysInGroup() {
        let step: CGFloat = 200
        XCTAssertEqual(TabDrag.targetIndex(from: 1, translation: 0, lower: 0, upper: 3, step: step), 1)
        XCTAssertEqual(TabDrag.targetIndex(from: 1, translation: 99, lower: 0, upper: 3, step: step), 1)
        XCTAssertEqual(TabDrag.targetIndex(from: 1, translation: 100, lower: 0, upper: 3, step: step), 2)
        XCTAssertEqual(TabDrag.targetIndex(from: 1, translation: -100, lower: 0, upper: 3, step: step), 0)
        XCTAssertEqual(TabDrag.targetIndex(from: 1, translation: 5_000, lower: 0, upper: 3, step: step), 3)
        XCTAssertEqual(TabDrag.targetIndex(from: 0, translation: -40, lower: 0, upper: 3, step: step), 0)
    }

    func testOffsetSlidesThePassedNeighbors() {
        let step: CGFloat = 200
        XCTAssertEqual(TabDrag.offset(index: 1, from: 1, translation: 200, lower: 0, upper: 3, step: step), 200)
        XCTAssertEqual(TabDrag.offset(index: 2, from: 1, translation: 200, lower: 0, upper: 3, step: step), -200)
        XCTAssertEqual(TabDrag.offset(index: 0, from: 1, translation: 200, lower: 0, upper: 3, step: step), 0)
        XCTAssertEqual(TabDrag.offset(index: 3, from: 1, translation: 200, lower: 0, upper: 3, step: step), 0)
        XCTAssertEqual(TabDrag.offset(index: 2, from: 2, translation: -200, lower: 0, upper: 3, step: step), -200)
        XCTAssertEqual(TabDrag.offset(index: 1, from: 2, translation: -200, lower: 0, upper: 3, step: step), 200)
        XCTAssertEqual(TabDrag.offset(index: 0, from: 2, translation: -200, lower: 0, upper: 3, step: step), 0)
    }
}

/// Dragging a tab used to move the browser. The strip is in the transparent title bar,
/// and macOS 27 drags that region from the window server, which ignores a swallowed
/// mouse-down. Empty space in the strip still moves the window.
@MainActor
final class TabDragGestureTests: XCTestCase {
    func testDraggingATabReordersItAndLeavesTheWindowPut() async throws {
        let defaults = UserDefaults(suiteName: "parallax.tests.tab-drag.\(UUID().uuidString)")!
        let store = TabStore(session: SessionStore(defaults: defaults), prompter: ScriptedPrompter(), restore: false)
        store.newTab()
        let original = store.tabs.map(\.id)
        XCTAssertEqual(original.count, 2)

        let host = NSHostingView(rootView: TabBarView(store: store).frame(maxHeight: .infinity, alignment: .top))
        host.frame = NSRect(x: 0, y: 0, width: 900, height: 80)
        let window = NSWindow(
            contentRect: NSRect(x: 80, y: 80, width: 900, height: 80),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = false
        window.contentView = host
        window.alphaValue = 0
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        var handles: [NSView] = []
        for _ in 0..<30 {
            host.layoutSubtreeIfNeeded()
            handles = subviews(of: host).filter { $0.identifier == TabDragHandle.HandleView.identifier }
            if handles.count == 2, handles.allSatisfy({ $0.bounds.width > 60 && $0.bounds.height > 16 }) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(handles.count, 2, "tab drag handles were not laid out")
        for handle in handles {
            XCTAssertGreaterThan(handle.bounds.width, 60, "handle width \(handle.bounds.width)")
            XCTAssertLessThan(handle.bounds.width, TabMetrics.openWidth - 20, "handle width \(handle.bounds.width) covers the close button")
            XCTAssertGreaterThan(handle.bounds.height, 16, "handle height \(handle.bounds.height)")
            XCTAssertFalse(handle.mouseDownCanMoveWindow)
        }

        let left = try XCTUnwrap(handles.min { lhs, rhs in
            lhs.convert(NSPoint.zero, to: nil).x < rhs.convert(NSPoint.zero, to: nil).x
        })
        let center = left.convert(NSPoint(x: left.bounds.midX, y: left.bounds.midY), to: nil)
        let down = mouse(.leftMouseDown, at: center, window: window)
        XCTAssertTrue(TabDragGate.shared.claims(down), "click on the tab title should reorder, not move the window")

        // The close button sits just past the title handle. That click must not start a reorder.
        let handleEdge = left.convert(NSPoint(x: left.bounds.maxX, y: left.bounds.midY), to: nil)
        let closePoint = NSPoint(x: handleEdge.x + 10, y: handleEdge.y)
        XCTAssertFalse(
            TabDragGate.shared.claims(mouse(.leftMouseDown, at: closePoint, window: window)),
            "close button was claimed as a tab drag"
        )

        let origin = window.frame.origin
        NSApp.sendEvent(down)
        let shifted = NSPoint(x: center.x + 220, y: center.y)
        NSApp.sendEvent(mouse(.leftMouseDragged, at: shifted, window: window))
        NSApp.sendEvent(mouse(.leftMouseUp, at: shifted, window: window))

        XCTAssertEqual(window.frame.origin.x, origin.x, accuracy: 0.5)
        XCTAssertEqual(window.frame.origin.y, origin.y, accuracy: 0.5)
        XCTAssertEqual(store.tabs.map(\.id), [original[1], original[0]])
        XCTAssertFalse(TabDragGate.shared.shouldMoveWindow(down))

        let empty = NSPoint(x: 760, y: 60)
        let emptyDown = mouse(.leftMouseDown, at: empty, window: window)
        XCTAssertFalse(TabDragGate.shared.claims(emptyDown))
        XCTAssertTrue(TabDragGate.shared.shouldMoveWindow(emptyDown), "empty strip should move the window")
        XCTAssertFalse(
            TabDragGate.shared.shouldMoveWindow(mouse(.leftMouseDown, at: NSPoint(x: 400, y: 8), window: window)),
            "the page is below the strip"
        )
        XCTAssertFalse(
            TabDragGate.shared.shouldMoveWindow(mouse(.leftMouseDown, at: closePoint, window: window)),
            "the close button should not drag the window"
        )
        // Native (window-server) dragging stays on, so the system's tiling and snapping work.
        let dragFrame = WindowDragSwizzle.serverDragFrame(of: window)
        XCTAssertGreaterThan(dragFrame.width, 0, "native title-bar drag is off: \(dragFrame)")
        // Tab titles cut themselves out of the native drag region, the way NSControls do.
        let opaque = NSSelectorFromString("_opaqueRectForWindowMoveWhenInTitlebar")
        typealias Rect = @convention(c) (AnyObject, Selector) -> NSRect
        for handle in handles {
            XCTAssertEqual(unsafeBitCast(handle.method(for: opaque), to: Rect.self)(handle, opaque), handle.bounds)
        }

        // The top edge, the top corners, and the margin just outside resize instead of moving the window.
        let topEdge = mouse(.leftMouseDown, at: NSPoint(x: 760, y: window.frame.height - 2), window: window)
        XCTAssertTrue(TabDragGate.shared.inResizeZone(topEdge))
        XCTAssertFalse(TabDragGate.shared.shouldMoveWindow(topEdge), "top edge should resize, not move the window")
        for corner in [NSPoint(x: 3, y: window.frame.height - 3), NSPoint(x: window.frame.width - 3, y: window.frame.height - 3),
                       NSPoint(x: 400, y: window.frame.height + 2)] {
            let down = mouse(.leftMouseDown, at: corner, window: window)
            XCTAssertTrue(TabDragGate.shared.inResizeZone(down), "\(corner) should be a resize zone")
            XCTAssertFalse(TabDragGate.shared.shouldMoveWindow(down), "\(corner) should resize, not move the window")
            XCTAssertFalse(TabDragGate.shared.claims(down), "\(corner) should resize, not reorder a tab")
        }
        XCTAssertFalse(TabDragGate.shared.inResizeZone(emptyDown))
        XCTAssertTrue(TabDragGate.shared.isStripDoubleClick(mouse(.leftMouseDown, at: empty, window: window, clickCount: 2)))
        XCTAssertFalse(TabDragGate.shared.isStripDoubleClick(mouse(.leftMouseDown, at: center, window: window, clickCount: 2)))
    }

    func testResizeZone() {
        let size = NSSize(width: 800, height: 600)
        XCTAssertTrue(WindowResizeZone.contains(NSPoint(x: 400, y: 598), in: size, resizable: true))
        XCTAssertTrue(WindowResizeZone.contains(NSPoint(x: 8, y: 592), in: size, resizable: true), "top-left corner")
        XCTAssertTrue(WindowResizeZone.contains(NSPoint(x: 792, y: 592), in: size, resizable: true), "top-right corner")
        XCTAssertTrue(WindowResizeZone.contains(NSPoint(x: 400, y: 603), in: size, resizable: true), "just above the frame")
        XCTAssertFalse(WindowResizeZone.contains(NSPoint(x: 400, y: 580), in: size, resizable: true))
        XCTAssertFalse(WindowResizeZone.contains(NSPoint(x: 20, y: 580), in: size, resizable: true), "traffic lights")
        XCTAssertFalse(WindowResizeZone.contains(NSPoint(x: 400, y: 598), in: size, resizable: false))
    }

    /// The close and new-tab controls sit in the title strip. A single click has to
    /// reach them; the strip must not keep that click as a window drag.
    func testStripButtonsActivateOnASingleClick() async throws {
        let defaults = UserDefaults(suiteName: "parallax.tests.tab-buttons.\(UUID().uuidString)")!
        let store = TabStore(session: SessionStore(defaults: defaults), prompter: ScriptedPrompter(), restore: false)
        store.newTab()
        let selected = try XCTUnwrap(store.selectedTab)

        let host = NSHostingView(
            rootView: TabBarView(store: store)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .ignoresSafeArea(.container, edges: .top)
        )
        host.frame = NSRect(x: 0, y: 0, width: 900, height: 500)
        let window = NSWindow(
            contentRect: NSRect(x: 40, y: 40, width: 900, height: 500),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = false
        window.contentView = host
        window.alphaValue = 0
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        // A tab's close button only shows while the pointer is on the tab, so hover the active tab's.
        var buttons: [NSView] = []
        for _ in 0..<30 {
            host.layoutSubtreeIfNeeded()
            for case let close as TitlebarButton.ButtonView in subviews(of: host) where close.toolTip == "Close Tab (⌘W)" {
                if let enter = NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
                                                      windowNumber: window.windowNumber, context: nil,
                                                      eventNumber: 0, trackingNumber: 0, userData: nil) {
                    close.mouseEntered(with: enter)
                }
            }
            buttons = subviews(of: host).filter { $0.identifier == TitlebarButton.ButtonView.identifier && $0.alphaValue > 0.5 }
            if buttons.count >= 2 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertGreaterThanOrEqual(buttons.count, 2, "close and new-tab buttons were not laid out")

        let strip = window.frame.height - TabMetrics.barHeight
        let inStrip = buttons.filter { button in
            let mid = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            return mid.y >= strip
        }
        XCTAssertGreaterThanOrEqual(inStrip.count, 2, "buttons at \(buttons.map { NSStringFromRect($0.convert($0.bounds, to: nil)) }) are below the drag strip")

        for button in inStrip {
            let mid = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            let down = mouse(.leftMouseDown, at: mid, window: window)
            XCTAssertFalse(TabDragGate.shared.shouldMoveWindow(down), "a strip button was treated as a window drag")
            XCTAssertFalse(TabDragGate.shared.claims(down), "a strip button was claimed as a tab drag")
        }

        // Let the hover show the close button (and make it clickable) before clicking it.
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        }
        let close = try XCTUnwrap(inStrip.filter { $0.toolTip == "Close Tab (⌘W)" }.max { lhs, rhs in
            lhs.convert(NSPoint.zero, to: nil).x < rhs.convert(NSPoint.zero, to: nil).x
        })
        click(close, in: window)
        XCTAssertEqual(store.tabs.count, 1)
        XCTAssertFalse(store.tabs.contains { $0.id == selected.id })

        let plus = try XCTUnwrap(buttons.first { $0.toolTip == "New Tab (⌘T)" })
        click(plus, in: window)
        XCTAssertEqual(store.tabs.count, 2)
    }

    private func click(_ view: NSView, in window: NSWindow) {
        let mid = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        NSApp.sendEvent(mouse(.leftMouseDown, at: mid, window: window))
        NSApp.sendEvent(mouse(.leftMouseUp, at: mid, window: window))
    }

    private func subviews(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + subviews(of: $0) }
    }

    private func mouse(_ type: NSEvent.EventType, at point: NSPoint, window: NSWindow, clickCount: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(
            with: type,
            location: point,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: clickCount,
            pressure: 1
        )!
    }
}
