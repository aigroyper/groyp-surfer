import Foundation

struct Bookmark: Codable, Equatable, Identifiable {
    var id: String { url.absoluteString }
    var url: URL
    var title: String
    var added: Date
}

/// Bookmarks for one profile. Private windows do not get one.
@MainActor
final class BookmarkStore: ObservableObject {
    static let saveDelay: TimeInterval = 0.3

    @Published private(set) var bookmarks: [Bookmark]
    private let fileURL: URL?
    private var saveWork: DispatchWorkItem?

    init(bookmarks: [Bookmark] = [], fileURL: URL? = nil) {
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([Bookmark].self, from: data) {
            self.bookmarks = saved
        } else {
            self.bookmarks = bookmarks
        }
        self.fileURL = fileURL
    }

    func contains(_ url: URL?) -> Bool {
        guard let key = Self.key(url) else { return false }
        return bookmarks.contains { $0.url.absoluteString == key }
    }

    /// Adds a bookmark, or refreshes the title of an existing one. Only http(s) pages qualify.
    @discardableResult
    func add(url: URL?, title: String, at date: Date = Date()) -> Bool {
        guard let clean = SessionStore.sanitize(url) else { return false }
        let key = clean.absoluteString
        if let index = bookmarks.firstIndex(where: { $0.url.absoluteString == key }) {
            if !title.isEmpty { bookmarks[index].title = title }
        } else {
            bookmarks.append(Bookmark(url: clean, title: title, added: date))
        }
        scheduleSave()
        return true
    }

    func remove(url: URL?) {
        guard let key = Self.key(url) else { return }
        bookmarks.removeAll { $0.url.absoluteString == key }
        scheduleSave()
    }

    /// Returns true when the page is bookmarked afterwards.
    @discardableResult
    func toggle(url: URL?, title: String) -> Bool {
        if contains(url) {
            remove(url: url)
            return false
        }
        return add(url: url, title: title)
    }

    /// Newest first for an empty query; otherwise ranked like address-bar suggestions.
    func browse(matching query: String) -> [Bookmark] {
        BookmarkRank.browse(bookmarks, matching: query)
    }

    func suggestions(matching query: String, limit: Int = 3) -> [Bookmark] {
        BookmarkRank.suggestions(bookmarks, matching: query, limit: limit)
    }

    private static func key(_ url: URL?) -> String? {
        SessionStore.sanitize(url)?.absoluteString
    }

    private func scheduleSave() {
        guard fileURL != nil else { return }
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveNow() }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.saveDelay, execute: work)
    }

    func saveNow() {
        guard let fileURL, let data = try? JSONEncoder().encode(bookmarks) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}

/// Bookmarks reuse the history ranking so both kinds of match feel the same in the address bar.
enum BookmarkRank {
    static func suggestions(_ bookmarks: [Bookmark], matching query: String, limit: Int = 3, now: Date = Date()) -> [Bookmark] {
        let byURL = Dictionary(bookmarks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let entries = bookmarks.map { HistoryEntry(url: $0.url, title: $0.title, visitCount: 0, lastVisit: $0.added) }
        return HistoryRank.suggestions(entries, matching: query, limit: limit, now: now).compactMap { byURL[$0.id] }
    }

    static func browse(_ bookmarks: [Bookmark], matching query: String, limit: Int = 500) -> [Bookmark] {
        if HistoryRank.normalize(query).isEmpty {
            return bookmarks.sorted { $0.added > $1.added }.prefix(limit).map { $0 }
        }
        return suggestions(bookmarks, matching: query, limit: limit)
    }
}
