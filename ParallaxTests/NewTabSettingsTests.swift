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

    func testDragMovesShortcutOntoTargetAndPersists() {
        let d = freshDefaults()
        let s = BrowserSettings(defaults: d)
        for host in ["a.com", "b.com", "c.com", "d.com"] { XCTAssertTrue(s.addShortcut(title: "", address: host)) }
        let ids = s.startShortcuts.map(\.id)
        s.moveShortcut(id: ids[0], onto: ids[2])  // forward: a lands where c was
        XCTAssertEqual(s.startShortcuts.map(\.subtitle), ["b.com", "c.com", "a.com", "d.com"])
        s.moveShortcut(id: ids[3], onto: ids[1])  // backward: d lands where b was
        XCTAssertEqual(s.startShortcuts.map(\.subtitle), ["d.com", "b.com", "c.com", "a.com"])
        s.moveShortcut(id: ids[1], onto: ids[1])  // onto itself: no change
        s.moveShortcut(id: "missing", onto: ids[1])
        XCTAssertEqual(BrowserSettings(defaults: d).startShortcuts.map(\.subtitle), ["d.com", "b.com", "c.com", "a.com"])
    }

    // MARK: Shortcuts from the bookmark popup and the New Tab page

    func testSetShortcutForBookmarkedSite() {
        let d = freshDefaults()
        let s = BrowserSettings(defaults: d)
        let url = URL(string: "https://Example.com/")!
        XCTAssertNil(s.shortcut(for: url))
        XCTAssertTrue(s.setShortcut(true, for: url, title: "Example"))
        XCTAssertEqual(s.startShortcuts.count, 1)
        // Same page written differently is the same tile; turning it on again only renames it.
        XCTAssertNotNil(s.shortcut(for: URL(string: "https://example.com")!))
        XCTAssertTrue(s.setShortcut(true, for: URL(string: "https://example.com")!, title: "Ex"))
        XCTAssertEqual(s.startShortcuts.map(\.title), ["Ex"])
        XCTAssertEqual(BrowserSettings(defaults: d).startShortcuts.map(\.title), ["Ex"], "saved")
        XCTAssertNil(s.shortcut(for: URL(string: "https://example.com/other")!))
        XCTAssertTrue(s.setShortcut(false, for: URL(string: "https://example.com")!, title: ""))
        XCTAssertTrue(s.startShortcuts.isEmpty)
    }

    func testSetShortcutRespectsLimit() {
        let s = BrowserSettings(defaults: freshDefaults())
        while !s.shortcutsFull { s.addShortcut(title: "", address: "a\(s.startShortcuts.count).com") }
        XCTAssertFalse(s.setShortcut(true, for: URL(string: "https://new.example")!, title: "New"))
        // Already a tile: still fine at the limit.
        XCTAssertTrue(s.setShortcut(true, for: URL(string: "https://a0.com")!, title: "A"))
    }

    func testUpdateShortcutKeepsPlaceAndValidates() throws {
        let s = BrowserSettings(defaults: freshDefaults())
        s.addShortcut(title: "One", address: "one.com")
        s.addShortcut(title: "Two", address: "two.com")
        let id = try XCTUnwrap(s.startShortcuts.first?.id)
        XCTAssertTrue(s.updateShortcut(id: id, title: "Uno", address: "https://uno.example/x"))
        XCTAssertEqual(s.startShortcuts.first?.id, id)
        XCTAssertEqual(s.startShortcuts.first?.title, "Uno")
        XCTAssertEqual(s.startShortcuts.first?.url.absoluteString, "https://uno.example/x")
        XCTAssertFalse(s.updateShortcut(id: id, title: "Bad", address: "javascript:alert(1)"))
        XCTAssertEqual(s.startShortcuts.first?.title, "Uno", "a bad address changes nothing")
        XCTAssertFalse(s.updateShortcut(id: "missing", title: "X", address: "x.com"))
    }

    func testFolderPickerLabel() {
        XCTAssertEqual(BookmarkFolderPicker.label(folder: "Bookmarks bar", newTab: false), "Bookmarks bar")
        XCTAssertEqual(BookmarkFolderPicker.label(folder: "Bookmarks bar", newTab: true), "Bookmarks bar  ·  New Tab")
    }
}
