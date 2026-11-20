import SwiftUI
import WebKit

/// A color that marks a profile's windows, as Chrome's profile colors do.
enum ProfileColor: String, Codable, CaseIterable, Identifiable {
    case gray, blue, teal, green, yellow, orange, red, pink, purple

    var id: String { rawValue }

    var color: Color {
        switch self {
        case .gray: Color(red: 0.56, green: 0.56, blue: 0.58)
        case .blue: Color(red: 0.29, green: 0.56, blue: 0.98)
        case .teal: Color(red: 0.20, green: 0.74, blue: 0.76)
        case .green: Color(red: 0.30, green: 0.78, blue: 0.45)
        case .yellow: Color(red: 0.95, green: 0.77, blue: 0.20)
        case .orange: Color(red: 0.98, green: 0.56, blue: 0.20)
        case .red: Color(red: 0.95, green: 0.33, blue: 0.33)
        case .pink: Color(red: 0.94, green: 0.40, blue: 0.68)
        case .purple: Color(red: 0.62, green: 0.45, blue: 0.95)
        }
    }

    var name: String { rawValue.capitalized }
}

/// One local profile. No account, no password, no sync: just a name, a color and its own data.
struct ProfileInfo: Codable, Identifiable, Equatable {
    var id: BrowserProfile
    var name: String
    var color: ProfileColor
    var created: Date

    /// Two letters for the avatar circle.
    var initials: String {
        let words = name.split(whereSeparator: { $0.isWhitespace })
        let letters = words.count > 1 ? words.prefix(2).compactMap(\.first) : Array(name.prefix(1))
        return String(letters).uppercased()
    }
}

/// The list of local profiles, saved in `profiles.json`.
@MainActor
final class ProfileStore: ObservableObject {
    /// The running app's list, for labels drawn outside a window's own store.
    static weak var current: ProfileStore?

    static let maxNameLength = 40

    @Published private(set) var profiles: [ProfileInfo]
    /// Set by "Add Profile…" in the ⋮ menu so the profiles page opens with the new-profile form.
    @Published var composeRequested = false
    /// Chrome's "Show on startup": with more than one profile, launch opens the profile chooser
    /// instead of a window. App-wide, saved in `.standard`; on unless turned off.
    @Published var showsChooserOnStartup: Bool {
        didSet { preferences?.set(showsChooserOnStartup, forKey: Self.chooserKey) }
    }
    private let fileURL: URL?
    private let preferences: UserDefaults?
    static let chooserKey = "profiles.showChooserOnStartup"

    init(profiles: [ProfileInfo], fileURL: URL? = nil, preferences: UserDefaults? = nil) {
        self.profiles = profiles.isEmpty ? [Self.seedPersonal] : profiles
        self.fileURL = fileURL
        self.preferences = preferences
        showsChooserOnStartup = preferences?.object(forKey: Self.chooserKey) as? Bool ?? true
    }

    /// Whether a launch opens the chooser: only when there is a choice to make.
    var opensChooserAtLaunch: Bool { profiles.count > 1 && showsChooserOnStartup }

    /// Personal and Work, as every build before profiles had them.
    static func standardSeed() -> [ProfileInfo] { [seedPersonal, seedWork] }

    private static let seedPersonal = ProfileInfo(id: .personal, name: "Personal", color: .blue, created: .distantPast)
    private static let seedWork = ProfileInfo(id: .work, name: "Work", color: .orange, created: .distantPast)

    /// Loads `profiles.json`. The first launch with profiles writes the file: an install that
    /// already has data keeps Personal and Work (with all their data), a new one starts with
    /// Personal only.
    static func live() -> ProfileStore {
        let url = AppSupport.file("profiles.json")
        if let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode([ProfileInfo].self, from: data), !saved.isEmpty {
            return ProfileStore(profiles: saved, fileURL: url, preferences: .standard)
        }
        let existing = ["windows.json", "history-personal.json", "history-work.json",
                        "bookmarks-personal.json", "bookmarks-work.json", "sites-personal.json", "sites-work.json"]
            .contains { FileManager.default.fileExists(atPath: AppSupport.file($0).path) }
        let store = ProfileStore(profiles: existing ? standardSeed() : [seedPersonal], fileURL: url, preferences: .standard)
        store.save()
        return store
    }

    /// The profile a window opens in when none is named: the first in the list.
    var defaultProfile: BrowserProfile { profiles.first?.id ?? .personal }

    func info(for profile: BrowserProfile) -> ProfileInfo? {
        profiles.first { $0.id == profile }
    }

    func contains(_ profile: BrowserProfile) -> Bool { info(for: profile) != nil }

    /// A known profile, else the default one. Private stays private.
    func resolve(_ profile: BrowserProfile) -> BrowserProfile {
        profile.isPrivate || contains(profile) ? profile : defaultProfile
    }

