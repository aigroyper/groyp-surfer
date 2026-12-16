import SQLite3
import XCTest
@testable import GroypSurfer

/// Import from Chrome (and other Chromium browsers): profile files read on this Mac.
@MainActor
final class ChromiumImportTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("chromium-import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// Chromium time for a date: microseconds since 1601-01-01.
    private func chromium(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 + 11_644_473_600) * 1_000_000)
    }

    private func makeHistory(in folder: URL, rows: [(url: String, title: String, count: Int, visited: Date, hidden: Int)]) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(folder.appendingPathComponent("History").path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, """
            CREATE TABLE urls(id INTEGER PRIMARY KEY, url LONGVARCHAR, title LONGVARCHAR, visit_count INTEGER DEFAULT 0 NOT NULL,
            typed_count INTEGER DEFAULT 0 NOT NULL, last_visit_time INTEGER NOT NULL, hidden INTEGER DEFAULT 0 NOT NULL)
            """, nil, nil, nil), SQLITE_OK)
        for row in rows {
            let sql = "INSERT INTO urls(url, title, visit_count, last_visit_time, hidden) VALUES('\(row.url)', '\(row.title)', \(row.count), \(chromium(row.visited)), \(row.hidden))"
            XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        }
    }

    private func writeBookmarks(in folder: URL, bar: [[String: Any]], other: [[String: Any]] = []) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let json: [String: Any] = ["roots": [
            "bookmark_bar": ["type": "folder", "name": "Bookmarks bar", "children": bar],
            "other": ["type": "folder", "name": "Other bookmarks", "children": other],
            "synced": ["type": "folder", "name": "Mobile bookmarks", "children": []],
        ], "version": 1]
        try JSONSerialization.data(withJSONObject: json).write(to: folder.appendingPathComponent("Bookmarks"))
    }

    private func link(_ name: String, _ url: String) -> [String: Any] {
        ["type": "url", "name": name, "url": url, "date_added": "13300000000000000"]
    }

    func testTimeConversion() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(ChromiumImport.date(chromiumMicroseconds: chromium(date))!.timeIntervalSince1970, 1_700_000_000, accuracy: 0.001)
        XCTAssertNil(ChromiumImport.date(chromiumMicroseconds: 0))
    }

    func testHistoryReadsNewestWebPagesOnly() throws {
        let now = Date()
        try makeHistory(in: root.appendingPathComponent("Default"), rows: [
            ("https://old.example/", "Old", 2, now.addingTimeInterval(-86_400), 0),
            ("https://new.example/page", "New", 7, now, 0),
            ("https://hidden.example/", "Hidden", 1, now, 1),
            ("chrome://settings/", "Settings", 3, now, 0),
            ("file:///Users/x/secret.txt", "File", 1, now, 0),
        ])
        let entries = ChromiumImport.history(at: root.appendingPathComponent("Default/History"))
        XCTAssertEqual(entries.map(\.url.absoluteString), ["https://new.example/page", "https://old.example/"])
        XCTAssertEqual(entries.first?.visitCount, 7)
        XCTAssertEqual(entries.first?.title, "New")
        XCTAssertEqual(entries.first!.lastVisit.timeIntervalSince1970, now.timeIntervalSince1970, accuracy: 0.01)
        XCTAssertEqual(ChromiumImport.history(at: root.appendingPathComponent("Default/History"), limit: 1).count, 1)
    }

    func testBookmarksTree() throws {
        try writeBookmarks(in: root, bar: [
            link("Bar link", "https://bar.example/"),
            ["type": "folder", "name": "News", "children": [link("Paper", "https://news.example/")]],
            ["type": "folder", "name": "Empty", "children": []],
            link("Script", "javascript:alert(1)"),
        ], other: [link("Other link", "https://other.example/")])
        let tree = ChromiumImport.bookmarks(at: root.appendingPathComponent("Bookmarks"))
        XCTAssertEqual(ChromiumImport.countLinks(tree), 3)
        guard case .folder(_, let isToolbar, let bar) = tree.first else { return XCTFail("no bar") }
        XCTAssertTrue(isToolbar)
        XCTAssertEqual(bar.count, 2) // empty folder and javascript: link dropped
        guard case .link(let url, "Other link", _) = tree.last else { return XCTFail("no other link") }
        XCTAssertEqual(url.host(), "other.example")
    }

    func testProfilesUseLocalStateNames() throws {
        try writeBookmarks(in: root.appendingPathComponent("Profile 2"), bar: [link("Two", "https://two.example/")])
        try writeBookmarks(in: root.appendingPathComponent("Default"), bar: [link("One", "https://one.example/")])
        try writeBookmarks(in: root.appendingPathComponent("Profile 10"), bar: [link("Ten", "https://ten.example/")])
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Crashpad"), withIntermediateDirectories: true)
        let state: [String: Any] = ["profile": ["info_cache": ["Default": ["name": "Personal"], "Profile 2": ["name": "Work"]]]]
        try JSONSerialization.data(withJSONObject: state).write(to: root.appendingPathComponent("Local State"))
        let profiles = ChromiumImport.profiles(in: root)
        XCTAssertEqual(profiles.map(\.name), ["Personal", "Work", "Profile 10"])
        // A profile folder picked directly is one profile.
        XCTAssertEqual(ChromiumImport.profiles(in: root.appendingPathComponent("Profile 2")).count, 1)
        XCTAssertTrue(ChromiumImport.profiles(in: root.appendingPathComponent("Crashpad")).isEmpty)
    }

    func testBrowserMatchingAndRealHome() {
        let chrome = ChromiumImport.Browser.all[0]
        XCTAssertEqual(chrome.name, "Google Chrome")
        XCTAssertTrue(chrome.defaultURL.path.hasSuffix("/Library/Application Support/Google/Chrome"))
        XCTAssertFalse(chrome.defaultURL.path.contains("/Containers/"), "must point at the real home, not the sandbox")
        let brave = URL(fileURLWithPath: "/Users/x/Library/Application Support/BraveSoftware/Brave-Browser/Default")
        XCTAssertEqual(ChromiumImport.Browser.matching(brave)?.name, "Brave")
    }

    func testImportMergesHistoryWithoutDoubling() {
        let store = HistoryStore()
        let url = URL(string: "https://example.com/")!
        store.record(url: url, title: "", at: Date(timeIntervalSince1970: 100))
        let imported = [
            HistoryEntry(url: url, title: "Example", visitCount: 5, lastVisit: Date(timeIntervalSince1970: 200)),
            HistoryEntry(url: URL(string: "https://new.example/")!, title: "New", visitCount: 2, lastVisit: Date(timeIntervalSince1970: 150)),
            HistoryEntry(url: URL(string: "file:///etc/hosts")!, title: "No", visitCount: 1, lastVisit: Date()),
        ]
        XCTAssertEqual(store.importEntries(imported), 1)
        XCTAssertEqual(store.importEntries(imported), 0, "a second import adds nothing")
        XCTAssertEqual(store.entries.count, 2)
        let merged = store.entries.first { $0.url == url }!
        XCTAssertEqual(merged.visitCount, 5)
        XCTAssertEqual(merged.title, "Example")
        XCTAssertEqual(merged.lastVisit, Date(timeIntervalSince1970: 200))
    }

    func testImportKeepsNewest2000() {
        let store = HistoryStore()
        let many = (0..<2_100).map {
            HistoryEntry(url: URL(string: "https://e\($0).example/")!, title: "", visitCount: 1, lastVisit: Date(timeIntervalSince1970: Double($0)))
        }
        XCTAssertEqual(store.importEntries(many), 2_000)
        XCTAssertEqual(store.entries.count, 2_000)
        XCTAssertFalse(store.entries.contains { $0.url.host() == "e0.example" })
    }

    func testBookmarksImportIntoBarAndSkipDuplicates() throws {
        try writeBookmarks(in: root, bar: [link("Bar link", "https://bar.example/")], other: [link("Other link", "https://other.example/")])
        let tree = ChromiumImport.bookmarks(at: root.appendingPathComponent("Bookmarks"))
        let store = BookmarkStore()
        XCTAssertEqual(store.importItems(tree), 2)
        XCTAssertEqual(store.bookmark(for: URL(string: "https://bar.example/"))?.folder, BookmarkFolder.barID)
        XCTAssertEqual(store.bookmark(for: URL(string: "https://other.example/"))?.folder, BookmarkFolder.otherID)
        XCTAssertEqual(store.importItems(tree), 0)
    }
}
