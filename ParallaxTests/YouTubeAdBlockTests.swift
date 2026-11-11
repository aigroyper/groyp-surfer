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
        settings.offerToSavePasswords = false
        settings.suggestSavedLogins = false
        let bridge = PasswordBridge(store: .inMemory(), settings: settings)
        settings.grokPanelOpen = true
        bridge.applySettings()
        settings.blockYouTubeAds = false
        bridge.applySettings()
        settings.blockYouTubeAds = true
        bridge.applySettings()
        let sources = bridge.contentController.userScripts.map(\.source)
        XCTAssertTrue(sources.contains(YouTubeAdBlock.pageSource))
        XCTAssertTrue(sources.contains(PrimeVideoAdBlock.pageSource))
    }

    private func makeStore(blockAds: Bool) -> TabStore {
        let defaults = UserDefaults(suiteName: "parallax.tests.yt.store.\(UUID().uuidString)")!
        let settings = BrowserSettings(defaults: defaults)
        settings.blockYouTubeAds = blockAds
        settings.offerToSavePasswords = false
        settings.suggestSavedLogins = false
        return TabStore(session: nil, prompter: ScriptedPrompter(), restore: false, settings: settings, passwords: .inMemory())
    }
}
