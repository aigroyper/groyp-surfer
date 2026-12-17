import XCTest
@testable import GroypSurfer

/// Tor windows search with their own engine (DuckDuckGo unless picked otherwise), at its onion
/// service when it has one. Every other window, private ones included, follows the profile's engine.
@MainActor
final class TorSearchTests: XCTestCase {
    private static let ddgOnion = "https://duckduckgogg42xjoc72x3sjasowoarfbgcmvfimaftt6twagswzczad.onion/"

    private func freshDefaults() -> UserDefaults {
        UserDefaults(suiteName: "groyp.tor.search.\(UUID().uuidString)")!
    }

    /// A Tor window whose Tor settings live in a throwaway suite, never the app's own defaults.
    private func torStore() -> TabStore {
        let store = TabStore(session: nil, prompter: ScriptedPrompter(), restore: false, profile: .tor)
        store.torSettings = TorSettings(defaults: freshDefaults())
        return store
    }

    func testTorDefaultIsDuckDuckGo() {
        XCTAssertEqual(SearchEngine.torDefault, .duckDuckGo)
        let defaults = freshDefaults()
        XCTAssertEqual(TorSettings(defaults: defaults).searchEngine, .duckDuckGo)
        XCTAssertNil(defaults.object(forKey: "tor.searchEngine"), "loading does not write a choice")
    }

    func testTorWindowSearchesDuckDuckGoOverItsOnionService() {
        let store = torStore()
        // The profile's engine is DuckDuckGo (the default) and stays that way for other windows.
        XCTAssertEqual(store.settings.searchEngine, .duckDuckGo)
        XCTAssertEqual(store.searchEngine, .duckDuckGo)
        XCTAssertEqual(store.webSearchURL(for: "  what is a monad?  ")?.absoluteString,
                       Self.ddgOnion + "?q=what%20is%20a%20monad?")
        store.settings.searchEngine = .google
        XCTAssertEqual(store.searchEngine, .duckDuckGo, "the profile's pick doesn't reach Tor windows")
        XCTAssertNil(store.webSearchURL(for: "   "))
    }

    func testTorWindowFollowsTheTorEnginePick() {
        let store = torStore()
        store.torSettings.searchEngine = .brave
        XCTAssertEqual(store.searchEngine, .brave)
        // Engines without an onion service are reached over Tor at their usual address.
        XCTAssertEqual(store.webSearchURL(for: "swift enums")?.absoluteString,
                       "https://search.brave.com/search?q=swift%20enums")
        store.torSettings.searchEngine = .perplexity
        XCTAssertEqual(store.webSearchURL(for: "swift")?.absoluteString, "https://www.perplexity.ai/search?q=swift")
    }

    func testPrivateAndNormalWindowsKeepTheProfileEngine() {
        for profile in [BrowserProfile.private, .personal] {
            let store = TabStore(session: nil, prompter: ScriptedPrompter(), restore: false, profile: profile)
            store.torSettings = TorSettings(defaults: freshDefaults())
            store.torSettings.searchEngine = .google
            XCTAssertEqual(store.searchEngine, .duckDuckGo, "\(profile) follows the profile's engine")
            XCTAssertEqual(store.webSearchURL(for: "monad")?.absoluteString, "https://duckduckgo.com/?q=monad")
            store.settings.searchEngine = .perplexity
            XCTAssertEqual(store.webSearchURL(for: "monad")?.absoluteString, "https://www.perplexity.ai/search?q=monad")
            store.settings.searchEngine = .duckDuckGo
            XCTAssertEqual(store.webSearchURL(for: "monad")?.absoluteString, "https://duckduckgo.com/?q=monad",
                           "outside Tor, DuckDuckGo is its usual address, not the onion")
        }
    }

    func testPrivateWindowAddressBarSearchUsesTheProfileEngine() {
        let store = TabStore(session: nil, prompter: ScriptedPrompter(), restore: false, profile: .private)
        store.torSettings = TorSettings(defaults: freshDefaults())
        let tab = store.tabs[0]
        XCTAssertEqual(store.submitAddress("what is a monad?"), .prompt("what is a monad?"))
        XCTAssertEqual(tab.displayURL?.absoluteString, "https://duckduckgo.com/?q=what%20is%20a%20monad?")
    }

    func testTorSearchEnginePersists() {
        let defaults = freshDefaults()
        let settings = TorSettings(defaults: defaults)
        settings.searchEngine = .google
        XCTAssertEqual(defaults.string(forKey: "tor.searchEngine"), "google")
        XCTAssertEqual(TorSettings(defaults: defaults).searchEngine, .google)
        settings.searchEngine = .duckDuckGo
        XCTAssertEqual(TorSettings(defaults: defaults).searchEngine, .duckDuckGo)

        let unknown = freshDefaults()
        unknown.set("altavista", forKey: "tor.searchEngine")
        XCTAssertEqual(TorSettings(defaults: unknown).searchEngine, .duckDuckGo)
    }

    func testWebSearchOnionOnlyOverTor() {
        XCTAssertEqual(WebSearch.url(for: "x", engine: .duckDuckGo)?.absoluteString, "https://duckduckgo.com/?q=x")
        XCTAssertEqual(WebSearch.url(for: "x", engine: .duckDuckGo, overTor: true)?.absoluteString, Self.ddgOnion + "?q=x")
        XCTAssertEqual(WebSearch.url(for: "x", engine: .google, overTor: true)?.absoluteString,
                       "https://www.google.com/search?q=x")
    }
}
