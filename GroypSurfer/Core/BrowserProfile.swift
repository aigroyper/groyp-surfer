import WebKit

/// Which profile a window belongs to. Each local profile keeps its own cookies and site data,
/// history, bookmarks, site permissions, settings and downloads list. Private is a throwaway
/// store that borrows the settings of the profile it was opened from. Tor is Private whose
/// store loads only through the bundled tor (`TorLauncher`).
///
/// The id is the stored value: `personal` and `work` for the two profiles Groyp Surfer always had,
/// a lowercased UUID for every profile made since, `private` for private windows and `tor` for
/// private windows with Tor.
struct BrowserProfile: Hashable, Codable, CustomStringConvertible {
    let rawValue: String

    init?(rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        self.rawValue = trimmed
    }

    private init(fixed: String) { rawValue = fixed }

    static let personal = BrowserProfile(fixed: "personal")
    static let work = BrowserProfile(fixed: "work")
    static let `private` = BrowserProfile(fixed: "private")
    /// A private window whose pages load through Tor.
    static let tor = BrowserProfile(fixed: "tor")

    /// A new profile id.
    static func make() -> BrowserProfile { BrowserProfile(fixed: UUID().uuidString.lowercased()) }

    /// Stable id for the Work website-data store. Personal uses WebKit's default store.
    static let workIdentifier = UUID(uuidString: "A7C3E1B2-4D5F-4A6B-8C9D-0E1F2A3B4C5D")!

    /// Private and Tor windows: no history, session, extensions or saved site data. Every
    /// private-window rule applies to Tor windows through this.
    var isPrivate: Bool { self == .private || self == .tor }
    var isTor: Bool { self == .tor }
    var recordsHistory: Bool { !isPrivate }
    var persistsSession: Bool { !isPrivate }

    /// The profile's name, as shown in window titles and labels.
    @MainActor var label: String {
        if isTor { return "Tor" }
        if isPrivate { return "Private" }
        if let name = ProfileStore.current?.info(for: self)?.name { return name }
        switch self {
        case .personal: return "Personal"
        case .work: return "Work"
        default: return "Profile"
        }
    }

    /// The WebKit data-store id for this profile. Personal uses the default store and has none.
    var dataStoreIdentifier: UUID? {
        switch self {
        case .personal, .private, .tor: return nil
        case .work: return Self.workIdentifier
        default: return UUID(uuidString: rawValue)
        }
    }

    /// A new private store on every call, proxied through tor for Tor. Other profiles return
    /// their shared persistent store.
    @MainActor func makeDataStore() -> WKWebsiteDataStore {
        if isTor { return TorLauncher.shared.makeDataStore() }
        if isPrivate { return .nonPersistent() }
        if self == .personal { return .default() }
        guard let id = dataStoreIdentifier else { return .nonPersistent() }
        return WKWebsiteDataStore(forIdentifier: id)
    }

    /// Where this profile keeps one of its JSON files. Personal and Work keep the names they
    /// always had (`history-personal.json`); newer profiles get a folder of their own.
    func dataFile(_ base: String) -> URL {
        switch self {
        case .personal, .work: AppSupport.file("\(base)-\(rawValue).json")
        default: folder.appendingPathComponent("\(base).json")
        }
    }

    /// The folder of a profile made after Personal and Work.
    var folder: URL {
        AppSupport.directory.appendingPathComponent("Profiles", isDirectory: true)
            .appendingPathComponent(rawValue, isDirectory: true)
    }

    /// The UserDefaults suite holding this profile's settings. Personal uses `.standard`.
    var defaultsSuiteName: String? {
        guard self != .personal, !isPrivate else { return nil }
        return "\(Bundle.main.bundleIdentifier ?? "local.personal.parallax").profile.\(rawValue)"
    }

    var description: String { rawValue }

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        guard let profile = BrowserProfile(rawValue: value) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Empty profile id"))
        }
        self = profile
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

enum AppSupport {
    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Parallax", isDirectory: true)
    }

    static func file(_ name: String) -> URL { directory.appendingPathComponent(name) }
}
