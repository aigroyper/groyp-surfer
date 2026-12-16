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
    func testWarmUpWebViewGoesWhenATabLoads() {
        WebViewFactory.warm()
        XCTAssertNotNil(WebViewFactory.warmer)
        weak var warmer = WebViewFactory.warmer
        let store = makeStore()
        let tab = store.tabs[0]
        tab.webView.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        tab.load(URL(string: "https://example.test/warm")!)
        XCTAssertNil(WebViewFactory.warmer)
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
}
