import WebKit
import XCTest
@testable import Parallax

@MainActor
final class RumbleAdBlockTests: XCTestCase {
    func testPageMatching() {
        XCTAssertTrue(RumbleAdBlock.isRumblePage(URL(string: "https://rumble.com/v7ij74s-viewer-question.html")))
        XCTAssertTrue(RumbleAdBlock.isRumblePage(URL(string: "https://www.rumble.com/")))
        XCTAssertFalse(RumbleAdBlock.isRumblePage(URL(string: "https://notrumble.com/")))
        XCTAssertFalse(RumbleAdBlock.isRumblePage(URL(string: "https://rumble.com.evil.test/")))
        XCTAssertFalse(RumbleAdBlock.isRumblePage(URL(string: "https://www.youtube.com/watch?v=abc")))
        XCTAssertFalse(RumbleAdBlock.isRumblePage(nil))
    }

    func testSettingDefaultsOnAndPersists() {
        let defaults = UserDefaults(suiteName: "parallax.tests.rumble.\(UUID().uuidString)")!
        let settings = BrowserSettings(defaults: defaults)
        XCTAssertTrue(settings.blockRumbleAds)
        settings.blockRumbleAds = false
        XCTAssertFalse(BrowserSettings(defaults: defaults).blockRumbleAds)
        XCTAssertTrue(BrowserSettings.profileKeys.contains("settings.rumble.blockAds"))
    }

    func testScriptInstalledOnlyWhenEnabled() {
        let on = makeStore(blockAds: true)
        let script = on.tabs[0].webView.configuration.userContentController.userScripts
            .first { $0.source == RumbleAdBlock.pageSource }
        XCTAssertNotNil(script)
        XCTAssertFalse(script!.isForMainFrameOnly)

        let off = makeStore(blockAds: false)
        XCTAssertFalse(off.tabs[0].webView.configuration.userContentController.userScripts
            .contains { $0.source == RumbleAdBlock.pageSource })
    }

    func testRulesCompileAndCoverAdServer() async throws {
        let data = Data(RumbleAdBlock.rulesJSON.utf8)
        let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        let filters = rules.compactMap { ($0["trigger"] as? [String: Any])?["url-filter"] as? String }
        for filter in filters { _ = try NSRegularExpression(pattern: filter) }

        func blocked(_ url: String) throws -> Bool {
            try filters.dropLast().contains { filter in
                let regex = try NSRegularExpression(pattern: filter)
                return regex.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)) != nil
            }
        }
        XCTAssertTrue(try blocked("https://a.ads.rmbl.ws/video?a=333&is_midroll=true"))
        XCTAssertTrue(try blocked("https://d4.ads.rmbl.ws/loader?a=12"))
        XCTAssertTrue(try blocked("https://imasdk.googleapis.com/js/sdkloader/ima3.js"))
        XCTAssertFalse(try blocked("https://rumble.com/hls-vod/5roQj17VxgM/playlist.m3u8"))
        XCTAssertFalse(try blocked("https://hugh.cdn.rumble.cloud/video/fwe2/71/s8/2/C/J/x/f/CJxfB.Faa.mp4"))
        XCTAssertFalse(try blocked("https://anonymized-metrics.rmbl.ws/v1/metrics"))

        let store = try XCTUnwrap(WKContentRuleListStore.default())
        let list: WKContentRuleList = try await withCheckedThrowingContinuation { cont in
            store.compileContentRuleList(forIdentifier: RumbleAdBlock.ruleIdentifier,
                                         encodedContentRuleList: RumbleAdBlock.rulesJSON) { list, error in
                if let list { cont.resume(returning: list) }
                else { cont.resume(throwing: error ?? URLError(.cannotParseResponse)) }
            }
        }
        XCTAssertEqual(list.identifier, RumbleAdBlock.ruleIdentifier)
    }

    /// The player's `embedJS/u3` record loses its ad slots and keeps everything else.
    func testScriptEmptiesAdPlanOnRumble() async throws {
        let result = try await run(base: "https://rumble.com/v7ij74s-test.html")
        XCTAssertEqual(result["ads"] as? Int, 0)
        XCTAssertEqual(result["midroll"] as? Bool, false)
        XCTAssertEqual(result["video"] as? String, "https://rumble.com/hls-vod/x/playlist.m3u8")
        XCTAssertEqual(result["pause"] as? Bool, true)
        XCTAssertEqual(result["other"] as? Int, 2)
    }

    func testScriptLeavesOtherSitesAlone() async throws {
        let result = try await run(base: "https://example.test/page")
        XCTAssertEqual(result["ads"] as? Int, 2)
        XCTAssertEqual(result["midroll"] as? Bool, true)
    }

    private func run(base: String) async throws -> [String: Any] {
        let config = WKWebViewConfiguration()
        config.userContentController.addUserScript(RumbleAdBlock.pageScript)
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.loadHTMLString("<html><body>test</body></html>", baseURL: URL(string: base))
        for _ in 0..<100 {
            if let ready = try? await webView.evaluateJavaScript("location.href !== 'about:blank' && document.readyState === 'complete' ? 'yes' : ''") as? String,
               ready == "yes" { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let probe = """
        (function () {
          var text = JSON.stringify({
            ua: { hls: { auto: { url: "https://rumble.com/hls-vod/x/playlist.m3u8" } } },
            a: { timeout: -1, aden: [1, 0, 1], ads: [{ timecode: 540, waterfall: [{ url: "https://a.ads.rmbl.ws/video?a=333" }] },
                                                    { timecode: 1080, waterfall: [] }],
                 ls_midroll: { waterfall: [{ url: "https://a.ads.rmbl.ws/video" }] },
                 pause_ads_params: { cvid: 1 } }
          });
          var j = JSON.parse(text);
          var other = JSON.parse('{"ads":[1,2]}');
          return JSON.stringify({ ads: j.a.ads.length, midroll: "ls_midroll" in j.a, video: j.ua.hls.auto.url,
                                  pause: "pause_ads_params" in j.a, other: other.ads.length });
        })()
        """
        let value = try await webView.evaluateJavaScript(probe)
        let json = try XCTUnwrap(value as? String)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    private func makeStore(blockAds: Bool) -> TabStore {
        let defaults = UserDefaults(suiteName: "parallax.tests.rumble.store.\(UUID().uuidString)")!
        let settings = BrowserSettings(defaults: defaults)
        settings.blockRumbleAds = blockAds
        settings.blockYouTubeAds = false
        settings.blockPrimeVideoAds = false
        return TabStore(session: nil, prompter: ScriptedPrompter(), restore: false, settings: settings)
    }
}
