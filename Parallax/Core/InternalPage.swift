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
    /// `parallax://task-manager`: every tab's memory and state, as Chrome's Task Manager.
    case taskManager
    /// `parallax://assistant`: the assistant full width, with its threads on the left.
    case assistant
    /// `parallax://extensions`: the profile's web extensions, as chrome://extensions.
    case extensions
    /// `parallax://notes`: pages kept as Markdown files in a local folder, with a block editor.
    case notes
    /// A Markdown file from anywhere on the Mac, rendered and editable, saved back to the file.
    /// Its address is the file's own `file://` URL.
    case markdownFile(URL)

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
        case ("task-manager", 0):
            self = .taskManager
        case ("assistant", 0):
            self = .assistant
        case ("extensions", 0):
            self = .extensions
        case ("notes", 0):
            self = .notes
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
        case .taskManager: URL(string: "parallax://task-manager")!
        case .assistant: URL(string: "parallax://assistant")!
        case .extensions: URL(string: "parallax://extensions")!
        case .notes: URL(string: "parallax://notes")!
        case .markdownFile(let file): file
        }
    }

    var title: String {
        switch self {
        case .settings: "Settings"
        case .history: "History"
        case .downloads: "Downloads"
        case .bookmarks: "Bookmarks"
        case .profiles: "Profiles"
        case .taskManager: "Task Manager"
        case .assistant: "Assistant"
        case .extensions: "Extensions"
        case .notes: "Notes"
        case .markdownFile(let file): file.deletingPathExtension().lastPathComponent
        }
    }

    var symbol: Lucide {
        switch self {
        case .settings: .settings
        case .history: .history
        case .downloads: .circleArrowDownFill
        case .bookmarks: .starFill
        case .profiles: .users
        case .taskManager: .gauge
        case .assistant: .sparkles
        case .extensions: .puzzle
        case .notes: .notebookPen
        case .markdownFile: .fileText
        }
    }

    /// Same page, ignoring the settings section. One tab per kind is reused.
    func isSameKind(as other: InternalPage) -> Bool {
        switch (self, other) {
        case (.settings, .settings), (.history, .history), (.downloads, .downloads), (.bookmarks, .bookmarks), (.profiles, .profiles), (.taskManager, .taskManager), (.assistant, .assistant), (.extensions, .extensions), (.notes, .notes): true
        case let (.markdownFile(a), .markdownFile(b)): a.standardizedFileURL == b.standardizedFileURL
        default: false
        }
    }
}

extension SettingsTab {
    /// Path segment in `parallax://settings/<slug>`.
    var slug: String {
        switch self {
        case .general: "general"
        case .appearance: "appearance"
        case .newTab: "new-tab"
        case .privacy: "privacy"
        case .shields: "shields"
        case .security: "security"
        case .autofill: "autofill"
        case .performance: "performance"
        }
    }
}
