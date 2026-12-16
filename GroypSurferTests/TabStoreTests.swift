import XCTest
import WebKit
@testable import GroypSurfer

/// Tab lifecycle tests. These create real WKWebViews (hosted in the app) but use
/// restored/pending tabs, which don't touch the network until activated.
@MainActor
final class TabStoreTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "groyp.tests.tabs"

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

    func testQuotedSelectionStaysWhenThePageIsNotFocused() {
        let tab = makeStore().tabs[0]
        tab.noteQuote("  the blue one  ")
        XCTAssertEqual(tab.quotedSelection, "the blue one")
        tab.noteQuote("")
        XCTAssertEqual(tab.quotedSelection, "the blue one")
        tab.dropQuotedSelection()
        XCTAssertEqual(tab.quotedSelection, "")
        XCTAssertTrue(SelectionQuote.sameDocument(
            URL(string: "https://shop.example/item#price")!,
            URL(string: "https://shop.example/item")!
        ))
        XCTAssertFalse(SelectionQuote.sameDocument(
            URL(string: "https://shop.example/item")!,
            URL(string: "https://shop.example/other")!
        ))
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
        XCTAssertFalse(suffix.contains("Groyp"), "no brand in the user agent")
        let sources = Set(tab.webView.configuration.userContentController.userScripts.map(\.source))
        let expected: Set<String> = [YouTubeAdBlock.pageSource, PrimeVideoAdBlock.pageSource, RumbleAdBlock.pageSource,
                                     ViewportMetrics.pageSource, LinkContext.pageSource,
                                     SelectionQuote.pageSource, PagePaint.pageSource, FocusedVideo.pageSource,
                                     PictureInPicture.pageSource, FormEdits.pageSource, PrivacyControls.gpcScript.source,
                                     PasswordForms.pageSource]
        // On failure, name the scripts by their first line instead of dumping every source.
        XCTAssertEqual(sources, expected, "differs: \(sources.symmetricDifference(expected).map { String($0.prefix(120)) })")
    }

    func testWebViewsAllowPictureInPicture() {
        // Off by default on macOS; without it requestPictureInPicture() throws NotSupportedError.
        let tab = makeStore().tabs[0]
        let prefs = tab.webView.configuration.preferences
        XCTAssertEqual(prefs.value(forKey: "_allowsPictureInPictureMediaPlayback") as? Bool, true)
    }

    /// Runs `PictureInPicture.autoFloatRule` on stand-in videos in a 1000×800 window.
    func testAutoFloatSkipsMutedLoopingAndFiniteVideos() async throws {
        let webView = WKWebView()
        func floats(_ video: String, box: String = "{width: 700, height: 600}") async throws -> Bool {
            let body = PictureInPicture.autoFloatRule + """
            var base = {paused: false, ended: false, readyState: 4, muted: false, volume: 1, loop: false, duration: 120};
            return qualifies(Object.assign(base, \(video)), \(box), 1000, 800);
            """
            return try await webView.callAsyncJavaScript(body, contentWorld: .page) as? Bool ?? false
        }
        let tooSmall = "{width: 150, height: 100}"
        var cases: [(String, String, Bool, String)] = []
        cases.append(("{}", "{width: 700, height: 600}", true, "playing with sound"))
        cases.append(("{muted: true, loop: true}", "{width: 700, height: 600}", false, "looping background video (claude.ai)"))
        cases.append(("{muted: true}", "{width: 700, height: 600}", false, "muted clip with an end"))
        cases.append(("{muted: true, duration: Infinity}", "{width: 700, height: 600}", true, "muted live stream"))
        cases.append(("{muted: true, duration: Infinity}", "{width: 300, height: 200}", false, "small muted live preview"))
        cases.append(("{volume: 0}", "{width: 700, height: 600}", false, "volume at zero"))
        cases.append(("{paused: true}", "{width: 700, height: 600}", false, "paused"))
        cases.append(("{}", tooSmall, false, "too small"))
        for (video, box, expected, name) in cases {
            let result = try await floats(video, box: box)
            XCTAssertEqual(result, expected, name)
        }
    }

    func testAutomaticPictureInPictureIsOnByDefault() {
        XCTAssertTrue(makeStore().settings.autoPictureInPicture)
    }

    func testLeavingATabWithAPlayingVideoKeepsItInTheWindowToFloat() {
        let store = makeStore()
        let playing = store.tabs[0]
        playing.load(URL(string: "https://example.com/video")!)
        playing.isPlayingVideo = true
        let other = store.newTab()
        XCTAssertEqual(store.selectedID, other.id)
        XCTAssertEqual(store.floatingBackstageTab?.id, playing.id)
    }

    func testNoFloatWhenTheSettingIsOff() {
        let store = makeStore()
        store.settings.autoPictureInPicture = false
        let playing = store.tabs[0]
        playing.load(URL(string: "https://example.com/video")!)
        playing.isPlayingVideo = true
        store.newTab()
        XCTAssertNil(store.floatingBackstageTab)
    }

    func testLoadWaitsUntilTheWebViewHasAFrame() {
        let tab = makeStore().tabs[0]
        tab.load(URL(string: "https://example.com/")!)
        XCTAssertEqual(tab.loadRequestCount, 1)
        XCTAssertFalse(tab.handedLoadToWebKit)
        XCTAssertTrue(tab.isLoading)
        let host = WebHostView(frame: CGRect(x: 0, y: 0, width: 900, height: 600))
        host.attach(tab.webView)
        XCTAssertTrue(tab.handedLoadToWebKit)
        XCTAssertGreaterThan(tab.webView.bounds.width, 1)
    }

    func testWebContentCrashReloadsOnceBeforePainting() {
        let tab = makeStore().tabs[0]
        XCTAssertFalse(tab.reloadAfterWebContentCrash())
        tab.load(URL(string: "https://example.com/")!)
        XCTAssertTrue(tab.reloadAfterWebContentCrash())
        XCTAssertEqual(tab.loadRequestCount, 2)
        XCTAssertFalse(tab.reloadAfterWebContentCrash())
        XCTAssertEqual(tab.loadRequestCount, 2)
        tab.noteMainFramePainted()
        XCTAssertTrue(tab.reloadAfterWebContentCrash())
        XCTAssertEqual(tab.loadRequestCount, 3)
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

    func testClosingTheLastTabClosesTheWindow() {
        let store = makeStore(restoring: ["https://a.example/", "https://b.example/"])
        var closes = 0
        store.onCloseLastTab = { closes += 1 }
        store.closeSelected() // another tab is left → no window close
        XCTAssertEqual(closes, 0)
        XCTAssertEqual(store.tabs.count, 1)
        XCTAssertFalse(store.tabs[0].isStartPage)
        store.closeSelected() // the only tab is a real page → the window closes, no start page swapped in
        XCTAssertEqual(closes, 1)
        XCTAssertEqual(store.tabs.count, 1, "the window takes its last tab with it")
    }

    func testPageScriptClosingTheOnlyTabClosesTheWindow() {
        let store = makeStore(restoring: ["https://a.example/"])
        var closes = 0
        store.onCloseLastTab = { closes += 1 }
        let tab = store.tabs[0]
        tab.controller.webViewDidClose(tab.webView)
        XCTAssertEqual(closes, 1)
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

    func testReopenAnyClosedTabFromTheHistoryMenu() {
        let store = makeStore(restoring: ["https://a.example/", "https://b.example/", "https://c.example/"], selected: 0)
        store.closeTab(store.tabs[1]) // b
        store.closeTab(store.tabs[1]) // c
        store.reopenClosedTab(store.closedTabs[0]) // b, not the most recent
        XCTAssertEqual(store.selectedTab?.displayURL?.absoluteString, "https://b.example/")
        XCTAssertEqual(store.closedTabs.map(\.url.absoluteString), ["https://c.example/"])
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

    func testBackFromAPageOpenedOnTheNewTabReturnsThere() {
        let store = makeStore()
        let tab = store.tabs[0]
        let page = URL(string: "https://example.com/")!
        store.navigateSelected(to: page)
        XCTAssertFalse(tab.isStartPage)
        XCTAssertTrue(tab.canGoBack)
        XCTAssertFalse(tab.canGoForward)

        tab.goBack()
        XCTAssertTrue(tab.isStartPage)
        XCTAssertNil(tab.displayURL)
        XCTAssertEqual(tab.displayTitle, "New Tab")
        XCTAssertFalse(tab.canGoBack)
        XCTAssertTrue(tab.canGoForward)

        tab.goForward()
        XCTAssertFalse(tab.isStartPage)
        XCTAssertEqual(tab.displayURL, page)
        XCTAssertTrue(tab.canGoBack)
        XCTAssertFalse(tab.canGoForward)

        tab.goBack()
        tab.goBack()
        XCTAssertTrue(tab.isStartPage)
        XCTAssertFalse(tab.canGoBack)
    }

    func testOpenInNewTabDoesNotInventANewTabBehindIt() {
        let store = makeStore()
        let tab = store.newTab(url: URL(string: "https://example.com/")!, focusAddressBar: false)
        XCTAssertFalse(tab.isStartPage)
        XCTAssertFalse(tab.canGoBack)
        tab.goBack()
        XCTAssertFalse(tab.isStartPage)
    }

    func testRestoredPageDoesNotGoBackToTheNewTab() {
        let store = makeStore(restoring: ["https://a.example/"])
        XCTAssertFalse(store.selectedTab?.canGoBack ?? true)
        store.selectedTab?.goBack()
        XCTAssertEqual(store.selectedTab?.displayURL?.absoluteString, "https://a.example/")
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

        XCTAssertEqual(store.submitAddress("what is a monad?"), .prompt("what is a monad?"))
        XCTAssertEqual(tab.displayURL?.absoluteString, "https://www.perplexity.ai/search?q=what%20is%20a%20monad?",
                       "non-URL text searches with the default engine")

        store.settings.searchEngine = .google
        store.submitAddress("swift enums")
        XCTAssertEqual(tab.displayURL?.absoluteString, "https://www.google.com/search?q=swift%20enums")
    }

    func testBlankComposerDoesNotSend() {
        let store = makeStore()
        store.assistant.draft = "  \n\t"
        store.sendPanelDraft()
        XCTAssertEqual(store.assistant.draft, "  \n\t")
        XCTAssertTrue(store.assistant.transcript.items.isEmpty)
    }

    func testStageTypedReplacesAPlacedDraft() {
        let store = makeStore()
        store.assistant.placeDraft("first")
        store.assistant.stageTyped("Summarize this tab")
        XCTAssertEqual(store.assistant.draft, "Summarize this tab")
    }

    func testAskingDoesNotShareThePage() async {
        let store = makeStore()
        store.submitAddress("example.com")
        let tab = store.tabs[0]
        await store.askInPanel("what is a monad?")
        XCTAssertEqual(store.assistant.draft, "what is a monad?", "the draft is the question alone, with no page brief")
        XCTAssertFalse(store.assistant.isSharing(tab))
    }

    func testSharingIsBoundToOneTabAndSite() async {
        let store = makeStore()
        store.submitAddress("example.com")
        let tab = store.tabs[0]
        await store.askInPanel("What is on this page?", sharePage: true)
        XCTAssertTrue(store.assistant.isSharing(tab))

        store.submitAddress("bank.example.org")
        XCTAssertFalse(store.assistant.isSharing(tab), "a new site in the same tab is not shared without asking")

        store.assistant.shareTab(tab)
        XCTAssertTrue(store.assistant.isSharing(tab))
        store.assistant.stopSharing()
        XCTAssertFalse(store.assistant.isSharing(tab))
    }

    func testNewChatStopsSharing() async {
        let store = makeStore()
        store.submitAddress("example.com")
        let tab = store.tabs[0]
        store.assistant.shareTab(tab)
        store.assistant.briefedTabKey = "x"
        store.assistant.newChat()
        XCTAssertFalse(store.assistant.isSharing(tab))
        XCTAssertEqual(store.assistant.briefedTabKey, "")
    }

    func testDestinationBadgeNamesTheBackend() {
        let store = makeStore()
        store.settings.assistantBackend = "grok"
        XCTAssertEqual(store.assistant.destination?.label, "Cloud: xAI")
        store.settings.assistantBackend = "claude"
        XCTAssertEqual(store.assistant.destination?.label, "Cloud: Anthropic")
        store.settings.assistantBackend = "local"
        XCTAssertEqual(store.assistant.destination?.label, "On-device")
        XCTAssertEqual(store.assistant.destination?.onDevice, true)
        store.settings.assistantBackend = ""
        XCTAssertNil(store.assistant.destination)
    }

    func testAskGrokDraftsURLLookingTextWithoutNavigating() async {
        let store = makeStore()
        let result = await store.askInPanel("example.com")
        XCTAssertTrue(store.assistantPanelOpen)
        XCTAssertNotEqual(store.tabs[0].displayURL?.host(), "example.com")
        XCTAssertEqual(result["method"] as? String, "composer")
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(result["sent"] as? Bool, false)
        XCTAssertEqual(store.assistant.draft, "example.com")
        XCTAssertTrue(store.assistant.transcript.items.isEmpty)
        XCTAssertEqual(store.tabs[0].loadRequestCount, 0)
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
