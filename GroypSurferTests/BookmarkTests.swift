import XCTest
@testable import GroypSurfer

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

    // MARK: Folders

    func testNewBookmarksGoOnTheBarThenToTheLastFolderUsed() {
        let store = BookmarkStore()
        store.add(url: page, title: "A")
        XCTAssertEqual(store.bookmark(for: page)?.folder, BookmarkFolder.barID)
        let work = store.addFolder(title: "Work")
        store.update(page, title: "A", folder: work)
        store.add(url: URL(string: "https://example.com/b")!, title: "B")
        XCTAssertEqual(store.bookmark(for: URL(string: "https://example.com/b"))?.folder, work, "Chrome remembers the folder")
    }

    func testChildrenKeepOneOrderForFoldersAndBookmarks() {
        let store = BookmarkStore()
        store.add(url: page, title: "A")
        let folder = store.addFolder(title: "F")
        store.add(url: URL(string: "https://example.com/b")!, title: "B", folder: BookmarkFolder.barID)
        XCTAssertEqual(store.children(of: BookmarkFolder.barID).map(\.title), ["A", "F", "B"])
        store.move(.bookmark(store.bookmark(for: URL(string: "https://example.com/b"))!), to: BookmarkFolder.barID, at: 0)
        XCTAssertEqual(store.children(of: BookmarkFolder.barID).map(\.title), ["B", "A", "F"])
        store.move(.bookmark(store.bookmark(for: page)!), to: folder)
        XCTAssertEqual(store.children(of: folder).map(\.title), ["A"])
        XCTAssertEqual(store.children(of: BookmarkFolder.barID).map(\.title), ["B", "F"])
    }

    func testAFolderCannotMoveIntoItself() {
        let store = BookmarkStore()
        let outer = store.addFolder(title: "Outer")
        let inner = store.addFolder(title: "Inner", in: outer)
        store.move(.folder(store.folder(outer)!), to: inner)
        XCTAssertEqual(store.folder(outer)?.parent, BookmarkFolder.barID)
        XCTAssertTrue(store.isFolder(inner, inside: outer))
    }

    func testDeletingAFolderDeletesWhatIsInside() {
        let store = BookmarkStore()
        let outer = store.addFolder(title: "Outer")
        let inner = store.addFolder(title: "Inner", in: outer)
        store.add(url: page, title: "A", folder: inner)
        store.add(url: URL(string: "https://example.com/keep")!, title: "Keep", folder: BookmarkFolder.otherID)
        store.deleteFolder(outer)
        XCTAssertTrue(store.folders.isEmpty)
        XCTAssertEqual(store.bookmarks.map(\.title), ["Keep"])
        store.deleteFolder(BookmarkFolder.barID)
        XCTAssertNotNil(store.folder(BookmarkFolder.barID), "roots stay")
    }

    func testEditingTheAddressReplacesTheBookmark() {
        let store = BookmarkStore()
        store.add(url: page, title: "A")
        XCTAssertTrue(store.update(page, title: "Renamed", newURL: URL(string: "https://example.com/new")!))
        XCTAssertFalse(store.contains(page))
        XCTAssertEqual(store.bookmark(for: URL(string: "https://example.com/new"))?.title, "Renamed")
        XCTAssertFalse(store.update(URL(string: "https://example.com/new")!, title: "x", newURL: URL(string: "javascript:alert(1)")!))
    }

    func testBookmarkAllTabsMakesAFolder() {
        let store = BookmarkStore()
        let folder = store.bookmarkAll([(page, "A"), (URL(string: "file:///etc/hosts"), "no"), (URL(string: "https://b.example/"), "B")],
                                       folderTitle: "Saved")
        XCTAssertEqual(folder.flatMap { store.folder($0)?.title }, "Saved")
        XCTAssertEqual(store.children(of: folder!).map(\.title), ["A", "B"])
    }

    // MARK: Saving

    func testVersionOneFileBecomesTheBookmarksBar() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("bookmarks-v1-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let v1 = #"[{"url":"https://a.example/","title":"A","added":0},{"url":"https://b.example/","title":"B","added":1}]"#
        try v1.data(using: .utf8)!.write(to: file)
        let store = BookmarkStore(fileURL: file)
        XCTAssertEqual(store.children(of: BookmarkFolder.barID).map(\.title), ["A", "B"])
        let folder = store.addFolder(title: "F")
        store.saveNow()
        let again = BookmarkStore(fileURL: file)
        XCTAssertEqual(again.folder(folder)?.title, "F")
        XCTAssertEqual(again.children(of: BookmarkFolder.barID).map(\.title), ["A", "B", "F"])
    }

    // MARK: Import and export

    private let chromeExport = """
    <!DOCTYPE NETSCAPE-Bookmark-file-1>
    <META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
    <TITLE>Bookmarks</TITLE>
    <H1>Bookmarks</H1>
    <DL><p>
        <DT><H3 ADD_DATE="1700000000" PERSONAL_TOOLBAR_FOLDER="true">Bookmarks bar</H3>
        <DL><p>
            <DT><A HREF="https://aws.amazon.com/" ADD_DATE="1700000001" ICON="data:image/png;base64,xx">AWS</A>
            <DT><A HREF="https://claude.ai/">Claude</A>
            <DT><H3 ADD_DATE="1700000002">Dev &amp; Ops</H3>
            <DL><p>
                <DT><A HREF="https://vercel.com/">Vercel</A>
                <DT><A HREF="javascript:void(0)">Bookmarklet</A>
            </DL><p>
        </DL><p>
        <DT><A HREF="https://stripe.com/">Stripe</A>
        <DT><H3>Reading</H3>
        <DL><p>
            <DT><A HREF="https://example.com/a">Already saved</A>
        </DL><p>
    </DL><p>
    """

    func testImportsAChromeExport() {
        let store = BookmarkStore()
        store.add(url: page, title: "Mine", folder: BookmarkFolder.otherID)
        XCTAssertEqual(store.importHTML(chromeExport), 4, "bookmarklets and addresses already saved are skipped")
        let bar = store.children(of: BookmarkFolder.barID)
        XCTAssertEqual(bar.map(\.title), ["AWS", "Claude", "Dev & Ops"])
        guard case .folder(let dev) = bar[2] else { return XCTFail("expected a folder") }
        XCTAssertEqual(store.children(of: dev.id).map(\.title), ["Vercel"])
        XCTAssertEqual(store.bookmark(for: URL(string: "https://aws.amazon.com/"))?.added, Date(timeIntervalSince1970: 1700000001))
        let other = store.children(of: BookmarkFolder.otherID).map(\.title)
        XCTAssertEqual(other, ["Mine", "Stripe", "Reading"])
        XCTAssertEqual(store.importHTML(chromeExport), 0, "importing twice adds nothing")
    }

    func testExportRoundTrips() {
        let store = BookmarkStore()
        store.importHTML(chromeExport)
        let copy = BookmarkStore()
        copy.importHTML(store.exportHTML())
        for root in BookmarkFolder.roots {
            XCTAssertEqual(copy.children(of: root).map(\.title), store.children(of: root).map(\.title))
        }
        XCTAssertEqual(Set(copy.bookmarks.map(\.url)), Set(store.bookmarks.map(\.url)))
    }

    // MARK: Store

    func testCommandDSavesAndOpensTheBubble() {
        let bookmarks = BookmarkStore()
        let store = TabStore(session: nil, prompter: AlertPrompter(), restore: false, bookmarks: bookmarks)
        store.newTab(url: page, focusAddressBar: false)
        store.toggleBookmark()
        XCTAssertTrue(bookmarks.contains(page))
        XCTAssertEqual(store.bookmarkEditorURL, page)
        XCTAssertTrue(store.bookmarkEditorIsNew)
        store.bookmarkEditorURL = nil
        store.toggleBookmark()
        XCTAssertTrue(bookmarks.contains(page), "a second ⌘D edits, it doesn't remove")
        XCTAssertFalse(store.bookmarkEditorIsNew)
    }
}
