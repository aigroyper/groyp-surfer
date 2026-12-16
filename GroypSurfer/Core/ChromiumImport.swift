import Foundation
import SQLite3

/// Reads history and bookmarks straight from a Chromium browser's own profile files on this Mac
/// (Chrome, Brave, Edge, Vivaldi, Arc, Opera, Chromium). Nothing is fetched and no Google account
/// or sync is involved: it's the `History` SQLite file and the `Bookmarks` JSON file in the profile
/// folder, opened read-only. The browser can stay open while this runs.
enum ChromiumImport {
    struct Browser: Equatable, Identifiable {
        var name: String
        /// Folder under ~/Library/Application Support.
        var folder: String
        var id: String { name }

        static let all: [Browser] = [
            Browser(name: "Google Chrome", folder: "Google/Chrome"),
            Browser(name: "Brave", folder: "BraveSoftware/Brave-Browser"),
            Browser(name: "Microsoft Edge", folder: "Microsoft Edge"),
            Browser(name: "Vivaldi", folder: "Vivaldi"),
            Browser(name: "Arc", folder: "Arc/User Data"),
            Browser(name: "Opera", folder: "com.operasoftware.Opera"),
            Browser(name: "Chromium", folder: "Chromium"),
        ]

        /// The browser's folder in the person's real home (the app's own home is its sandbox container).
        var defaultURL: URL {
            ChromiumImport.realHome.appendingPathComponent("Library/Application Support", isDirectory: true)
                .appendingPathComponent(folder, isDirectory: true)
        }

        /// The browser whose data lives in `url` (the folder the person picked, or one of its profiles).
        static func matching(_ url: URL) -> Browser? {
            let path = url.standardizedFileURL.path
            return all.first { path.contains("/Application Support/\($0.folder)") }
        }
    }

    struct Profile: Equatable {
        var name: String
        var folder: URL
    }

    struct Result: Equatable {
        var history: [HistoryEntry] = []
        var bookmarks: [BookmarkHTML.Item] = []
        var bookmarkCount: Int { ChromiumImport.countLinks(bookmarks) }
    }

    static var realHome: URL {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: dir), isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    // MARK: Profiles

    /// The profiles in a browser's user-data folder, named as the browser names them.
    /// A profile folder itself (one with a `History` or `Bookmarks` file) is one profile.
    static func profiles(in folder: URL) -> [Profile] {
        let fm = FileManager.default
        if isProfile(folder) { return [Profile(name: folder.lastPathComponent, folder: folder)] }
        var result: [Profile] = []
        var named: [String: String] = [:]
        if let data = try? Data(contentsOf: folder.appendingPathComponent("Local State")),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let cache = (json["profile"] as? [String: Any])?["info_cache"] as? [String: Any] {
            for (dir, info) in cache {
                named[dir] = ((info as? [String: Any])?["name"] as? String) ?? dir
            }
        }
        let candidates = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        for dir in candidates.sorted(by: profileOrder) {
            let url = folder.appendingPathComponent(dir, isDirectory: true)
            guard dir == "Default" || dir.hasPrefix("Profile ") || named[dir] != nil, isProfile(url) else { continue }
            result.append(Profile(name: named[dir] ?? (dir == "Default" ? "Default" : dir), folder: url))
        }
        return result
    }

    /// "Default" first, then "Profile 1", "Profile 2", … in number order.
    static func profileOrder(_ a: String, _ b: String) -> Bool {
        func rank(_ s: String) -> (Int, Int, String) {
            if s == "Default" { return (0, 0, s) }
            if s.hasPrefix("Profile "), let n = Int(s.dropFirst(8)) { return (1, n, s) }
            return (2, 0, s)
        }
        return rank(a) < rank(b)
    }

