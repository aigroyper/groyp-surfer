import SwiftUI
import AppKit
import Observation
import CryptoKit

/// Resolved values of the active theme, rebuilt once per change so token reads stay cheap.
struct ThemeTokens {
    let spec: ThemeSpec
    let colors: [ColorRole: Color]
    let nsColors: [ColorRole: NSColor]

    init(spec: ThemeSpec) {
        self.spec = spec
        var colors: [ColorRole: Color] = [:]
        var ns: [ColorRole: NSColor] = [:]
        for role in ColorRole.allCases {
            let d = spec.dark[role].ns, l = spec.light[role].ns
            let color = NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? d : l
            }
            ns[role] = color
            colors[role] = Color(nsColor: color)
        }
        self.colors = colors
        self.nsColors = ns
    }

    func color(_ role: ColorRole) -> Color { colors[role] ?? .clear }
    func nsColor(_ role: ColorRole) -> NSColor { nsColors[role] ?? .clear }
}

/// One profile's chrome theme, plus the saved themes every profile can pick from.
///
/// Each profile has its own active theme (stored in the profile's settings suite), so changing
/// the theme in one profile's window leaves the others alone. The saved-theme library is
/// app-wide: a theme saved or imported in one profile is offered in all of them.
/// `Theme.*` tokens read `ThemeManager.current.tokens` (see `ThemeScope`), so SwiftUI re-renders
/// the views that used them when this profile's theme changes.
@Observable
final class ThemeManager {
    /// A standalone theme for code that runs with no profile at all: unit tests, and the
    /// moment before the first window exists. Never written to.
    static let shared = ThemeManager(defaults: sharedDefaults)

    /// Real settings normally. Unit tests and DEBUG automation runs get a throwaway store, so they
    /// never change the theme of the Parallax you actually use.
    private static var sharedDefaults: UserDefaults {
        let args = ProcessInfo.processInfo.arguments
        let isTest = NSClassFromString("XCTestCase") != nil
        guard isTest || args.contains("-NGAutomation") else { return .standard }
        let name = "local.parallax.theme-ephemeral"
        let d = UserDefaults(suiteName: name) ?? .standard
        d.removePersistentDomain(forName: name)
        return d
    }

    /// The theme to draw with now: the window being laid out or handling an event, else the
    /// key window's, else the default profile's.
    static var current: ThemeManager {
        if let scoped = ThemeScope.stack.last ?? ThemeScope.ambient { return scoped }
        #if DEBUG
        ThemeProbe.unscoped += 1
        #endif
        if let key = ThemeScope.manager(for: NSApp?.keyWindow ?? NSApp?.mainWindow) { return key }
        return fallback?() ?? shared
    }

    /// The default profile's theme, used when no window is in play. Set by the app model.
    nonisolated(unsafe) static var fallback: (() -> ThemeManager?)?

    /// The theme of `window` (a browser window or one of its popups), else `current`.
    static func forWindow(_ window: NSWindow?) -> ThemeManager { ThemeScope.manager(for: window) ?? current }

    /// Posted after a profile's active theme changes, for AppKit views that cache colors or
    /// fonts. The object is the `ThemeManager` that changed.
    static let didChange = Notification.Name("ParallaxThemeDidChange")

    private(set) var tokens: ThemeTokens
    /// Themes the user saved or imported, newest last. Shared by every profile.
    private(set) var customThemes: [ThemeSpec]

    var spec: ThemeSpec { tokens.spec }

    /// This profile's settings: the active theme.
    @ObservationIgnored private let defaults: UserDefaults
    /// App-wide settings: the saved-theme library. The same store as `defaults` for Personal.
    @ObservationIgnored private let library: UserDefaults
    @ObservationIgnored private let directory: URL?
    @ObservationIgnored private var wallpaperCache: (file: String, image: NSImage)?

    enum Keys {
        static let active = "theme.active"
        static let custom = "theme.custom"
    }

