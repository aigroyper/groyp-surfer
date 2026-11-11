import WebKit
import XCTest
@testable import Parallax

@MainActor
final class PrimeVideoAdBlockTests: XCTestCase {
    func testPageMatching() {
        XCTAssertTrue(PrimeVideoAdBlock.isPrimeVideoPage(URL(string: "https://www.primevideo.com/detail/abc")))
        XCTAssertTrue(PrimeVideoAdBlock.isPrimeVideoPage(URL(string: "https://primevideo.com/")))
        XCTAssertTrue(PrimeVideoAdBlock.isPrimeVideoPage(URL(string: "https://www.amazon.com/gp/video/detail/abc")))
        XCTAssertTrue(PrimeVideoAdBlock.isPrimeVideoPage(URL(string: "https://www.amazon.co.uk/gp/video/storefront")))
        XCTAssertTrue(PrimeVideoAdBlock.isPrimeVideoPage(URL(string: "https://www.amazon.com/Amazon-Video/b/ref=x")))
        XCTAssertFalse(PrimeVideoAdBlock.isPrimeVideoPage(URL(string: "https://www.amazon.com/dp/B00TEST")))
        XCTAssertFalse(PrimeVideoAdBlock.isPrimeVideoPage(URL(string: "https://www.amazon.com/")))
        XCTAssertFalse(PrimeVideoAdBlock.isPrimeVideoPage(URL(string: "https://notamazon.com/gp/video")))
        XCTAssertFalse(PrimeVideoAdBlock.isPrimeVideoPage(URL(string: "https://amazon-adsystem.com/gp/video")))
        XCTAssertFalse(PrimeVideoAdBlock.isPrimeVideoPage(URL(string: "https://www.youtube.com/watch?v=abc")))
        XCTAssertFalse(PrimeVideoAdBlock.isPrimeVideoPage(nil))
    }

    func testSettingDefaultsOnAndPersists() {
        let defaults = UserDefaults(suiteName: "parallax.tests.prime.\(UUID().uuidString)")!
        let settings = BrowserSettings(defaults: defaults)
        XCTAssertTrue(settings.blockPrimeVideoAds)
        settings.blockPrimeVideoAds = false
        XCTAssertFalse(BrowserSettings(defaults: defaults).blockPrimeVideoAds)
    }

    func testScriptInstalledOnlyWhenEnabled() {
        let on = makeStore(blockAds: true)
        let script = on.tabs[0].webView.configuration.userContentController.userScripts
            .first { $0.source == PrimeVideoAdBlock.pageSource }
        XCTAssertNotNil(script)
        XCTAssertFalse(script!.isForMainFrameOnly)

        let off = makeStore(blockAds: false)
        XCTAssertFalse(off.tabs[0].webView.configuration.userContentController.userScripts
            .contains { $0.source == PrimeVideoAdBlock.pageSource })
    }

    func testScriptRewritesPlaybackResponses() {
        let source = PrimeVideoAdBlock.pageSource
        XCTAssertTrue(source.contains("Response.prototype.json"))
        XCTAssertTrue(source.contains("XMLHttpRequest.prototype"))
        XCTAssertTrue(source.contains("HTMLMediaElement.prototype"))
        XCTAssertTrue(source.contains("type === \"Main\""))
        XCTAssertTrue(source.contains("getVideoAds"))
        XCTAssertTrue(source.contains("budget("))
        XCTAssertTrue(source.contains("1200"))
        XCTAssertTrue(source.contains("SupplementalProperty"))
        XCTAssertTrue(source.contains("currentTime"))
    }

    func testRulesCompile() async throws {
        let data = Data(PrimeVideoAdBlock.rulesJSON.utf8)
        let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertFalse(rules.isEmpty)
        for rule in rules {
            let trigger = try XCTUnwrap(rule["trigger"] as? [String: Any])
            let filter = try XCTUnwrap(trigger["url-filter"] as? String)
            _ = try NSRegularExpression(pattern: filter)
            let scoped = (trigger["if-domain"] as? [String]) ?? (trigger["if-top-url"] as? [String])
            XCTAssertNotNil(scoped)
        }
        let store = try XCTUnwrap(WKContentRuleListStore.default())
        let list: WKContentRuleList = try await withCheckedThrowingContinuation { cont in
            store.compileContentRuleList(forIdentifier: PrimeVideoAdBlock.ruleIdentifier,
                                          encodedContentRuleList: PrimeVideoAdBlock.rulesJSON) { list, error in
                if let list { cont.resume(returning: list) }
                else { cont.resume(throwing: error ?? URLError(.cannotParseResponse)) }
            }
        }
        XCTAssertEqual(list.identifier, PrimeVideoAdBlock.ruleIdentifier)
    }

    private func makeStore(blockAds: Bool) -> TabStore {
        let defaults = UserDefaults(suiteName: "parallax.tests.prime.store.\(UUID().uuidString)")!
        let settings = BrowserSettings(defaults: defaults)
        settings.blockPrimeVideoAds = blockAds
        settings.blockYouTubeAds = false
        settings.offerToSavePasswords = false
        settings.suggestSavedLogins = false
        return TabStore(session: nil, prompter: ScriptedPrompter(), restore: false, settings: settings, passwords: .inMemory())
    }
}
