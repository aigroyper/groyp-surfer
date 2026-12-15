import AppKit
import Carbon.HIToolbox
import Combine

/// A page of the side panel's website saved in the button's right-click menu (a chat, a project, a bot).
struct SidePanelPage: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var url: URL

    /// A saved page for `url` on `site`, named from the page title, or nil when it is on another site.
    static func make(name: String, url: URL, site: URL = SidePanelSite.defaultURL) -> SidePanelPage? {
        guard SidePanelSite.isOnSite(url, site: site) else { return nil }
        return SidePanelPage(id: UUID().uuidString, name: cleanName(name, url: url), url: url)
    }

    /// The title without the site's name after it ("Trip planner - Grok" → "Trip planner"). A title
    /// that is only the site's name becomes the site's name and the first part of the path.
    static func cleanName(_ title: String, url: URL) -> String {
        let site = SidePanelSite.shortName(for: url)
        var name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        for separator in [" - ", " | ", " – ", " — "] {
            guard let range = name.range(of: separator, options: .backwards) else { continue }
            if name[range.upperBound...].trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(site) == .orderedSame {
                name = String(name[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            }
        }
        if name.isEmpty || name.caseInsensitiveCompare(site) == .orderedSame {
            let path = url.path.split(separator: "/").map(String.init)
            name = path.first.map { "\(site) \($0)" } ?? site
        }
        return name
    }
}

/// A key and modifiers for the side panel's shortcut, stored in Carbon's terms.
struct OverlayHotKey: Codable, Equatable {
    var keyCode: UInt32
    /// Carbon modifier bits (`optionKey`, `cmdKey`, …).
    var modifiers: UInt32
    /// What the key prints, for the label ("Space", "G").
    var keyName: String

    /// ⌥Space: free on a stock Mac (Spotlight is ⌘Space, input sources ⌃Space). It only works while
    /// one of the app's windows is in front.
    static let standard = OverlayHotKey(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey), keyName: "Space")

    var label: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + keyName
    }

    /// A shortcut from a key press, or nil without ⌘, ⌥ or ⌃ (a bare key or ⇧-key would steal typing).
    static func from(keyCode: UInt16, flags: NSEvent.ModifierFlags, characters: String?) -> OverlayHotKey? {
        var mods: UInt32 = 0
        if flags.contains(.command) { mods |= UInt32(cmdKey) }
        if flags.contains(.option) { mods |= UInt32(optionKey) }
        if flags.contains(.control) { mods |= UInt32(controlKey) }
        guard mods != 0 else { return nil }
        if flags.contains(.shift) { mods |= UInt32(shiftKey) }
        return OverlayHotKey(keyCode: UInt32(keyCode), modifiers: mods, keyName: name(keyCode: keyCode, characters: characters))
    }

    static func name(keyCode: UInt16, characters: String?) -> String {
        switch Int(keyCode) {
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Delete: return "⌫"
        case kVK_Escape: return "⎋"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        default:
            if let f = fKeys[Int(keyCode)] { return f }
            let text = (characters ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            return text.isEmpty ? "Key \(keyCode)" : text
        }
    }

    private static let fKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
    ]
}

/// The side panel's own settings, app-wide (not per profile), in their own defaults keys. The keys
/// keep their `grokOverlay.` names from when the panel always showed grok.com.
@MainActor
final class SidePanelPrefs: ObservableObject {
    static let shared = SidePanelPrefs(defaults: .standard)

    private let defaults: UserDefaults
    enum Key {
        static let enabled = "grokOverlay.enabled"
        static let hotKey = "grokOverlay.hotKey"
        static let lastURL = "grokOverlay.lastURL"
        static let bots = "grokOverlay.bots"
        static let columnWidth = "grokOverlay.columnWidth"
        static let showButton = "grokOverlay.showButton"
        static let siteURL = "grokOverlay.siteURL"
    }

    /// The shortcut opens and closes the panel.
    @Published var enabled: Bool { didSet { defaults.set(enabled, forKey: Key.enabled) } }
    @Published var hotKey: OverlayHotKey { didSet { save(hotKey, Key.hotKey) } }
    /// The panel's button in the toolbar. On by default; off hides it, the shortcut still works.
    @Published var showButton: Bool { didSet { defaults.set(showButton, forKey: Key.showButton) } }
    /// The website the panel shows. grok.com until the person sets another. Set it with `setSite`.
    @Published private(set) var siteURL: URL
    @Published var bots: [SidePanelPage] { didSet { save(bots, Key.bots) } }
    /// The page the panel showed last, so it opens there again (on the panel's site only).
    @Published private(set) var lastURL: URL?
    /// Width of the panel's card, set by dragging its left edge.
    @Published var columnWidth: Double { didSet { defaults.set(columnWidth, forKey: Key.columnWidth) } }
    static let columnWidths: ClosedRange<Double> = 320...900
    static let defaultColumnWidth: Double = 420