    /// `defaults` holds the profile's active theme and `library` the saved themes (nil: the same
    /// store). `directory` holds background images; nil keeps them in memory only (tests).
    init(defaults: UserDefaults, library: UserDefaults? = nil, directory: URL? = ThemeManager.defaultDirectory) {
        self.defaults = defaults
        self.library = library ?? defaults
        self.directory = directory
        let decoder = JSONDecoder()
        let active = defaults.data(forKey: Keys.active).flatMap { try? decoder.decode(ThemeSpec.self, from: $0) }
        tokens = ThemeTokens(spec: active.flatMap(Self.migrate) ?? ThemePresets.parallax)
        customThemes = self.library.data(forKey: Keys.custom).flatMap { try? decoder.decode([ThemeSpec].self, from: $0) } ?? []
        Self.peers.removeAll { $0.value == nil }
        Self.peers.append(Weak(value: self))
    }

    // MARK: Profiles

    private struct Weak { weak var value: ThemeManager? }
    /// Live managers, so a theme saved in one profile shows up in the others' lists.
    nonisolated(unsafe) private static var peers: [Weak] = []

    /// Other profiles' managers that share this one's saved-theme library.
    private var libraryPeers: [ThemeManager] {
        Self.peers.compactMap(\.value).filter { $0 !== self && $0.library === library }
    }

    /// Keys this manager keeps in a profile's own settings, copied once from the app-wide store
    /// when an existing profile first gets a theme of its own.
    static let profileKeys = [Keys.active]

    /// Maps a saved active theme onto the themes that ship now. Retired presets fall back to the default;
    /// the default's old "Orbit" id becomes Parallax, keeping edits like corner radius or fonts but
    /// taking Parallax's colors, since the old accent is what the rename replaced.
    static func migrate(_ saved: ThemeSpec) -> ThemeSpec? {
        if ThemePresets.retiredIDs.contains(saved.id) { return nil }
        guard saved.id == ThemePresets.legacyDefaultID else { return saved }
        var s = saved
        s.id = ThemePresets.parallax.id
        s.name = ThemePresets.parallax.name
        s.dark = ThemePresets.parallax.dark
        s.light = ThemePresets.parallax.light
        return s
    }

