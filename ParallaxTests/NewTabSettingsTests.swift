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
        XCTAssertEqual(s.startShortcuts, StartShortcut.defaults)
    }

    func testSettingsPersistAcrossInstances() {
        let d = freshDefaults()
        let s = BrowserSettings(defaults: d)
        s.showAssistantPrompt = false
        s.appearance = .light
        s.removeShortcut(id: "amazon")
        XCTAssertTrue(s.addShortcut(title: "Wiki", address: "en.wikipedia.org"))
        s.moveShortcut(id: "youtube", by: -1)

        let reloaded = BrowserSettings(defaults: d)
        XCTAssertFalse(reloaded.showAssistantPrompt)
        XCTAssertEqual(reloaded.appearance, .light)
        XCTAssertEqual(reloaded.startShortcuts.map(\.title), ["YouTube", "X", "America First NJF", "Spotify", "Grok", "Wiki"])
        XCTAssertEqual(reloaded.startShortcuts.last?.url.absoluteString, "https://en.wikipedia.org")
    }

    func testEmptyShortcutListPersists() {
        let d = freshDefaults()
        let s = BrowserSettings(defaults: d)
        s.startShortcuts.forEach { s.removeShortcut(id: $0.id) }
        XCTAssertTrue(BrowserSettings(defaults: d).startShortcuts.isEmpty)
        s.restoreDefaultShortcuts()
        XCTAssertEqual(BrowserSettings(defaults: d).startShortcuts, StartShortcut.defaults)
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

    func testLegacyShortcutListAdoptsNewDefaults() {
        let d = freshDefaults()
        let legacy = [
            StartShortcut(id: "x", title: "X", url: URL(string: "https://x.com/")!),
            StartShortcut(id: "youtube", title: "YouTube", url: URL(string: "https://www.youtube.com/")!),
            StartShortcut(id: "amazon", title: "Amazon", url: URL(string: "https://www.amazon.com/")!),
            StartShortcut(id: "D4CF8658-586E-4A40-A935-7C4519C1BBE5", title: "America First NJF", url: URL(string: "https://rumble.com/c/nickjfuentes/livestreams?e9s=src_v1_sa")!),
        ]
        d.set(try? JSONEncoder().encode(legacy), forKey: BrowserSettings.Keys.shortcuts)
        let s = BrowserSettings(defaults: d)
        XCTAssertEqual(s.startShortcuts.map(\.id), ["x", "youtube", "americafirst", "spotify", "grok", "amazon"])
        s.removeShortcut(id: "spotify")
        XCTAssertFalse(BrowserSettings(defaults: d).startShortcuts.contains { $0.id == "spotify" })
    }

    func testCustomizedShortcutListIsKept() {
        let d = freshDefaults()
        let wiki = StartShortcut(id: "wiki", title: "Wiki", url: URL(string: "https://en.wikipedia.org/")!)
        let saved = [
            StartShortcut(id: "x", title: "X", url: URL(string: "https://x.com/")!),
            StartShortcut(id: "amazon", title: "Amazon", url: URL(string: "https://www.amazon.com/")!),
            wiki,
        ]
        d.set(try? JSONEncoder().encode(saved), forKey: BrowserSettings.Keys.shortcuts)
        XCTAssertEqual(BrowserSettings(defaults: d).startShortcuts, saved)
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
