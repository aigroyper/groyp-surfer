import XCTest
@testable import Parallax

@MainActor
final class NewTabSettingsTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        UserDefaults(suiteName: "parallax.tests.newtab.\(UUID().uuidString)")!
    }

    func testDefaults() {
        let s = BrowserSettings(defaults: freshDefaults())
        XCTAssertTrue(s.showAssistantPrompt)
        XCTAssertEqual(s.appearance, .dark)
        XCTAssertTrue(s.startShortcuts.isEmpty, "the new-tab page starts with no tiles")
    }

    func testOldBuiltInTilesAreRemovedAndYourOwnStay() throws {
        let d = freshDefaults()
        let mine = try XCTUnwrap(StartShortcut.make(title: "Wiki", address: "en.wikipedia.org"))
        let saved = [
            StartShortcut(id: "x", title: "X", url: URL(string: "https://x.com/")!),
            mine,
            StartShortcut(id: "grok", title: "Grok", url: URL(string: "https://grok.com/")!),
        ]
        d.set(try JSONEncoder().encode(saved), forKey: "settings.newTab.shortcuts")
        d.set(2, forKey: "settings.newTab.shortcutsRevision")
        XCTAssertEqual(BrowserSettings(defaults: d).startShortcuts, [mine])
        // Runs once: a tile with an old id added later is not removed again.
        let s = BrowserSettings(defaults: d)
        s.startShortcuts.append(StartShortcut(id: "x", title: "X", url: URL(string: "https://x.com/")!))
        XCTAssertEqual(BrowserSettings(defaults: d).startShortcuts.count, 2)
    }

    func testSettingsPersistAcrossInstances() throws {
        let d = freshDefaults()
        let s = BrowserSettings(defaults: d)
        s.showAssistantPrompt = false
        s.appearance = .light
        XCTAssertTrue(s.addShortcut(title: "Docs", address: "developer.apple.com"))
        XCTAssertTrue(s.addShortcut(title: "Wiki", address: "en.wikipedia.org"))
        let wiki = try XCTUnwrap(s.startShortcuts.last?.id)
        s.moveShortcut(id: wiki, by: -1)

        let reloaded = BrowserSettings(defaults: d)
        XCTAssertFalse(reloaded.showAssistantPrompt)
        XCTAssertEqual(reloaded.appearance, .light)
        XCTAssertEqual(reloaded.startShortcuts.map(\.title), ["Wiki", "Docs"])
        XCTAssertEqual(reloaded.startShortcuts.first?.url.absoluteString, "https://en.wikipedia.org")
    }

    func testEmptyShortcutListPersists() {
        let d = freshDefaults()
        let s = BrowserSettings(defaults: d)
        XCTAssertTrue(s.addShortcut(title: "Wiki", address: "en.wikipedia.org"))
        s.startShortcuts.forEach { s.removeShortcut(id: $0.id) }
        XCTAssertTrue(BrowserSettings(defaults: d).startShortcuts.isEmpty)
    }

    func testShortcutAddressValidation() {
        XCTAssertEqual(StartShortcut.make(title: "", address: "www.github.com")?.title, "github.com")
        XCTAssertEqual(StartShortcut.make(title: " GH ", address: "https://github.com/x")?.url.absoluteString, "https://github.com/x")
        XCTAssertNotNil(StartShortcut.make(title: "", address: "http://localhost:3000"))
        XCTAssertNil(StartShortcut.make(title: "", address: ""))
        XCTAssertNil(StartShortcut.make(title: "", address: "not a url"))
        XCTAssertNil(StartShortcut.make(title: "", address: "javascript:alert(1)"))
        XCTAssertNil(StartShortcut.make(title: "", address: "file:///etc/passwd"))
        XCTAssertNil(StartShortcut.make(title: "", address: "foo"))
    }

    func testDigitSelectsNthShortcut() {
        XCTAssertEqual(StartShortcutKey.match(charactersIgnoringModifiers: "1", shift: false)?.index, 0)
        XCTAssertEqual(StartShortcutKey.match(charactersIgnoringModifiers: "1", shift: false)?.newTab, false)
        XCTAssertEqual(StartShortcutKey.match(charactersIgnoringModifiers: "1", shift: true)?.newTab, true)
        XCTAssertEqual(StartShortcutKey.match(charactersIgnoringModifiers: "9", shift: false)?.index, 8)
        XCTAssertNil(StartShortcutKey.match(charactersIgnoringModifiers: "0", shift: false))
        XCTAssertNil(StartShortcutKey.match(charactersIgnoringModifiers: "!", shift: true))
        XCTAssertNil(StartShortcutKey.match(charactersIgnoringModifiers: "a", shift: false))
        XCTAssertNil(StartShortcutKey.match(charactersIgnoringModifiers: "", shift: false))
    }

    func testStockListFromAnOlderVersionIsEmptied() {
        let d = freshDefaults()
        let stock = ["x", "youtube", "americafirst", "spotify", "grok", "amazon"].map {
            StartShortcut(id: $0, title: $0, url: URL(string: "https://\($0).example/")!)
        }
        d.set(try? JSONEncoder().encode(stock), forKey: BrowserSettings.Keys.shortcuts)
        d.set(2, forKey: BrowserSettings.Keys.shortcutsRevision)
        XCTAssertTrue(BrowserSettings(defaults: d).startShortcuts.isEmpty)
        XCTAssertTrue(BrowserSettings(defaults: d).startShortcuts.isEmpty, "the cleared list is saved")
    }

    func testCustomizedShortcutListKeepsOnlyYourTiles() {
        let d = freshDefaults()
        let wiki = StartShortcut(id: "wiki", title: "Wiki", url: URL(string: "https://en.wikipedia.org/")!)
        let saved = [
            StartShortcut(id: "x", title: "X", url: URL(string: "https://x.com/")!),
            StartShortcut(id: "amazon", title: "Amazon", url: URL(string: "https://www.amazon.com/")!),
            wiki,
        ]
        d.set(try? JSONEncoder().encode(saved), forKey: BrowserSettings.Keys.shortcuts)
        XCTAssertEqual(BrowserSettings(defaults: d).startShortcuts, [wiki])
    }

    func testAmericaFirstMark() {
        let njf = StartShortcut.make(title: "America First NJF", address: "https://rumble.com/c/nickjfuentes/livestreams?e9s=src_v1_sa")
        XCTAssertEqual(njf?.usesAFMark, true)
        XCTAssertEqual(StartShortcut.make(title: "Rumble", address: "https://rumble.com")?.usesAFMark, false)
        XCTAssertEqual(StartShortcut.make(title: "X", address: "https://x.com/")?.usesAFMark, false)
    }

    func testShortcutLimit() {
        let s = BrowserSettings(defaults: freshDefaults())
        while s.startShortcuts.count < StartShortcut.maxCount { XCTAssertTrue(s.addShortcut(title: "", address: "a\(s.startShortcuts.count).com")) }
        XCTAssertFalse(s.addShortcut(title: "", address: "one-more.com"))
    }
}