    init(defaults: UserDefaults) {
        self.defaults = defaults
        enabled = defaults.object(forKey: Key.enabled) as? Bool ?? true
        hotKey = Self.load(OverlayHotKey.self, defaults, Key.hotKey) ?? .standard
        showButton = defaults.object(forKey: Key.showButton) as? Bool ?? true
        let site = defaults.string(forKey: Key.siteURL).flatMap(SidePanelSite.url(from:)) ?? SidePanelSite.defaultURL
        siteURL = site
        bots = Self.load([SidePanelPage].self, defaults, Key.bots) ?? []
        let width = defaults.object(forKey: Key.columnWidth) as? Double ?? Self.defaultColumnWidth
        columnWidth = min(max(width, Self.columnWidths.lowerBound), Self.columnWidths.upperBound)
        lastURL = defaults.url(forKey: Key.lastURL).flatMap { SidePanelSite.isOnSite($0, site: site) ? $0 : nil }
    }

    /// The toolbar button's text: the site's registrable domain, such as "grok.com".
    var siteLabel: String { SidePanelSite.label(for: siteURL) }

    /// Where the panel opens: the last page it showed on its site, else the site's address.
    var startURL: URL { lastURL ?? siteURL }

    /// Sets the panel's website from a typed address. False (and nothing changes) unless it is an
    /// http or https address. A different site forgets the last page, so the panel opens the new site.
    @discardableResult
    func setSite(_ typed: String) -> Bool {
        guard let url = SidePanelSite.url(from: typed) else { return false }
        guard url != siteURL else { return true }
        siteURL = url
        defaults.set(url.absoluteString, forKey: Key.siteURL)
        if !SidePanelSite.isOnSite(lastURL, site: url) {
            lastURL = nil
            defaults.removeObject(forKey: Key.lastURL)
        }
        return true
    }

    /// True when `url` is on the panel's website.
    func isOnSite(_ url: URL?) -> Bool { SidePanelSite.isOnSite(url, site: siteURL) }

    func remember(_ url: URL?) {
        guard let url, isOnSite(url), url != lastURL else { return }
        lastURL = url
        defaults.set(url, forKey: Key.lastURL)
    }

    /// Saved pages on the panel's current website, for the button's menu.
    var siteBots: [SidePanelPage] { bots.filter { isOnSite($0.url) } }

    /// Saves `url` in the switcher. Returns the saved entry, or nil when `url` is on another site.
    @discardableResult
    func save(url: URL, title: String) -> SidePanelPage? {
        if let i = bots.firstIndex(where: { Self.same($0.url, url) }) {
            return bots[i]
        }
        guard let bot = SidePanelPage.make(name: title, url: url, site: siteURL) else { return nil }
        bots.append(bot)
        return bot
    }

    func isSaved(_ url: URL?) -> Bool {
        guard let url else { return false }
        return bots.contains { Self.same($0.url, url) }
    }

    func remove(_ bot: SidePanelPage) { bots.removeAll { $0.id == bot.id } }

    func rename(_ bot: SidePanelPage, to name: String) {
        guard let i = bots.firstIndex(where: { $0.id == bot.id }) else { return }
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty { bots[i].name = clean }
    }

    func move(from source: IndexSet, to destination: Int) { bots.move(fromOffsets: source, toOffset: destination) }

    /// The saved entry the overlay is showing, if any.
    func bot(for url: URL?) -> SidePanelPage? {
        guard let url else { return nil }
        return bots.first { Self.same($0.url, url) }
    }

    /// Same page, ignoring a trailing slash, the fragment and case in the host.
    static func same(_ a: URL, _ b: URL) -> Bool { key(a) == key(b) }

    private static func key(_ url: URL) -> String {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        c.host = c.host?.lowercased()
        c.fragment = nil
        if c.path.hasSuffix("/") { c.path.removeLast() }
        return c.string ?? url.absoluteString
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }

    private static func load<T: Decodable>(_ type: T.Type, _ defaults: UserDefaults, _ key: String) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
}

/// What the panel can drop into its page's message box from the browser's current page.
struct OverlayPageContext: Equatable {
    var title: String
    var url: URL
    var selection: String

    var linkText: String {
        title.isEmpty ? url.absoluteString : "\(title)\n\(url.absoluteString)"
    }

    /// The selection quoted, with where it came from.
    var selectionText: String? {
        let text = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let quoted = text.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n")
        return "\(quoted)\n\nFrom \(title.isEmpty ? url.absoluteString : "\(title) (\(url.absoluteString))")"
    }
}
