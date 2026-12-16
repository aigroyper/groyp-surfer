import Foundation

struct HistoryEntry: Codable, Equatable, Identifiable {
    var id: String { url.absoluteString }
    var url: URL
    var title: String
    var visitCount: Int
    var lastVisit: Date
}

/// Ranks address-bar matches. A higher score wins. Empty queries match nothing.
enum HistoryRank {
    struct Scored: Equatable {
        var entry: HistoryEntry
        var score: Int
    }

    static func suggestions(_ entries: [HistoryEntry], matching query: String, limit: Int = 8, now: Date = Date()) -> [HistoryEntry] {
        let needle = normalize(query)
        guard !needle.isEmpty, limit > 0 else { return [] }
        return entries.compactMap { entry -> Scored? in
            guard let score = score(entry, needle: needle, now: now) else { return nil }
            return Scored(entry: entry, score: score)
        }
        .sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.entry.lastVisit > rhs.entry.lastVisit
        }
        .prefix(limit)
        .map(\.entry)
    }

    /// History window. An empty query lists the newest visits. A query uses the same ranking as the address bar.
    static func browse(_ entries: [HistoryEntry], matching query: String, limit: Int = 500) -> [HistoryEntry] {
        let needle = normalize(query)
        guard !needle.isEmpty else {
            return entries.sorted { $0.lastVisit > $1.lastVisit }.prefix(limit).map { $0 }
        }
        return suggestions(entries, matching: query, limit: limit)
    }

    enum ClearRange {
        case lastHour, today, everything

        func cutoff(now: Date = Date(), calendar: Calendar = .current) -> Date? {
            switch self {
            case .lastHour: return now.addingTimeInterval(-3600)
            case .today: return calendar.startOfDay(for: now)
            case .everything: return nil
            }
        }
    }

    static func normalize(_ query: String) -> String {
        var text = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for prefix in ["https://", "http://"] where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
        }
        if text.hasPrefix("www.") { text = String(text.dropFirst(4)) }
        return text
    }

    private static func score(_ entry: HistoryEntry, needle: String, now: Date) -> Int? {
        let url = normalize(entry.url.absoluteString)
        let host = entry.url.host?.lowercased().replacingOccurrences(of: "www.", with: "") ?? ""
        let title = entry.title.lowercased()
        var score = 0
        if host.hasPrefix(needle) { score += 100 }
        else if host.contains(needle) { score += 70 }
        else if url.hasPrefix(needle) { score += 60 }
        else if url.contains(needle) { score += 40 }
        else if title.contains(needle) { score += 25 }
        else { return nil }
        score += min(entry.visitCount, 20)
        let age = now.timeIntervalSince(entry.lastVisit)
        if age < 86_400 { score += 10 }
        else if age < 86_400 * 7 { score += 5 }
        return score
    }
}

/// Visit log for one profile. Private windows do not get one.
@MainActor
final class HistoryStore: ObservableObject {
    /// Quiet period before visits are written to disk.
    static let saveDelay: TimeInterval = 0.6

    @Published private(set) var entries: [HistoryEntry]
    private let fileURL: URL?
    private var saveWork: DispatchWorkItem?

    init(entries: [HistoryEntry] = [], fileURL: URL? = nil) {
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([HistoryEntry].self, from: data) {
            self.entries = saved
        } else {
            self.entries = entries
        }
        self.fileURL = fileURL
    }

    func record(url: URL, title: String, at date: Date = Date()) {
        guard let url = SessionStore.sanitize(url) else { return }
        let key = url.absoluteString
        if let index = entries.firstIndex(where: { $0.url.absoluteString == key }) {
            entries[index].visitCount += 1
            entries[index].lastVisit = date
            if !title.isEmpty { entries[index].title = title }
        } else {
            entries.append(HistoryEntry(url: url, title: title, visitCount: 1, lastVisit: date))
        }
        if entries.count > 2_000 {
            entries.sort { $0.lastVisit > $1.lastVisit }
            entries.removeLast(entries.count - 2_000)
        }
        scheduleSave()
    }

    /// Merges visits from another browser. A page already here keeps the newer visit time, the larger
    /// visit count, and its title unless it has none. Importing the same history twice adds nothing.
    /// The newest 2,000 pages are kept, as for visits made here. Returns how many pages were new.
    @discardableResult
    func importEntries(_ imported: [HistoryEntry]) -> Int {
        var index: [String: Int] = [:]
        for (i, entry) in entries.enumerated() { index[entry.url.absoluteString] = i }
        var added = 0
        for item in imported {
            guard let url = SessionStore.sanitize(item.url) else { continue }
            let key = url.absoluteString
            if let i = index[key] {
                entries[i].visitCount = max(entries[i].visitCount, item.visitCount)
                if item.lastVisit > entries[i].lastVisit { entries[i].lastVisit = item.lastVisit }
                if entries[i].title.isEmpty { entries[i].title = item.title }
            } else {
                index[key] = entries.count
                entries.append(HistoryEntry(url: url, title: item.title, visitCount: max(1, item.visitCount), lastVisit: item.lastVisit))
                added += 1
            }
        }
        if entries.count > 2_000 {
            let before = entries.count
            entries.sort { $0.lastVisit > $1.lastVisit }
            entries.removeLast(entries.count - 2_000)
            added = max(0, added - (before - entries.count))
        }
        scheduleSave()
        return added
    }

    func suggestions(matching query: String, limit: Int = 8) -> [HistoryEntry] {
        HistoryRank.suggestions(entries, matching: query, limit: limit)
    }

    func browse(matching query: String) -> [HistoryEntry] {
        HistoryRank.browse(entries, matching: query)
    }

    func remove(url: URL) {
        let key = url.absoluteString
        entries.removeAll { $0.url.absoluteString == key }
        scheduleSave()
    }

    /// `nil` removes every visit. A date removes visits at or after that moment.
    func clear(since date: Date?) {
        if let date {
            entries.removeAll { $0.lastVisit >= date }
        } else {
            entries.removeAll()
        }
        scheduleSave()
    }

    func clear(_ range: HistoryRank.ClearRange, now: Date = Date()) {
        clear(since: range.cutoff(now: now))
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
        guard let fileURL, let data = try? JSONEncoder().encode(entries) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}