    @discardableResult
    func create(name: String, color: ProfileColor? = nil) -> ProfileInfo {
        let info = ProfileInfo(id: .make(), name: Self.clean(name, fallback: nextDefaultName()),
                               color: color ?? nextColor(), created: Date())
        profiles.append(info)
        save()
        return info
    }

    func rename(_ profile: BrowserProfile, to name: String) {
        guard let i = profiles.firstIndex(where: { $0.id == profile }) else { return }
        profiles[i].name = Self.clean(name, fallback: profiles[i].name)
        save()
    }

    func recolor(_ profile: BrowserProfile, to color: ProfileColor) {
        guard let i = profiles.firstIndex(where: { $0.id == profile }) else { return }
        profiles[i].color = color
        save()
    }

    /// Takes the profile off the list. The last profile stays. The caller erases its data.
    @discardableResult
    func remove(_ profile: BrowserProfile) -> Bool {
        guard profiles.count > 1, let i = profiles.firstIndex(where: { $0.id == profile }) else { return false }
        profiles.remove(at: i)
        save()
        return true
    }

    func nextDefaultName() -> String {
        var n = profiles.count + 1
        while profiles.contains(where: { $0.name == "Profile \(n)" }) { n += 1 }
        return "Profile \(n)"
    }

    private func nextColor() -> ProfileColor {
        let used = Set(profiles.map(\.color))
        return ProfileColor.allCases.first { !used.contains($0) && $0 != .gray }
            ?? ProfileColor.allCases[profiles.count % ProfileColor.allCases.count]
    }

    private static func clean(_ name: String, fallback: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : String(trimmed.prefix(maxNameLength))
    }

    private func save() {
        guard let fileURL, let data = try? JSONEncoder().encode(profiles) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}

/// Everything one profile keeps apart from the others, shared by all of its windows.
@MainActor
final class ProfileContext {
    let profile: BrowserProfile
    let settings: BrowserSettings
    let history: HistoryStore
    let bookmarks: BookmarkStore
    let sites: SiteSettingsStore
    /// One downloads list for every window of the profile, as in Chrome.
    let downloads: DownloadManager

    init(profile: BrowserProfile, settings: BrowserSettings, history: HistoryStore,
         bookmarks: BookmarkStore, sites: SiteSettingsStore, downloads: DownloadManager? = nil) {
        self.profile = profile
        self.settings = settings
        self.history = history
        self.bookmarks = bookmarks
        self.sites = sites
        self.downloads = downloads ?? DownloadManager()
    }

    /// The profile's saved stores on disk. Settings come from the profile's own defaults suite,
    /// with app-wide settings (appearance, assistant setup) read from `.standard`.
    static func live(_ profile: BrowserProfile) -> ProfileContext {
        ProfileContext(profile: profile,
                       settings: BrowserSettings.forProfile(profile),
                       history: HistoryStore(fileURL: profile.dataFile("history")),
                       bookmarks: BookmarkStore(fileURL: profile.dataFile("bookmarks")),
                       sites: SiteSettingsStore(fileURL: profile.dataFile("sites")))
    }

    /// In-memory stores for tests. Settings share `shared` for app-wide values.
    static func ephemeral(_ profile: BrowserProfile, shared: UserDefaults) -> ProfileContext {
        let own = UserDefaults(suiteName: "parallax.ephemeral.\(UUID().uuidString)")!
        return ProfileContext(profile: profile, settings: BrowserSettings(defaults: own, shared: shared),
                              history: HistoryStore(), bookmarks: BookmarkStore(), sites: SiteSettingsStore())
    }
}

/// Erases what a deleted profile left on disk and in WebKit.
@MainActor
enum ProfileEraser {
    static func erase(_ profile: BrowserProfile) {
        guard !profile.isPrivate else { return }
        for base in ["history", "bookmarks", "sites"] {
            try? FileManager.default.removeItem(at: profile.dataFile(base))
        }
        if profile != .personal && profile != .work {
            try? FileManager.default.removeItem(at: profile.folder)
        }
        if let suite = profile.defaultsSuiteName {
            UserDefaults.standard.removePersistentDomain(forName: suite)
        } else {
            BrowserSettings.removeProfileValues(from: .standard)
        }
        if profile == .personal {
            let store = WKWebsiteDataStore.default()
            store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) { }
        } else if let id = profile.dataStoreIdentifier {
            removeStore(id, attempts: 5)
        }
    }

    /// WebKit refuses to remove a store while a web view still uses it. Windows close a beat
    /// after they are asked to, so try again a few times.
    private static func removeStore(_ id: UUID, attempts: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            WKWebsiteDataStore.remove(forIdentifier: id) { error in
                guard error != nil, attempts > 1 else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { removeStore(id, attempts: attempts - 1) }
                }
            }
        }
    }
}
