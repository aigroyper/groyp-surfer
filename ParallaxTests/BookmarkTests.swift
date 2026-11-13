import XCTest
@testable import Parallax

@MainActor
final class BookmarkTests: XCTestCase {
    private let page = URL(string: "https://example.com/a")!

    func testToggleAddsThenRemoves() {
        let store = BookmarkStore()
        XCTAssertTrue(store.toggle(url: page, title: "A"))
        XCTAssertTrue(store.contains(page))
        XCTAssertFalse(store.toggle(url: page, title: "A"))
        XCTAssertFalse(store.contains(page))
    }

    func testAddingTwiceKeepsOneEntryAndUpdatesTitle() {
        let store = BookmarkStore()
        store.add(url: page, title: "Old")
        store.add(url: page, title: "New")
        XCTAssertEqual(store.bookmarks.count, 1)
        XCTAssertEqual(store.bookmarks.first?.title, "New")
    }

    func testOnlyWebPagesAreBookmarked() {
        let store = BookmarkStore()
        XCTAssertFalse(store.add(url: URL(string: "file:///etc/hosts"), title: "x"))
        XCTAssertFalse(store.add(url: URL(string: "javascript:alert(1)"), title: "x"))
        XCTAssertFalse(store.add(url: nil, title: "x"))
        XCTAssertTrue(store.bookmarks.isEmpty)
    }

    func testCredentialsAreStripped() {
        let store = BookmarkStore()
        store.add(url: URL(string: "https://user:secret@example.com/a")!, title: "A")
        XCTAssertEqual(store.bookmarks.first?.url.absoluteString, "https://example.com/a")
    }

    func testBrowseSortsNewestFirstAndSearchFilters() {
        let store = BookmarkStore()
        store.add(url: URL(string: "https://old.example/")!, title: "Old", at: Date(timeIntervalSince1970: 100))
        store.add(url: URL(string: "https://new.example/")!, title: "New", at: Date(timeIntervalSince1970: 200))
        XCTAssertEqual(store.browse(matching: "").map(\.title), ["New", "Old"])
        XCTAssertEqual(store.browse(matching: "old").map(\.title), ["Old"])
        XCTAssertTrue(store.suggestions(matching: "").isEmpty)
    }

    func testPersistsToDisk() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("bookmarks-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = BookmarkStore(fileURL: file)
        store.add(url: page, title: "A")
        store.saveNow()
        XCTAssertEqual(BookmarkStore(fileURL: file).bookmarks.map(\.url), [page])
    }

    func testSuggestionsListBookmarksBeforeHistoryWithoutDuplicates() {
        let history = HistoryStore()
        history.record(url: page, title: "A")
        history.record(url: URL(string: "https://example.com/b")!, title: "B")
        let bookmarks = BookmarkStore()
        bookmarks.add(url: page, title: "A")
        let store = TabStore(session: nil, prompter: AlertPrompter(), restore: false,
                             history: history, bookmarks: bookmarks)
        store.addressFocused = true
        store.addressDraft = "example"
        let urls = store.historySuggestions().map(\.url.absoluteString)
        XCTAssertEqual(urls, ["https://example.com/a", "https://example.com/b"])
    }

    func testPrivateProfileHasNoBookmarks() {
        let store = TabStore(session: nil, prompter: AlertPrompter(), restore: false,
                             profile: .private, bookmarks: BookmarkStore())
        XCTAssertNil(store.bookmarks)
    }
}
