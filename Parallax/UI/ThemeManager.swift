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

/// The active chrome theme and the user's saved themes. App-wide: every window and profile shares it
/// (see docs/THEMING.md). `Theme.*` tokens read `tokens`, so SwiftUI re-renders views that used them.
@Observable
final class ThemeManager {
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

    /// Posted after the active theme changes, for AppKit views that cache colors or fonts.
    static let didChange = Notification.Name("ParallaxThemeDidChange")

    private(set) var tokens: ThemeTokens
    /// Themes the user saved or imported, newest last.
    private(set) var customThemes: [ThemeSpec]

    var spec: ThemeSpec { tokens.spec }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let directory: URL?
    @ObservationIgnored private var wallpaperCache: (file: String, image: NSImage)?

    enum Keys {
        static let active = "theme.active"
        static let custom = "theme.custom"
    }

    /// `directory` holds background images; nil keeps them in memory only (tests).
    init(defaults: UserDefaults, directory: URL? = ThemeManager.defaultDirectory) {
        self.defaults = defaults
        self.directory = directory
        let decoder = JSONDecoder()
        let active = defaults.data(forKey: Keys.active).flatMap { try? decoder.decode(ThemeSpec.self, from: $0) }
        tokens = ThemeTokens(spec: active.flatMap(Self.migrate) ?? ThemePresets.parallax)
        customThemes = defaults.data(forKey: Keys.custom).flatMap { try? decoder.decode([ThemeSpec].self, from: $0) } ?? []
    }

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
        if spec.id == id { apply(ThemePresets.parallax) }
        if let file = theme.background.imageFile, !allThemes.contains(where: { $0.background.imageFile == file }),
           spec.background.imageFile != file, let directory {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(file))
        }
    }

    private func persistCustom() {
        if let data = try? JSONEncoder().encode(customThemes) { defaults.set(data, forKey: Keys.custom) }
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
