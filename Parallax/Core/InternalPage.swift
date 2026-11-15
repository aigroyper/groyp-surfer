import Foundation

/// Browser pages reached by a `parallax://` address. Each opens in a tab of its own, as
/// `chrome://settings` does. Only the address bar and the browser itself open these;
/// a web page can't link to them, since WebKit has no handler for the scheme.
enum InternalPage: Equatable {
    /// `parallax://settings` opens General. `parallax://settings/new-tab` opens that section.
    case settings(SettingsTab)
    case history
    case downloads
    case bookmarks
    /// `parallax://profiles`: create, rename, recolor and delete local profiles.
    case profiles

    static let scheme = "parallax"

    init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme,
              let host = url.host(percentEncoded: false)?.lowercased() else { return nil }
        let parts = url.path(percentEncoded: false).split(separator: "/").map { $0.lowercased() }
        switch (host, parts.count) {
        case ("settings", 0):
            self = .settings(.general)
        case ("settings", 1):
            guard let tab = SettingsTab.allCases.first(where: { $0.slug == parts[0] }) else { return nil }
            self = .settings(tab)
        case ("history", 0):
            self = .history
        case ("downloads", 0):
            self = .downloads
        case ("bookmarks", 0):
            self = .bookmarks
        case ("profiles", 0):
            self = .profiles
        default:
            return nil
        }
    }

    var url: URL {
        switch self {
        case .settings(.general): URL(string: "parallax://settings")!
        case .settings(let tab): URL(string: "parallax://settings/\(tab.slug)")!
        case .history: URL(string: "parallax://history")!
        case .downloads: URL(string: "parallax://downloads")!
        case .bookmarks: URL(string: "parallax://bookmarks")!
        case .profiles: URL(string: "parallax://profiles")!
        }
    }

    var title: String {
        switch self {
        case .settings: "Settings"
        case .history: "History"
        case .downloads: "Downloads"
        case .bookmarks: "Bookmarks"
        case .profiles: "Profiles"
        }
    }

    var symbol: String {
        switch self {
        case .settings: "gearshape.fill"
        case .history: "clock.arrow.circlepath"
        case .downloads: "arrow.down.circle.fill"
        case .bookmarks: "star.fill"
        case .profiles: "person.2.fill"
        }
    }

    /// Same page, ignoring the settings section. One tab per kind is reused.
    func isSameKind(as other: InternalPage) -> Bool {
        switch (self, other) {
        case (.settings, .settings), (.history, .history), (.downloads, .downloads), (.bookmarks, .bookmarks), (.profiles, .profiles): true
        default: false
        }
    }
}

extension SettingsTab {
    /// Path segment in `parallax://settings/<slug>`.
    var slug: String {
        switch self {
        case .general: "general"
        case .newTab: "new-tab"
        }
    }
}