    static func isProfile(_ url: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: url.appendingPathComponent("History").path)
            || fm.fileExists(atPath: url.appendingPathComponent("Bookmarks").path)
    }

    // MARK: Reading

    static func read(_ profile: Profile, historyLimit: Int = 2_000) -> Result {
        Result(history: history(at: profile.folder.appendingPathComponent("History"), limit: historyLimit),
               bookmarks: bookmarks(at: profile.folder.appendingPathComponent("Bookmarks")))
    }

    /// Chromium times are microseconds since 1601-01-01 UTC.
    static func date(chromiumMicroseconds value: Int64) -> Date? {
        guard value > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(value) / 1_000_000 - 11_644_473_600)
    }

    /// The newest `limit` pages from a `History` file. Only http(s) pages the browser shows in its own
    /// history (`hidden = 0`) are read; downloads, searches and visit details are not.
    static func history(at file: URL, limit: Int = 2_000) -> [HistoryEntry] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        // immutable=1: read without taking the lock the running browser holds, and never write.
        var components = URLComponents()
        components.scheme = "file"
        components.path = file.path
        components.queryItems = [URLQueryItem(name: "immutable", value: "1")]
        guard let uri = components.string else { return [] }
        var db: OpaquePointer?
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK, let db else {
            sqlite3_close(db)
            return []
        }
        defer { sqlite3_close(db) }
        let sql = """
            SELECT url, title, visit_count, last_visit_time FROM urls
            WHERE hidden = 0 AND (url LIKE 'http://%' OR url LIKE 'https://%')
            ORDER BY last_visit_time DESC LIMIT ?
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return [] }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int(statement, 1, Int32(max(0, min(limit, 100_000))))
        var entries: [HistoryEntry] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let raw = sqlite3_column_text(statement, 0),
                  let url = URL(string: String(cString: raw)),
                  let visited = date(chromiumMicroseconds: sqlite3_column_int64(statement, 3)) else { continue }
            let title = sqlite3_column_text(statement, 1).map { String(cString: $0) } ?? ""
            let count = max(1, Int(sqlite3_column_int(statement, 2)))
            entries.append(HistoryEntry(url: url, title: title, visitCount: count, lastVisit: visited))
        }
        return entries
    }

    /// The bookmarks bar and Other bookmarks from a `Bookmarks` file. Mobile bookmarks go into a
    /// "Mobile bookmarks" folder under Other bookmarks.
    static func bookmarks(at file: URL) -> [BookmarkHTML.Item] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        return bookmarks(json: data)
    }

    static func bookmarks(json data: Data) -> [BookmarkHTML.Item] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let roots = json["roots"] as? [String: Any] else { return [] }
        func children(_ node: Any?) -> [BookmarkHTML.Item] {
            guard let list = (node as? [String: Any])?["children"] as? [[String: Any]] else { return [] }
            return list.compactMap { item($0) }
        }
        func item(_ node: [String: Any]) -> BookmarkHTML.Item? {
            let name = node["name"] as? String ?? ""
            switch node["type"] as? String {
            case "url":
                guard let raw = node["url"] as? String, let url = URL(string: raw),
                      let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
                let added = (node["date_added"] as? String).flatMap(Int64.init).flatMap { date(chromiumMicroseconds: $0) }
                return .link(url, name.isEmpty ? (url.host() ?? raw) : name, added)
            case "folder":
                let inner = children(node)
                return inner.isEmpty ? nil : .folder(name, isToolbar: false, inner)
            default:
                return nil
            }
        }
        var tree: [BookmarkHTML.Item] = []
        let bar = children(roots["bookmark_bar"])
        if !bar.isEmpty { tree.append(.folder("Bookmarks bar", isToolbar: true, bar)) }
        tree.append(contentsOf: children(roots["other"]))
        let mobile = children(roots["synced"])
        if !mobile.isEmpty { tree.append(.folder("Mobile bookmarks", isToolbar: false, mobile)) }
        return tree
    }

    static func countLinks(_ items: [BookmarkHTML.Item]) -> Int {
        items.reduce(0) { total, item in
            switch item {
            case .link: total + 1
            case .folder(_, _, let inner): total + countLinks(inner)
            }
        }
    }
}
