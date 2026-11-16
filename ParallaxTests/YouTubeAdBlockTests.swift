import WebKit
import XCTest
@testable import Parallax

@MainActor
final class YouTubeAdBlockTests: XCTestCase {
    func testHostMatching() {
        for host in ["youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com",
                     "www.youtube-nocookie.com", "youtu.be"] {
            XCTAssertTrue(YouTubeAdBlock.isYouTubeHost(host), host)
        }
        for host in ["youtu.be.evil.com", "notyoutube.com", "youtube.com.evil.com", "example.com", ""] {
            XCTAssertFalse(YouTubeAdBlock.isYouTubeHost(host), host)
        }
        XCTAssertTrue(YouTubeAdBlock.isYouTubePage(URL(string: "https://www.youtube.com/watch?v=abc")))
        XCTAssertFalse(YouTubeAdBlock.isYouTubePage(URL(string: "https://example.com/watch?v=abc")))
        XCTAssertFalse(YouTubeAdBlock.isYouTubePage(URL(string: "file:///tmp/youtube.com")))
        XCTAssertFalse(YouTubeAdBlock.isYouTubePage(nil))
    }

    func testSettingDefaultsOnAndPersists() {
        let defaults = UserDefaults(suiteName: "parallax.tests.yt.\(UUID().uuidString)")!
        let settings = BrowserSettings(defaults: defaults)
        XCTAssertTrue(settings.blockYouTubeAds)
        settings.blockYouTubeAds = false
        XCTAssertFalse(BrowserSettings(defaults: defaults).blockYouTubeAds)
    }

    func testScriptInstalledOnlyWhenEnabled() {
        let on = makeStore(blockAds: true)
        let onScripts = on.tabs[0].webView.configuration.userContentController.userScripts
        let yt = onScripts.first { $0.source == YouTubeAdBlock.pageSource }
        XCTAssertNotNil(yt)
        XCTAssertFalse(yt!.isForMainFrameOnly)
        XCTAssertTrue(yt!.source.contains("get_midroll"))
        XCTAssertTrue(yt!.source.contains("emptyAd"))

        let off = makeStore(blockAds: false)
        let offScripts = off.tabs[0].webView.configuration.userContentController.userScripts
        XCTAssertFalse(offScripts.contains { $0.source == YouTubeAdBlock.pageSource })
    }

    func testRulesAreValidBlockRules() throws {
        let data = Data(YouTubeAdBlock.rulesJSON.utf8)
        let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertFalse(rules.isEmpty)
        for rule in rules {
            let trigger = try XCTUnwrap(rule["trigger"] as? [String: Any])
            let filter = try XCTUnwrap(trigger["url-filter"] as? String)
            XCTAssertFalse(filter.isEmpty)
            _ = try NSRegularExpression(pattern: filter)
            let action = try XCTUnwrap(rule["action"] as? [String: Any])
            XCTAssertEqual(action["type"] as? String, "block")
            XCTAssertNotNil(trigger["if-domain"] as? [String])
        }
    }

    func testRulesCompile() async throws {
        let store = try XCTUnwrap(WKContentRuleListStore.default())
        let list: WKContentRuleList = try await withCheckedThrowingContinuation { cont in
            store.compileContentRuleList(forIdentifier: YouTubeAdBlock.ruleIdentifier,
                                          encodedContentRuleList: YouTubeAdBlock.rulesJSON) { list, error in
                if let list { cont.resume(returning: list) }
                else { cont.resume(throwing: error ?? URLError(.cannotParseResponse)) }
            }
        }
        XCTAssertEqual(list.identifier, YouTubeAdBlock.ruleIdentifier)
    }

    /// Opening the assistant publishes settings. Rebuilding scripts must not reuse a WKUserScript.
    func testReinstallingAdScriptsDoesNotCrash() {
        let defaults = UserDefaults(suiteName: "parallax.tests.yt.reinstall.\(UUID().uuidString)")!
        let settings = BrowserSettings(defaults: defaults)
        settings.blockYouTubeAds = true
        settings.blockPrimeVideoAds = true
        let bridge = PageScriptHost(settings: settings)
        settings.assistantPanelOpen = true
        bridge.applySettings()
        settings.blockYouTubeAds = false
        bridge.applySettings()
        settings.blockYouTubeAds = true
        bridge.applySettings()
        let sources = bridge.contentController.userScripts.map(\.source)
        XCTAssertTrue(sources.contains(YouTubeAdBlock.pageSource))
        XCTAssertTrue(sources.contains(PrimeVideoAdBlock.pageSource))
    }

    /// The "Ad blockers are not allowed" dialog is dropped from YouTube's data, and removed if it
    /// still mounts, with the paused video resumed.
    func testEnforcementDialogIsScrubbedAndDismissed() async throws {
        let config = WKWebViewConfiguration()
        config.userContentController.addUserScript(YouTubeAdBlock.pageScript)
        let webView = WKWebView(frame: .zero, configuration: config)
        let loaded = NavigationWaiter()
        webView.navigationDelegate = loaded
        webView.loadHTMLString("<html><head></head><body></body></html>", baseURL: URL(string: "https://www.youtube.com/watch?v=x"))
        await loaded.wait()

        let parsed = try await webView.evaluateJavaScript("""
            JSON.stringify(JSON.parse('{"auxiliaryUi":{"messageRenderers":{"enforcementMessageViewModel":{"title":"x"}}},"adPlacements":[1],"videoDetails":{"title":"v"}}'))
            """) as? String
        XCTAssertEqual(parsed, #"{"auxiliaryUi":{"messageRenderers":{}},"adPlacements":[],"videoDetails":{"title":"v"}}"#)

        _ = try await webView.evaluateJavaScript("""
            var d = document.createElement('tp-yt-paper-dialog');
            d.appendChild(document.createElement('ytd-enforcement-message-view-model'));
            document.body.appendChild(d); 1
            """)
        try await Task.sleep(for: .milliseconds(200))
        let left = try await webView.evaluateJavaScript("document.querySelectorAll('tp-yt-paper-dialog, ytd-enforcement-message-view-model').length") as? Int
        XCTAssertEqual(left, 0)
    }

    private func makeStore(blockAds: Bool) -> TabStore {
        let defaults = UserDefaults(suiteName: "parallax.tests.yt.store.\(UUID().uuidString)")!
        let settings = BrowserSettings(defaults: defaults)
        settings.blockYouTubeAds = blockAds
        return TabStore(session: nil, prompter: ScriptedPrompter(), restore: false, settings: settings)
    }
}

@MainActor
private final class NavigationWaiter: NSObject, WKNavigationDelegate {
    private var done = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if done { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        done = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}
