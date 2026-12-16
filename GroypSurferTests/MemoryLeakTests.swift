import AppKit
import WebKit
import XCTest
@testable import GroypSurfer

/// Closed tabs, slept pages and closed windows must let go of their objects. A web view that
/// stays alive keeps its Web Content process and the whole page in memory.
@MainActor
final class MemoryLeakTests: XCTestCase {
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

    /// Lets queued main-thread work and autorelease pools finish, until `released` is true.
    private func settle(until released: () -> Bool) async {
        for _ in 0..<40 where !released() {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    func testClosedTabReleasesTabAndWebView() async {
        let store = makeStore()
        weak var tab: BrowserTab?
        weak var webView: WKWebView?
        do {
            let opened = store.newTab(focusAddressBar: false)
            await loadPage(opened, path: "closed")
            tab = opened
            webView = opened.webView
            store.closeTab(opened)
        }
        await settle { tab == nil && webView == nil }
        XCTAssertNil(tab, "a closed tab is released")
        XCTAssertNil(webView, "a closed tab's web view is released")
    }

    /// SwiftUI can hold a closed tab for a long while (closures of rows and menus it removed).
    /// Its page must go anyway: the web view is what keeps a Web Content process alive.
    func testClosedTabStillHeldByTheUIReleasesItsWebView() async {
        let store = makeStore()
        let opened = store.newTab(focusAddressBar: false)
        await loadPage(opened, path: "held")
        weak var webView: WKWebView?
        do { webView = opened.webView }
        store.closeTab(opened)
        await settle { webView == nil }
        XCTAssertNil(webView, "the closed tab's page web view is released while the tab object lives on")
        XCTAssertNil(opened.webView.url, "what is left loads nothing")
        XCTAssertNil(opened.previewImage)
    }

    /// The page reports every right-click, but a page with its own context menu cancels
    /// WebKit's, so the web view never gets `willOpenMenu` to clear that hit. The hit must not
    /// keep the tab (and through it the web view) alive.
    func testRightClickWithoutAMenuDoesNotKeepTheClosedTabAlive() async {
        let store = makeStore()
        weak var tab: BrowserTab?
        weak var webView: WKWebView?
        do {
            let opened = store.newTab(focusAddressBar: false)
            await loadPage(opened, path: "context")
            let hit = LinkContext.Hit(link: URL(string: "https://example.test/x"), image: nil, selection: "", video: false)
            (opened.webView as? GroypWebView)?.noteContextHit(hit, tab: opened)
            tab = opened
            webView = opened.webView
            store.closeTab(opened)
        }
        await settle { tab == nil && webView == nil }
        XCTAssertNil(tab, "a right-click hit does not keep a closed tab alive")
        XCTAssertNil(webView, "nor its web view")
    }

    /// The warm-up web view's about:blank process is never reused by a tab: it goes once a tab
    /// hands WebKit a page, instead of holding a Web Content process for the whole session.
    func testWarmUpWebViewGoesWhenATabLoads() async {
        WebViewFactory.warm()
        XCTAssertNotNil(WebViewFactory.warmer)
        weak var warmer = WebViewFactory.warmer
        let store = makeStore()
        let tab = store.tabs[0]
        tab.webView.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        tab.load(URL(string: "https://example.test/warm")!)
        XCTAssertNil(WebViewFactory.warmer)
        await settle { warmer == nil }
        XCTAssertNil(warmer, "nothing else holds it")
    }

    func testSleepingTabReleasesItsOldWebView() async {
        let store = makeStore()
        let first = store.tabs[0]
        await loadPage(first, path: "asleep")
        store.newTab(focusAddressBar: false)
        weak var oldWebView: WKWebView?
        do {
            oldWebView = first.webView
            first.lastActiveAt = .distantPast
            store.sleepIdleTabs(force: true)
        }
        XCTAssertTrue(first.isAsleep)
        await settle { oldWebView == nil }
        XCTAssertNil(oldWebView, "a sleeping tab's page web view is released")
    }

    /// A page whose only media is a muted video (the autoplay clips of news and shopping sites)
    /// is quiet: no speaker on the tab, and Memory Saver may put it to sleep. One making sound
    /// stays awake.
    func testMutedMediaDoesNotKeepATabAwake() async throws {
        let store = makeStore()
        let tab = store.tabs[0]
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = tab.webView
        let audio = "data:audio/wav;base64," + Self.silentWAV().base64EncodedString()
        tab.webView.loadHTMLString(#"<html><body><audio src="\#(audio)" loop muted autoplay></audio></body></html>"#,
                                   baseURL: URL(string: "https://example.test/muted"))

        func waitForPlaying() async -> WKMediaPlaybackState {
            var state = WKMediaPlaybackState.none
            for _ in 0..<100 {
                try? await Task.sleep(for: .milliseconds(50))
                state = await tab.webView.requestMediaPlaybackState()
                if state == .playing { break }
            }
            return state
        }
        func refreshed() async {
            await withCheckedContinuation { done in tab.refreshAudible { _ in done.resume() } }
        }

        guard await waitForPlaying() == .playing else { throw XCTSkip("WebKit did not play the muted audio here") }
        await settle { !tab.isLoading && tab.url != nil }
        await refreshed()
        XCTAssertFalse(tab.isAudible, "muted media is quiet")
        XCTAssertTrue(tab.canSleep, "a quiet page may sleep")

        _ = try await tab.webView.evaluateJavaScript("const a = document.querySelector('audio'); a.muted = false; a.play(); 1")
        await settle { tab.isPlayingAudio == true }
        await refreshed()
        XCTAssertTrue(tab.isAudible, "unmuted media makes sound")
        XCTAssertFalse(tab.canSleep, "a page making sound stays awake")
    }

    /// One second of silence, 8 kHz 16-bit mono PCM. WebKit counts an unmuted audio track as
    /// sound whatever its level, so the test makes no noise.
    private static func silentWAV() -> Data {
        let rate = 8000, bytes = rate * 2
        func le<T: FixedWidthInteger>(_ v: T) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        var data = Data("RIFF".utf8) + le(UInt32(36 + bytes)) + Data("WAVEfmt ".utf8)
        data += le(UInt32(16)) + le(UInt16(1)) + le(UInt16(1)) + le(UInt32(rate)) + le(UInt32(rate * 2)) + le(UInt16(2)) + le(UInt16(16))
        return data + Data("data".utf8) + le(UInt32(bytes)) + Data(count: bytes)
    }
}