    static var defaultDirectory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Themes", isDirectory: true)
    }

    // MARK: Applying

    /// Makes `spec` the active theme and saves it. Cheap enough to call on every slider tick.
    func apply(_ spec: ThemeSpec) {
        guard spec != tokens.spec else { return }
        tokens = ThemeTokens(spec: spec)
        if let data = try? JSONEncoder().encode(spec) { defaults.set(data, forKey: Keys.active) }
        wallpaperCache = nil
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// Edits the active theme in place.
    func update(_ change: (inout ThemeSpec) -> Void) {
        var s = spec
        change(&s)
        apply(s)
    }

    var allThemes: [ThemeSpec] { ThemePresets.all + customThemes }

    func isPreset(_ id: String) -> Bool { ThemePresets.preset(id: id) != nil }
    func isCustom(_ id: String) -> Bool { customThemes.contains { $0.id == id } }

    /// The saved theme the active one came from, if it hasn't been edited since.
    var activeMatchesSaved: Bool { allThemes.contains { $0 == spec } }

    // MARK: Saved themes

    /// Saves the active theme. An edited preset becomes a new custom theme; an edited custom theme is overwritten.
    @discardableResult
    func saveActive(as name: String? = nil) -> ThemeSpec {
        var s = spec
        if isPreset(s.id) || name != nil && !isCustom(s.id) {
            s = s.copy(named: name ?? Self.uniqueName("\(s.name) Copy", in: customThemes.map(\.name)))
        } else if let name {
            s.name = name
        }
        upsert(s)
        apply(s)
        return s
    }

    func upsert(_ theme: ThemeSpec) {
        if let i = customThemes.firstIndex(where: { $0.id == theme.id }) {
            customThemes[i] = theme
        } else {
            customThemes.append(theme)
        }
        persistCustom()
    }

    func delete(id: String) {
        guard let theme = customThemes.first(where: { $0.id == id }) else { return }
        customThemes.removeAll { $0.id == id }
        persistCustom()
        // A profile still using the deleted theme goes back to the default, as this one does.
        for manager in [self] + libraryPeers where manager.spec.id == id { manager.apply(ThemePresets.parallax) }
        let inUse = ([self] + libraryPeers).contains { $0.spec.background.imageFile == theme.background.imageFile }
        if let file = theme.background.imageFile, !allThemes.contains(where: { $0.background.imageFile == file }),
           !inUse, let directory {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(file))
        }
    }

    private func persistCustom() {
        if let data = try? JSONEncoder().encode(customThemes) { library.set(data, forKey: Keys.custom) }
        for peer in libraryPeers where peer.customThemes != customThemes { peer.customThemes = customThemes }
    }

    static func uniqueName(_ base: String, in names: [String]) -> String {
        guard names.contains(base) else { return base }
        var n = 2
        while names.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    // MARK: Import / export

    /// A self-contained file: the background image, if any, is embedded.
    func exportData(for theme: ThemeSpec) throws -> Data {
        var t = theme
        if let file = t.background.imageFile, let data = imageData(file: file) {
            t.background.imageData = data.base64EncodedString()
        }
        t.background.imageFile = nil
        return try t.encodedFile()
    }

    /// Reads a theme file, saves it as a custom theme (with a fresh id) and applies it.
    @discardableResult
    func importTheme(data: Data) throws -> ThemeSpec {
        var t = try ThemeSpec.decodeFile(data)
        t.id = UUID().uuidString.lowercased()
        t.name = Self.uniqueName(t.name, in: allThemes.map(\.name))
        t.background.imageFile = nil
        if let embedded = t.background.imageData {
            t.background.imageData = nil
            if let bytes = Data(base64Encoded: embedded), NSImage(data: bytes) != nil {
                t.background.imageFile = try storeImage(bytes)
            } else if t.background.kind == .image {
                t.background.kind = .none
            }
        } else if t.background.kind == .image {
            t.background.kind = .none
        }
        upsert(t)
        apply(t)
        return t
    }

    // MARK: Background images

    /// Copies image bytes into the themes folder and returns the file name. Content-addressed, so
    /// importing the same wallpaper twice stores one file.
    func storeImage(_ data: Data) throws -> String {
        guard NSImage(data: data) != nil else { throw ThemeFileError.unreadable }
        let digest = SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
        let name = "wallpaper-\(digest).img"
        if let directory {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: url.path) { try data.write(to: url, options: .atomic) }
        } else {
            memoryImages[name] = data
        }
        return name
    }

    @ObservationIgnored private var memoryImages: [String: Data] = [:]

    func imageData(file: String) -> Data? {
        // File names are ours; refuse anything that could walk out of the folder.
        guard !file.contains("/"), !file.contains("..") else { return nil }
        if let directory { return try? Data(contentsOf: directory.appendingPathComponent(file)) }
        return memoryImages[file]
    }

    /// The active theme's background image, cached.
    var wallpaper: NSImage? {
        guard spec.background.kind == .image, let file = spec.background.imageFile else { return nil }
        if let cache = wallpaperCache, cache.file == file { return cache.image }
        guard let data = imageData(file: file), let image = NSImage(data: data) else { return nil }
        wallpaperCache = (file, image)
        return image
    }
}

#if DEBUG
/// Counters for the `themeprobe` automation command: theme reads that had no window to go by,
/// and how often windows of different themes were waiting to update at once.
enum ThemeProbe {
    nonisolated(unsafe) static var unscoped = 0
    nonisolated(unsafe) static var multi = 0
    nonisolated(unsafe) static var forced = 0
}
#endif
