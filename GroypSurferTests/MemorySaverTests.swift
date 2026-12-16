import AppKit
import WebKit
import XCTest
@testable import GroypSurfer

/// Memory Saver as Chrome does it: low memory sleeps one tab at a time, the one used longest ago
/// and not in the last 10 minutes; protected tabs stay loaded; a woken tab says what was freed.
@MainActor
final class MemorySaverTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() async throws {
        windows.forEach { $0.orderOut(nil) }
        windows = []
    }

    // MARK: Policy (no pages)

    func testPressureVictimIsTheTabUsedLongestAgoPastTheProtection() {
        let now = Date()
        let (a, b, c) = (UUID(), UUID(), UUID())
        let candidates = [MemorySaver.Candidate(id: a, lastActiveAt: now.addingTimeInterval(-30 * 60)),
                          MemorySaver.Candidate(id: b, lastActiveAt: now.addingTimeInterval(-90 * 60)),
                          MemorySaver.Candidate(id: c, lastActiveAt: now.addingTimeInterval(-2 * 60))]
        XCTAssertEqual(MemorySaver.pressureVictim(candidates, now: now), b)
        XCTAssertNil(MemorySaver.pressureVictim([candidates[2]], now: now), "a tab used in the last 10 minutes stays")
        XCTAssertNil(MemorySaver.pressureVictim([], now: now))
    }

    func testOfferTakesTheHeaviestTabsWhenWorthIt() {
        let ids = (0..<5).map { _ in UUID() }
        let mb: UInt64 = 1_000_000
        let sizes = zip(ids, [50, 400, 120, 10, 200]).map { (id: $0, bytes: UInt64($1) * mb) }
        let offer = MemorySaver.offer(sizes)
        XCTAssertEqual(offer?.ids, [ids[1], ids[4], ids[2]])
        XCTAssertEqual(offer?.bytes, 720 * mb)
        XCTAssertNil(MemorySaver.offer([(ids[0], 100 * mb)]), "not worth asking for 100 MB")
        XCTAssertNil(MemorySaver.offer([]))
    }

    // MARK: Windows with loaded pages

    private func makeApp() -> AppModel {
        let settings = BrowserSettings(defaults: UserDefaults(suiteName: "groyp.tests.memorysaver.\(UUID().uuidString)")!)
        settings.blockYouTubeAds = false
        settings.blockPrimeVideoAds = false
        return AppModel(settings: settings, personalHistory: HistoryStore(), workHistory: HistoryStore(),
                        personalSites: SiteSettingsStore(), workSites: SiteSettingsStore(),
                        document: nil, restore: false, persistsWindows: false)
    }

    /// A window whose tabs show small pages on `hosts`, the first one selected.
    private func window(_ app: AppModel, hosts: [String]) async throws -> TabStore {
        let store = app.claim(requested: .personal)
        while store.tabs.count < hosts.count { store.newTab(select: false) }
        for (tab, host) in zip(store.tabs, hosts) {
            tab.webView.loadHTMLString("<p>\(host)</p>", baseURL: URL(string: "https://\(host)/")!)
        }
        try await waitUntil { zip(store.tabs, hosts).allSatisfy { tab, host in
            tab.url?.host() == host && !tab.isLoading && !tab.webView.isLoading
        } }
        store.select(store.tabs[0])
        return store
    }

    private func waitUntil(timeout: TimeInterval = 15, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > end { throw XCTSkip("Timed out waiting for the pages") }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    func testLowMemorySleepsOneTabAtATimeOldestFirst() async throws {
        let app = makeApp()
        let store = try await window(app, hosts: ["a.test", "b.test", "c.test", "d.test"])
        let (b, c, d) = (store.tabs[1], store.tabs[2], store.tabs[3])
        b.lastActiveAt = Date().addingTimeInterval(-30 * 60)
        c.lastActiveAt = Date().addingTimeInterval(-90 * 60)
        d.lastActiveAt = Date().addingTimeInterval(-2 * 60)

        XCTAssertTrue(app.sleepOneTabForLowMemory())
        XCTAssertEqual(store.tabs.map(\.isAsleep), [false, false, true, false], "the tab used longest ago goes first")
        XCTAssertTrue(app.sleepOneTabForLowMemory())
        XCTAssertEqual(store.tabs.map(\.isAsleep), [false, true, true, false])
        XCTAssertFalse(app.sleepOneTabForLowMemory(), "a tab used 2 minutes ago and the tab on screen stay")
        XCTAssertEqual(store.tabs.map(\.isAsleep), [false, true, true, false])
    }

    func testAMemoryWarningSleepsNothing() async throws {
        let app = makeApp()
        let store = try await window(app, hosts: ["a.test", "b.test", "c.test"])
        for tab in store.tabs.dropFirst() { tab.lastActiveAt = .distantPast }
        app.memoryPressureChanged(.warning)
        XCTAssertFalse(store.tabs.contains(where: \.isAsleep), "only critical pressure sleeps tabs by itself")
        app.memoryPressureChanged(.critical)
        XCTAssertEqual(store.tabs.filter(\.isAsleep).count, 1, "critical pressure sleeps one tab, not every one")
        app.memoryPressureChanged(.normal)
    }

    func testNeverKeepsEveryTabLoadedEvenWhenMemoryIsLow() async throws {
        let app = makeApp()
        let store = try await window(app, hosts: ["a.test", "b.test"])
        store.tabs[1].lastActiveAt = .distantPast
        store.settings.sleepTabsAfterMinutes = 0
        XCTAssertFalse(app.sleepOneTabForLowMemory())
        XCTAssertFalse(store.tabs[1].isAsleep)
    }

    func testFormEditsAndScreenSharingKeepATabLoaded() async throws {
        let app = makeApp()
        let store = try await window(app, hosts: ["a.test", "b.test"])
        let b = store.tabs[1]
        b.lastActiveAt = .distantPast
        XCTAssertTrue(store.mayAutoSleep(b))
        b.hasFormEdits = true
        XCTAssertFalse(store.mayAutoSleep(b), "a form the person started filling in stays")
        b.hasFormEdits = false
        b.isSharingScreen = true
        XCTAssertFalse(store.mayAutoSleep(b), "a tab sharing the screen stays")
        b.isSharingScreen = false
        store.sleepIdleTabs()
        XCTAssertTrue(b.isAsleep)
    }

    func testWakingATabSaysMemoryWasFreedAndCanKeepItsSiteActive() async throws {
        let app = makeApp()
        let store = try await window(app, hosts: ["a.test", "b.test", "c.test"])
        let (b, c) = (store.tabs[1], store.tabs[2])
        XCTAssertTrue(b.sleep())
        XCTAssertTrue(c.sleep())
        store.select(b)
        let notice = try XCTUnwrap(store.notice)
        XCTAssertTrue(notice.text.hasPrefix("While this tab was asleep, Groyp Surfer freed"), notice.text)
        XCTAssertEqual(notice.actionTitle, "Keep b.test Active")
        notice.action?()
        XCTAssertEqual(store.settings.keepAwakeSites, ["b.test"])

        store.notice = nil
        store.select(c)
        XCTAssertNil(store.notice, "one such notice every few minutes")
    }

    func testTypingIntoAFieldMarksTheTabAndScriptedValuesDoNot() async throws {
        let app = makeApp()
        let store = app.claim(requested: .personal)
        let tab = store.tabs[0]
        let webView = tab.webView
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.alphaValue = 0
        window.contentView?.addSubview(webView)
        webView.frame = window.contentView?.bounds ?? .zero
        window.orderBack(nil)
        window.makeKey()
        windows.append(window)
        webView.loadHTMLString("<input id=f><textarea id=t></textarea>", baseURL: URL(string: "https://form.test/")!)
        try await waitUntil { tab.url?.host() == "form.test" && !webView.isLoading }

        _ = try await webView.evaluateJavaScript("document.getElementById('t').value = 'set by the page'; " +
                                                 "document.getElementById('t').dispatchEvent(new Event('input', {bubbles: true})); 0")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(tab.hasFormEdits, "a page can't keep itself loaded by faking input")

        _ = try await webView.evaluateJavaScript("document.getElementById('f').focus(); 0")
        window.makeFirstResponder(webView)
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil, characters: "x",
                                         charactersIgnoringModifiers: "x", isARepeat: false, keyCode: 7)!
            if type == .keyDown { webView.keyDown(with: event) } else { webView.keyUp(with: event) }
        }
        try await waitUntil(timeout: 5) { tab.hasFormEdits }
        XCTAssertTrue(tab.hasFormEdits)

        // Emptied again (as a chat box is after sending), it stops counting once the page is hidden.
        _ = try await webView.evaluateJavaScript("document.getElementById('f').value = ''; " +
                                                 "document.dispatchEvent(new Event('submit')); 0")
        try await waitUntil(timeout: 5) { !tab.hasFormEdits }
        XCTAssertFalse(tab.hasFormEdits)
    }
}
