import XCTest
@testable import GroypSurfer

@MainActor
final class SearchEngineDefaultTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        UserDefaults(suiteName: "search.engine.tests.\(UUID().uuidString)")!
    }

    func testPerplexityIsTheDefaultAndListedFirst() {
        XCTAssertEqual(SearchEngine.default, .perplexity)
        XCTAssertEqual(SearchEngine.allCases, [.perplexity, .duckDuckGo, .brave, .google])
        XCTAssertEqual(BrowserSettings(defaults: freshDefaults()).searchEngine, .perplexity)
    }

    /// Nothing is stored until the person picks an engine, so a profile that never picked one
    /// (everyone on the old DuckDuckGo default) now searches with Perplexity.
    func testNeverPickedFollowsTheNewDefaultAndStaysUnstored() {
        let defaults = freshDefaults()
        let settings = BrowserSettings(defaults: defaults)
        XCTAssertEqual(settings.searchEngine, .perplexity)
        XCTAssertNil(defaults.object(forKey: BrowserSettings.Keys.searchEngine), "loading does not write a choice")
    }

    /// A stored engine is one the person picked in Settings, DuckDuckGo included. It stays.
    func testAPickedEngineIsKept() {
        for engine in SearchEngine.allCases {
            let defaults = freshDefaults()
            defaults.set(engine.rawValue, forKey: BrowserSettings.Keys.searchEngine)
            XCTAssertEqual(BrowserSettings(defaults: defaults).searchEngine, engine)
        }
        let defaults = freshDefaults()
        BrowserSettings(defaults: defaults).searchEngine = .duckDuckGo
        XCTAssertEqual(defaults.string(forKey: BrowserSettings.Keys.searchEngine), "duckduckgo")
        XCTAssertEqual(BrowserSettings(defaults: defaults).searchEngine, .duckDuckGo)
    }

    func testUnknownStoredValueFallsBackToTheDefault() {
        let defaults = freshDefaults()
        defaults.set("altavista", forKey: BrowserSettings.Keys.searchEngine)
        XCTAssertEqual(BrowserSettings(defaults: defaults).searchEngine, .perplexity)
    }
}
