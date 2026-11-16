import Foundation
import WebKit

/// Chrome's Clear Browsing Data (⇧⌘⌫): a time range and the kinds of data to remove.
enum ClearDataRange: String, CaseIterable, Identifiable {
    case lastHour, lastDay, lastWeek, lastFourWeeks, allTime
    var id: String { rawValue }

    var label: String {
        switch self {
        case .lastHour: "Last hour"
        case .lastDay: "Last 24 hours"
        case .lastWeek: "Last 7 days"
        case .lastFourWeeks: "Last 4 weeks"
        case .allTime: "All time"
        }
    }

    /// Data changed at or after this moment is removed. `.distantPast` for all time.
    func since(now: Date = Date()) -> Date {
        switch self {
        case .lastHour: now.addingTimeInterval(-3600)
        case .lastDay: now.addingTimeInterval(-86_400)
        case .lastWeek: now.addingTimeInterval(-7 * 86_400)
        case .lastFourWeeks: now.addingTimeInterval(-28 * 86_400)
        case .allTime: .distantPast
        }
    }
}

struct ClearDataChoice: Equatable {
    var history = true
    var downloads = true
    var cookies = true
    var cache = true
}

@MainActor
enum BrowsingDataClearer {
    static let cookieTypes: Set<String> = [
        WKWebsiteDataTypeCookies, WKWebsiteDataTypeLocalStorage, WKWebsiteDataTypeSessionStorage,
        WKWebsiteDataTypeIndexedDBDatabases, WKWebsiteDataTypeWebSQLDatabases,
        WKWebsiteDataTypeServiceWorkerRegistrations, WKWebsiteDataTypeFileSystem,
        WKWebsiteDataTypeMediaKeys, WKWebsiteDataTypeSearchFieldRecentSearches,
    ]
    static let cacheTypes: Set<String> = [
        WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeFetchCache,
        WKWebsiteDataTypeOfflineWebApplicationCache,
    ]

    /// The website data types for a choice. Empty when neither cookies nor cache is picked.
    static func websiteTypes(for choice: ClearDataChoice) -> Set<String> {
        var types = Set<String>()
        if choice.cookies { types.formUnion(cookieTypes) }
        if choice.cache { types.formUnion(cacheTypes) }
        return types.intersection(WKWebsiteDataStore.allWebsiteDataTypes())
    }

    static func clear(_ choice: ClearDataChoice, range: ClearDataRange, history: HistoryStore?,
                      downloads: DownloadManager?, dataStore: WKWebsiteDataStore,
                      now: Date = Date(), completion: @escaping () -> Void) {
        let since = range.since(now: now)
        if choice.history { history?.clear(since: range == .allTime ? nil : since) }
        if choice.downloads { downloads?.removeFinished(since: since) }
        let types = websiteTypes(for: choice)
        guard !types.isEmpty else { completion(); return }
        dataStore.removeData(ofTypes: types, modifiedSince: since) { completion() }
    }
}
