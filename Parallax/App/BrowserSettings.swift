import Foundation
import Combine
import AppKit

/// Light/dark look for Parallax's own chrome (web pages pick their own colors).
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
    /// The value for `NSApp.appearance`; nil follows macOS.
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

/// A link tile on the new-tab page.
struct StartShortcut: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var url: URL

    static let defaults: [StartShortcut] = [
        StartShortcut(id: "x", title: "X", url: URL(string: "https://x.com/")!),
        StartShortcut(id: "youtube", title: "YouTube", url: URL(string: "https://www.youtube.com/")!),
        StartShortcut(id: "americafirst", title: "America First NJF", url: URL(string: "https://rumble.com/c/nickjfuentes/livestreams?e9s=src_v1_sa")!),
        StartShortcut(id: "spotify", title: "Spotify", url: URL(string: "https://open.spotify.com/")!),
        StartShortcut(id: "grok", title: "Grok", url: URL(string: "https://grok.com/")!),
        StartShortcut(id: "amazon", title: "Amazon", url: URL(string: "https://www.amazon.com/")!),
    ]

    /// Bump when `defaults` changes so a stock saved list picks up the new tiles once.
    static let defaultsRevision = 2

    static let maxCount = 12

    /// Short host shown under the title, e.g. "youtube.com".
    var subtitle: String {
        let host = url.host() ?? url.absoluteString
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// The America First NJF tile uses an AF mark instead of a one-letter monogram.
    var usesAFMark: Bool {
        if title.caseInsensitiveCompare("America First NJF") == .orderedSame { return true }
        let host = (url.host() ?? "").lowercased()
        return host == "rumble.com" || host.hasSuffix(".rumble.com")
            ? url.path.lowercased().contains("nickjfuentes") : false
    }

    /// Builds a shortcut from what someone typed in Settings. Accepts "example.com" or a full
    /// http(s) URL; returns nil for anything else. An empty title falls back to the host.
    static func make(title: String, address: String) -> StartShortcut? {
        let raw = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !raw.contains(" ") else { return nil }
        let withScheme = raw.contains("://") ? raw : "https://\(raw)"
        guard let url = URL(string: withScheme),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host(), !host.isEmpty, host.contains(".") || host == "localhost"
        else { return nil }
        var name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty {
            name = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        return StartShortcut(id: UUID().uuidString, title: name, url: url)
    }

    /// The original built-in ids, before America First, Spotify, and Grok.
    private static let legacyIDs: Set<String> = ["x", "youtube", "amazon"]

    /// A saved list that is only the original three tiles, plus an optional America First tile,
    /// adopts the current defaults. Any other custom tile is left as the user arranged it.
    static func replacingLegacyDefaults(_ saved: [StartShortcut]) -> [StartShortcut] {
        let stock = saved.allSatisfy { legacyIDs.contains($0.id) || $0.usesAFMark }
        let alreadyCurrent = saved.contains { $0.id == "americafirst" || $0.id == "spotify" || $0.id == "grok" }
        if stock && !saved.isEmpty && !alreadyCurrent { return defaults }
        return saved
    }
}

/// User-facing browser settings, persisted in UserDefaults.
@MainActor
final class BrowserSettings: ObservableObject {
    private let defaults: UserDefaults

    @Published var restoreTabsOnLaunch: Bool { didSet { defaults.set(restoreTabsOnLaunch, forKey: Keys.restore) } }
    /// Offer to save a login after you sign in somewhere.
    @Published var offerToSavePasswords: Bool { didSet { defaults.set(offerToSavePasswords, forKey: Keys.offerSave) } }
    /// Show saved logins when you click a username or password field.
    @Published var suggestSavedLogins: Bool { didSet { defaults.set(suggestSavedLogins, forKey: Keys.suggest) } }
    /// Ask for Touch ID or the Mac password before filling a saved login.
    @Published var requireAuthToFill: Bool { didSet { defaults.set(requireAuthToFill, forKey: Keys.requireAuth) } }
    /// Strip and block ads on YouTube. Other sites are unchanged.
    @Published var blockYouTubeAds: Bool { didSet { defaults.set(blockYouTubeAds, forKey: Keys.blockYouTubeAds) } }
    /// Strip and block ads on Prime Video. The rest of Amazon is unchanged.
    @Published var blockPrimeVideoAds: Bool { didSet { defaults.set(blockPrimeVideoAds, forKey: Keys.blockPrimeVideoAds) } }
    /// Block a built-in list of third-party tracker hosts. The list is in the app.
    @Published var blockTrackers: Bool { didSet { defaults.set(blockTrackers, forKey: Keys.blockTrackers) } }
    /// When set, every assistant tool fails until the person resumes.
    @Published var assistantPaused: Bool { didSet { defaults.set(assistantPaused, forKey: Keys.assistantPaused) } }
    /// Sites an assistant may read or change without asking again.
    @Published var agentAllowedHosts: [String] {
        didSet { defaults.set(agentAllowedHosts, forKey: Keys.allowedHosts) }
    }

    /// Light, dark, or follow macOS.
    @Published var appearance: AppAppearance { didSet { defaults.set(appearance.rawValue, forKey: Keys.appearance) } }
    /// Show the "Ask Grok" prompt on the new-tab page.
    @Published var showGrokPrompt: Bool { didSet { defaults.set(showGrokPrompt, forKey: Keys.showGrok) } }
    /// Collapsible assistant column.
    @Published var grokPanelOpen: Bool { didSet { defaults.set(grokPanelOpen, forKey: Keys.grokPanel) } }
    /// `grok`, `claude`, or empty when the column has not connected a CLI.
    @Published var assistantBackend: String { didSet { defaults.set(assistantBackend, forKey: Keys.assistantBackend) } }
    /// CLI session resumed by the next send. Empty starts a new conversation.
    @Published var assistantSessionID: String { didSet { defaults.set(assistantSessionID, forKey: Keys.assistantSession) } }
    /// Hidden note prepended to the first message of a chat. Empty sends nothing extra.
    @Published var assistantPreamble: String { didSet { defaults.set(assistantPreamble, forKey: Keys.assistantPreamble) } }
    /// Link tiles on the new-tab page, in display order.
    @Published var startShortcuts: [StartShortcut] {
        didSet { defaults.set(try? JSONEncoder().encode(startShortcuts), forKey: Keys.shortcuts) }
    }

    /// Whether the save/fill page script is needed at all.
    var passwordManagerActive: Bool { offerToSavePasswords || suggestSavedLogins }

    enum Keys {
        static let restore = "settings.restoreTabsOnLaunch"
        static let offerSave = "settings.passwords.offerToSave"
        static let suggest = "settings.passwords.suggest"
        static let requireAuth = "settings.passwords.requireAuthToFill"
        static let appearance = "settings.appearance"
        static let showGrok = "settings.newTab.showGrokPrompt"
        static let grokPanel = "settings.grokPanelOpen"
        static let assistantBackend = "settings.assistant.backend"
        static let assistantSession = "settings.assistant.session"
        static let assistantPreamble = "settings.assistant.preamble"
        static let shortcuts = "settings.newTab.shortcuts"
        static let shortcutsRevision = "settings.newTab.shortcutsRevision"
        static let blockYouTubeAds = "settings.youtube.blockAds"
        static let blockPrimeVideoAds = "settings.primevideo.blockAds"
        static let blockTrackers = "settings.trackers.block"
        static let assistantPaused = "settings.agent.paused"
        static let allowedHosts = "settings.agent.allowedHosts"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func bool(_ key: String, _ fallback: Bool) -> Bool { defaults.object(forKey: key) as? Bool ?? fallback }
        restoreTabsOnLaunch = bool(Keys.restore, true)
        offerToSavePasswords = bool(Keys.offerSave, true)
        suggestSavedLogins = bool(Keys.suggest, true)
        requireAuthToFill = bool(Keys.requireAuth, false)
        appearance = defaults.string(forKey: Keys.appearance).flatMap(AppAppearance.init(rawValue:)) ?? .dark
        showGrokPrompt = bool(Keys.showGrok, true)
        grokPanelOpen = bool(Keys.grokPanel, false)
        assistantBackend = defaults.string(forKey: Keys.assistantBackend) ?? ""
        assistantSessionID = defaults.string(forKey: Keys.assistantSession) ?? ""
        if defaults.object(forKey: Keys.assistantPreamble) != nil {
            assistantPreamble = defaults.string(forKey: Keys.assistantPreamble) ?? ""
        } else {
            assistantPreamble = AssistantPreamble.defaultText
        }
        blockYouTubeAds = bool(Keys.blockYouTubeAds, true)
        blockPrimeVideoAds = bool(Keys.blockPrimeVideoAds, true)
        blockTrackers = bool(Keys.blockTrackers, true)
        assistantPaused = bool(Keys.assistantPaused, false)
        agentAllowedHosts = defaults.stringArray(forKey: Keys.allowedHosts) ?? []
        let decoded = defaults.data(forKey: Keys.shortcuts)
            .flatMap { try? JSONDecoder().decode([StartShortcut].self, from: $0) }
        if defaults.integer(forKey: Keys.shortcutsRevision) < StartShortcut.defaultsRevision {
            startShortcuts = decoded.map(StartShortcut.replacingLegacyDefaults) ?? StartShortcut.defaults
            defaults.set(StartShortcut.defaultsRevision, forKey: Keys.shortcutsRevision)
        } else {
            startShortcuts = decoded ?? StartShortcut.defaults
        }
    }

    // MARK: New-tab shortcuts

    @discardableResult
    func addShortcut(title: String, address: String) -> Bool {
        guard startShortcuts.count < StartShortcut.maxCount,
              let s = StartShortcut.make(title: title, address: address) else { return false }
        startShortcuts.append(s)
        return true
    }

    func removeShortcut(id: String) { startShortcuts.removeAll { $0.id == id } }

    func moveShortcut(id: String, by offset: Int) {
        guard let i = startShortcuts.firstIndex(where: { $0.id == id }) else { return }
        let j = i + offset
        guard startShortcuts.indices.contains(j) else { return }
        startShortcuts.swapAt(i, j)
    }

    func restoreDefaultShortcuts() { startShortcuts = StartShortcut.defaults }

    func allowAgent(host: String) {
        let key = host.lowercased()
        guard !key.isEmpty, !agentAllowedHosts.contains(key) else { return }
        agentAllowedHosts.append(key)
    }

    func revokeAgent(host: String) {
        agentAllowedHosts.removeAll { $0.caseInsensitiveCompare(host) == .orderedSame }
    }
}

/// The answer to a connector confirmation.
enum AgentAnswer: Equatable {
    case once
    case always
    case deny
}
