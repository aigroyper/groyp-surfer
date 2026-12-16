import Foundation

/// Browser pages reached by a `groyp://` address. Each opens in a tab of its own, as
/// `chrome://settings` does. Only the address bar and the browser itself open these;
/// a web page can't link to them, since WebKit has no handler for the scheme.
///
/// These pages used to be `parallax://` addresses, from before the app was called Groyp Surfer.
/// Those still open the same page (from history, bookmarks, a restored tab or typed), and the
/// page then shows its `groyp://` address.
enum InternalPage: Equatable {
    /// `groyp://settings` opens General. `groyp://settings/new-tab` opens that section.
    case settings(SettingsTab)
    case history
    case downloads
    case bookmarks
    /// `groyp://profiles`: create, rename, recolor and delete local profiles.
    case profiles
    /// `groyp://task-manager`: every tab's memory and state, as Chrome's Task Manager.
    case taskManager
    /// `groyp://assistant`: the assistant full width, with its threads on the left.
    case assistant
    /// `groyp://extensions`: the profile's web extensions, as chrome://extensions.
    case extensions
    /// `groyp://notes`: pages kept as Markdown files in a local folder, with a block editor.
    case notes
    /// A Markdown file from anywhere on the Mac, rendered and editable, saved back to the file.
    /// Its address is the file's own `file://` URL.
    case markdownFile(URL)

    static let scheme = "groyp"
    /// The scheme these pages had before the rename. Accepted everywhere `scheme` is.
    static let legacyScheme = "parallax"

    /// `groyp`, or the old `parallax`, in any case.
    static func isInternalScheme(_ scheme: String?) -> Bool {
        guard let scheme = scheme?.lowercased() else { return false }
        return scheme == Self.scheme || scheme == Self.legacyScheme
    }

    init?(url: URL) {
        guard Self.isInternalScheme(url.scheme),
              let host = url.host(percentEncoded: false)?.lowercased() else { return nil }
        let parts = url.path(percentEncoded: false).split(separator: "/").map { $0.lowercased() }
        switch (host, parts.count) {
        case ("settings", 0):
            self = .settings(.general)
        case ("settings", 1):
            guard let tab = SettingsTab(slug: parts[0]) else { return nil }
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
        case .settings(.general): URL(string: "groyp://settings")!
        case .settings(let tab): URL(string: "groyp://settings/\(tab.slug)")!
        case .history: URL(string: "groyp://history")!
        case .downloads: URL(string: "groyp://downloads")!
        case .bookmarks: URL(string: "groyp://bookmarks")!
        case .profiles: URL(string: "groyp://profiles")!
        case .taskManager: URL(string: "groyp://task-manager")!
        case .assistant: URL(string: "groyp://assistant")!
        case .extensions: URL(string: "groyp://extensions")!
        case .notes: URL(string: "groyp://notes")!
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
    /// The page at `groyp://settings/<slug>`. The old Shields page's address opens Privacy, where its
    /// settings moved.
    init?(slug: String) {
        if slug == "shields" { self = .privacy; return }
        guard let tab = SettingsTab.allCases.first(where: { $0.slug == slug }) else { return nil }
        self = tab
    }

    /// Path segment in `groyp://settings/<slug>`.
    var slug: String {
        switch self {
        case .general: "general"
        case .appearance: "appearance"
        case .newTab: "new-tab"
        case .privacy: "privacy"
        case .security: "security"
        case .autofill: "autofill"
        case .performance: "performance"
        case .search: "search"
        case .sites: "sites"
        case .tor: "tor"
        case .assistant: "assistant"
        case .about: "about"
        }
    }
}
