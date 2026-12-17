import Foundation
import Combine
import AppKit

/// Light/dark look for Groyp Surfer's own chrome (web pages pick their own colors).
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

/// How strictly the downloaded filter lists block (Settings ▸ General ▸ Ads and trackers).
/// Which lists are on is a separate choice (`enabledFilterLists`).
enum AdBlockLevel: String, CaseIterable, Identifiable {
    /// Third-party ad and tracker loads, like Brave's Standard. A list's first-party-only rules
    /// are left out; `$document` rules (scam and malware sites) still stop the page.
    case standard
    /// First-party loads too, as the lists write them. Can break some sites.
    case aggressive
    var id: String { rawValue }
    var label: String {
        switch self {
        case .standard: "Standard"
        case .aggressive: "Aggressive"
        }
    }
}

/// A link tile on the new-tab page.
struct StartShortcut: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var url: URL

    /// The new-tab page starts empty. You add your own tiles in Settings ▸ New Tab.
    static let defaults: [StartShortcut] = []

    /// Bump when `defaults` changes. Revision 3 removed the built-in tiles.
    static let defaultsRevision = 3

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

    /// Compares addresses the way a person would: scheme and host ignore case, a bare "/" path is no path.
    static func matchKey(_ url: URL) -> String {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        c.scheme = c.scheme?.lowercased()
        c.host = c.host?.lowercased()
        if c.path == "/" { c.path = "" }
        c.fragment = nil
        return c.string ?? url.absoluteString
    }

    /// Ids of the tiles Groyp Surfer used to add by itself. Tiles you added have UUID ids.
    static let retiredBuiltInIDs: Set<String> = ["x", "youtube", "americafirst", "spotify", "grok", "amazon"]

    /// Drops the old built-in tiles from a saved list and keeps every tile you added, in order.
    static func removingRetiredDefaults(_ saved: [StartShortcut]) -> [StartShortcut] {
        saved.filter { !retiredBuiltInIDs.contains($0.id) }
    }
}

/// User-facing browser settings, persisted in UserDefaults.
@MainActor
final class BrowserSettings: ObservableObject {
    /// This profile's own settings (search engine, new tab, blocking, bookmarks bar, chats).
    private let defaults: UserDefaults
    /// App-wide settings shared by every profile: appearance, restore, and the assistant setup.
    private let shared: UserDefaults
    private let secrets: AssistantSecretStore

    @Published var restoreTabsOnLaunch: Bool { didSet { shared.set(restoreTabsOnLaunch, forKey: Keys.restore); sync(\.restoreTabsOnLaunch) } }
    /// Strip and block ads on YouTube. Other sites are unchanged.
    @Published var blockYouTubeAds: Bool { didSet { defaults.set(blockYouTubeAds, forKey: Keys.blockYouTubeAds) } }
    /// Strip and block ads on Prime Video. The rest of Amazon is unchanged.
    @Published var blockPrimeVideoAds: Bool { didSet { defaults.set(blockPrimeVideoAds, forKey: Keys.blockPrimeVideoAds) } }
    /// Strip and block video and page ads on Rumble, and Rumble's ad server everywhere.
    @Published var blockRumbleAds: Bool { didSet { defaults.set(blockRumbleAds, forKey: Keys.blockRumbleAds) } }
    /// Block a built-in list of third-party tracker hosts. The list is in the app.
    @Published var blockTrackers: Bool { didSet { defaults.set(blockTrackers, forKey: Keys.blockTrackers) } }
    /// Sites where ads and trackers are not blocked (Chrome-style per-site exception), as hosts
    /// without `www.`; subdomains count. Per profile.
    @Published private(set) var adBlockExceptions: [String] {
        didSet { defaults.set(adBlockExceptions, forKey: Keys.adBlockExceptions) }
    }

    /// Allows ads on `site` (a host or address). Returns the saved key, or nil when it isn't a site.
    @discardableResult
    func allowAds(on site: String) -> String? {
        let raw = site.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = raw.contains("://") ? URL(string: raw) : URL(string: "https://" + raw)
        guard let key = WebAdBlock.exceptionKey(for: url), key.contains(".") || key == "localhost" else { return nil }
        if !adBlockExceptions.contains(key) { adBlockExceptions = (adBlockExceptions + [key]).sorted() }
        return key
    }

    func blockAds(on site: String) {
        adBlockExceptions.removeAll { $0 == site }
    }

    // MARK: Shields (filter lists, social, link cleaning, dangerous sites). Per profile.

    /// How hard the downloaded filter lists block. Standard: third-party loads only.
    /// Aggressive: first-party loads too. Only applies while `blockTrackers` is on.
    @Published var adBlockLevel: AdBlockLevel { didSet { defaults.set(adBlockLevel.rawValue, forKey: Keys.adBlockLevel) } }
    /// The filter list ids turned on (`FilterListCatalog`). Nil until the person changes one:
    /// then the catalog's defaults apply.
    @Published var enabledFilterLists: [String]? {
        didSet { defaults.set(enabledFilterLists, forKey: Keys.enabledFilterLists) }
    }
    /// Hide page elements the filter lists name (`##` rules), as well as blocking requests.
    @Published var cosmeticFiltering: Bool { didSet { defaults.set(cosmeticFiltering, forKey: Keys.cosmeticFiltering) } }
    /// Block that service's embedded sign-in buttons, like boxes and widgets on other sites.
    @Published var blockSocialGoogle: Bool { didSet { defaults.set(blockSocialGoogle, forKey: Keys.blockSocialGoogle) } }
    @Published var blockSocialFacebook: Bool { didSet { defaults.set(blockSocialFacebook, forKey: Keys.blockSocialFacebook) } }
    @Published var blockSocialTwitter: Bool { didSet { defaults.set(blockSocialTwitter, forKey: Keys.blockSocialTwitter) } }
    @Published var blockSocialLinkedIn: Bool { didSet { defaults.set(blockSocialLinkedIn, forKey: Keys.blockSocialLinkedIn) } }
    /// Remove known tracking parameters from addresses opened from another site or typed.
    @Published var stripTrackingParams: Bool { didSet { defaults.set(stripTrackingParams, forKey: Keys.stripTrackingParams) } }
    /// Skip known tracking redirectors (google.com/url, l.facebook.com, …) and go straight to the destination.
    @Published var debounceRedirects: Bool { didSet { defaults.set(debounceRedirects, forKey: Keys.debounceRedirects) } }
    /// Open the publisher's page instead of its Google AMP copy.
    @Published var deAmp: Bool { didSet { defaults.set(deAmp, forKey: Keys.deAmp) } }
    /// Stop before opening a page on a public phishing or malware list.
    @Published var blockDangerousSites: Bool { didSet { defaults.set(blockDangerousSites, forKey: Keys.blockDangerousSites) } }
    /// The bookmarks bar under the toolbar (⇧⌘B).
    @Published var showBookmarksBar: Bool { didSet { defaults.set(showBookmarksBar, forKey: Keys.showBookmarksBar) } }
    /// Sites an assistant may read, or read and change, without asking again. One set per
    /// persisted profile (`personal`, `work`); Private windows never store a grant.
    @Published private(set) var agentGrants: [String: AgentGrants] {
        didSet {
            if let data = try? JSONEncoder().encode(agentGrants) { shared.set(data, forKey: Keys.agentGrants) }
            sync(\.agentGrants)
        }
    }

    /// Commands the assistant may run in Computer mode without asking, by `AssistantCommand.allowKey`
    /// ("ollama pull", "git status"). App-wide: commands act on the Mac, not on a profile's sites.
    @Published private(set) var allowedCommands: [String] {
        didSet {
            shared.set(allowedCommands, forKey: Keys.allowedCommands)
            sync(\.allowedCommands)
        }
    }

    /// Sites the assistant may never read or act on, whatever else is allowed (Settings → Assistant).
    /// App-wide: a bank or mail site is off limits in every profile.
    @Published private(set) var assistantBlockedSites: [String] {
        didSet {
            shared.set(assistantBlockedSites, forKey: Keys.assistantBlockedSites)
            sync(\.assistantBlockedSites)
        }
    }

    /// Adds a site to the blocked list. Takes "chase.com", "www.chase.com" or a full address.
    @discardableResult
    func blockAssistant(site raw: String) -> String? {
        guard let site = AgentPermission.siteKey(raw), !assistantBlockedSites.contains(site) else { return nil }
        assistantBlockedSites = (assistantBlockedSites + [site]).sorted()
        return site
    }

    func unblockAssistant(site: String) {
        assistantBlockedSites.removeAll { $0 == site }
    }

    /// Check what the assistant reads for hidden or instruction-like text aimed at it, and pause the
    /// turn to ask (Settings → Assistant access). App-wide, on by default.
    @Published var assistantInjectionGuard: Bool {
        didSet { shared.set(assistantInjectionGuard, forKey: Keys.assistantInjectionGuard); sync(\.assistantInjectionGuard) }
    }

    /// Auto mode: in Computer mode the assistant acts without approval popups (page actions,
    /// commands, new files). The injection pause still stops it, and after a flagged page every
    /// action asks again. App-wide, off by default (Settings → Assistant access).
    @Published var assistantComputerAuto: Bool {
        didSet { shared.set(assistantComputerAuto, forKey: Keys.assistantComputerAuto); sync(\.assistantComputerAuto) }
    }

    /// Tab watches (TabWatch.swift) ask the local model whether the condition is met, even when the
    /// chat uses a cloud model. On by default: a watch can call the model every few minutes for hours.
    @Published var watchUsesLocal: Bool {
        didSet { shared.set(watchUsesLocal, forKey: Keys.watchUsesLocal); sync(\.watchUsesLocal) }
    }
    /// Minutes between checks for a new watch when the request names no interval.
    @Published var watchMinutes: Double {
        didSet { shared.set(watchMinutes, forKey: Keys.watchMinutes); sync(\.watchMinutes) }
    }
    /// When a watch's condition comes true, switch to its tab and bring Groyp Surfer forward, not only notify.
    @Published var watchOpensTab: Bool {
        didSet { shared.set(watchOpensTab, forKey: Keys.watchOpensTab); sync(\.watchOpensTab) }
    }

    /// In auto mode, commands with a risk flag (deleting files, sudo, curl | sh…) still ask. On by default.
    @Published var assistantAutoAsksRisky: Bool {
        didSet { shared.set(assistantAutoAsksRisky, forKey: Keys.assistantAutoAsksRisky); sync(\.assistantAutoAsksRisky) }
    }

    /// Sites whose injection warnings the person chose to always ignore. App-wide.
    @Published private(set) var assistantInjectionIgnoredSites: [String] {
        didSet {
            shared.set(assistantInjectionIgnoredSites, forKey: Keys.assistantInjectionIgnoredSites)
            sync(\.assistantInjectionIgnoredSites)
        }
    }

    func ignoreInjectionWarnings(site: String) {
        let key = site.lowercased()
        guard !key.isEmpty, !assistantInjectionIgnoredSites.contains(key) else { return }
        assistantInjectionIgnoredSites = (assistantInjectionIgnoredSites + [key]).sorted()
    }

    func unignoreInjectionWarnings(site: String) {
        assistantInjectionIgnoredSites.removeAll { $0 == site }
    }

    /// Every site with a grant in any profile, for the Settings list.
    var agentAllowedHosts: [String] {
        agentGrants.values.reduce(into: Set<String>()) { $0.formUnion($1.hosts) }.sorted()
    }

    /// Minutes a background tab stays loaded before it sleeps. 0 keeps every tab loaded.
    @Published var sleepTabsAfterMinutes: Int { didSet { shared.set(sleepTabsAfterMinutes, forKey: Keys.sleepTabsAfter); sync(\.sleepTabsAfterMinutes) } }
    /// Sites whose tabs never sleep (host keys, `www.` dropped).
    @Published var keepAwakeSites: [String] { didSet { shared.set(keepAwakeSites, forKey: Keys.keepAwakeSites); sync(\.keepAwakeSites) } }
    /// Warn when one tab is using a lot of memory.
    @Published var memoryWarnings: Bool { didSet { shared.set(memoryWarnings, forKey: Keys.memoryWarnings); sync(\.memoryWarnings) } }
    /// Chrome's discard ring: a sleeping tab's icon gets a dashed ring.
    @Published var sleepingTabRing: Bool { didSet { shared.set(sleepingTabRing, forKey: Keys.sleepingTabRing); sync(\.sleepingTabRing) } }
    static let sleepChoices = [0, 15, 30, 60, 120, 240]
    /// Reader text size in points.
    @Published var readerFontSize: Int { didSet { defaults.set(readerFontSize, forKey: Keys.readerFontSize) } }

    /// Address-bar keywords such as `yt cats`. Per profile.
    @Published var siteSearches: [SiteSearch] {
        didSet { defaults.set(try? JSONEncoder().encode(siteSearches), forKey: Keys.siteSearches) }
    }

    /// Send Global Privacy Control (`navigator.globalPrivacyControl` and `Sec-GPC: 1`). Per profile.
    @Published var sendGlobalPrivacyControl: Bool { didSet { defaults.set(sendGlobalPrivacyControl, forKey: Keys.gpc) } }
    /// Off, Standard (WebKit's Advanced Fingerprinting Protection and system fonts only) or Strict
    /// (Standard plus blank canvas, WebGL and audio readback; see `Fingerprinting`). Per profile.
    /// A site can have its own level (`SitePolicy.fingerprinting`).
    @Published var fingerprintingLevel: FingerprintingLevel {
        didSet {
            defaults.set(fingerprintingLevel.rawValue, forKey: Keys.fingerprintingLevel)
            // Older builds read the on/off switch: keep it in step.
            defaults.set(fingerprintingLevel != .off, forKey: Keys.fingerprinting)
        }
    }
    /// The old on/off switch: on is Standard (or Strict when that is chosen), off is Off.
    var protectFingerprinting: Bool {
        get { fingerprintingLevel != .off }
        set { if newValue != protectFingerprinting { fingerprintingLevel = newValue ? .standard : .off } }
    }
    /// Block page scripts on every site, except sites allowed one by one (`SitePolicy.javascript`). Per profile.
    @Published var blockScripts: Bool { didSet { defaults.set(blockScripts, forKey: Keys.blockScripts) } }
    /// Forget a site when you close it: once no tab shows it, its cookies and website data are
    /// cleared from this profile, and again when the app quits. A site can choose for itself
    /// (`SitePolicy.forget`). Per profile, off by default.
    @Published var forgetSitesOnClose: Bool { didSet { defaults.set(forgetSitesOnClose, forKey: Keys.forgetSitesOnClose) } }
    /// Sites waiting to be forgotten (their last tab closed, or the app quit before they were).
    /// Cleared on the next launch if the app quit first. Per profile.
    @Published var forgetPending: [String] { didSet { defaults.set(forgetPending, forKey: Keys.forgetPending) } }
    /// Chrome's "Always Show Full URLs": the idle address field shows the whole address, not just
    /// the host. Per profile, off by default (the address field's right-click menu).
    @Published var showFullURLs: Bool { didSet { defaults.set(showFullURLs, forKey: Keys.showFullURLs) } }
    /// The Shields button right of the address field. Per profile.
    @Published var showShieldsButton: Bool { didSet { defaults.set(showShieldsButton, forKey: Keys.showShieldsButton) } }
    /// The number of ads and trackers blocked on the page, on the Shields button. Per profile.
    @Published var shieldsShowCount: Bool { didSet { defaults.set(shieldsShowCount, forKey: Keys.shieldsShowCount) } }
    /// Refuse every cookie in this profile, first-party included (Chrome's "Block all cookies"). Per profile.
    @Published var blockAllCookies: Bool { didSet { defaults.set(blockAllCookies, forKey: Keys.blockAllCookies) } }
    /// What is erased from this profile when the app quits (Chrome's "Clear when quitting"). Per profile.
    @Published var clearOnQuit: Set<ClearOnQuit> {
        didSet { defaults.set(clearOnQuit.map(\.rawValue).sorted(), forKey: Keys.clearOnQuit) }
    }
    /// Ask where to save each download. Off saves straight to the Downloads folder. Per profile.
    @Published var askWhereToSaveDownloads: Bool {
        didSet { defaults.set(askWhereToSaveDownloads, forKey: Keys.askWhereToSaveDownloads) }
    }
    /// WebKit's Intelligent Tracking Prevention, which also blocks third-party cookies. Per profile.
    @Published var preventCrossSiteTracking: Bool { didSet { defaults.set(preventCrossSiteTracking, forKey: Keys.crossSiteTracking) } }
    /// Sites may start video or audio with sound only after a click, unless allowed per site. Per profile.
    @Published var blockAutoplaySound: Bool { didSet { defaults.set(blockAutoplaySound, forKey: Keys.blockAutoplaySound) } }
    /// A video playing with sound floats on its own when you leave its tab or switch apps, as in Chrome.
    @Published var autoPictureInPicture: Bool { didSet { defaults.set(autoPictureInPicture, forKey: Keys.autoPictureInPicture) } }
    /// When a live stream's video floats, its chat pops out into a floating window too.
    @Published var popOutLiveChat: Bool { didSet { defaults.set(popOutLiveChat, forKey: Keys.popOutLiveChat) } }
    /// Settings ▸ Advanced security measures. Every switch is off by default. Per profile.
    @Published var security: SecurityMeasures {
        didSet { defaults.set(try? JSONEncoder().encode(security), forKey: Keys.security) }
    }

    /// Saved addresses for form autofill. Per profile.
    @Published var autofillAddresses: [AutofillAddress] {
        didSet { defaults.set(try? JSONEncoder().encode(autofillAddresses), forKey: Keys.autofillAddresses) }
    }
    /// Offer to save a password after a sign-in. Per profile. The logins themselves are in an encrypted file (`EncryptedPasswordBackend`).
    @Published var offerToSavePasswords: Bool { didSet { defaults.set(offerToSavePasswords, forKey: Keys.offerToSavePasswords) } }
    /// Origins where the person chose "Never for this site" (`https://example.com`). Per profile.
    @Published private(set) var passwordNeverSave: [String] {
        didSet { defaults.set(passwordNeverSave, forKey: Keys.passwordNeverSave) }
    }

    func neverSavePasswords(on origin: LoginOrigin) {
        let key = origin.description
        if !passwordNeverSave.contains(key) { passwordNeverSave = (passwordNeverSave + [key]).sorted() }
    }

    func allowSavingPasswords(on origin: String) {
        passwordNeverSave.removeAll { $0 == origin }
    }

    /// Engine for address-bar searches and “Search the Web for…”. Stored only when the person picks
    /// one (didSet does not run in init), so a profile that never picked follows `SearchEngine.default`.
    @Published var searchEngine: SearchEngine { didSet { defaults.set(searchEngine.rawValue, forKey: Keys.searchEngine) } }
    /// Light, dark, or follow macOS. Per profile: each window follows its own profile's choice.
    @Published var appearance: AppAppearance { didSet { defaults.set(appearance.rawValue, forKey: Keys.appearance) } }
    /// This profile's chrome theme. Its saved-theme library is app-wide (`shared`).
    lazy var theme = ThemeManager(defaults: defaults, library: shared)
    /// Show the assistant prompt on the new-tab page.
    @Published var showAssistantPrompt: Bool { didSet { defaults.set(showAssistantPrompt, forKey: Keys.showGrok) } }
    /// Draw each shortcut card over its site's own share image or icon (fetched from that site, cached on disk).
    @Published var showSiteArt: Bool { didSet { defaults.set(showSiteArt, forKey: Keys.showSiteArt) } }
    /// Tabs across the top, or listed down a rail on the left. Per profile.
    @Published var tabPlacement: TabPlacement { didSet { defaults.set(tabPlacement.rawValue, forKey: Keys.tabPlacement) } }
    /// Whether the side rail is collapsed to favicons. Per profile.
    @Published var tabRailCollapsed: Bool { didSet { defaults.set(tabRailCollapsed, forKey: Keys.tabRailCollapsed) } }
    /// New-tab sections. Any of them can be hidden; what's left re-centers.
    @Published var showStartSearch: Bool { didSet { defaults.set(showStartSearch, forKey: Keys.showStartSearch) } }
    @Published var showStartShortcuts: Bool { didSet { defaults.set(showStartShortcuts, forKey: Keys.showStartShortcuts) } }
    @Published var showStartRecents: Bool { didSet { defaults.set(showStartRecents, forKey: Keys.showStartRecents) } }
    @Published var showStartClock: Bool { didSet { defaults.set(showStartClock, forKey: Keys.showStartClock) } }
    @Published var shortcutSize: ShortcutSize { didSet { defaults.set(shortcutSize.rawValue, forKey: Keys.shortcutSize) } }
    /// Whether this profile has answered (or skipped) the first-run questions.
    @Published var finishedFirstRun: Bool { didSet { defaults.set(finishedFirstRun, forKey: Keys.finishedFirstRun) } }
    /// Whether the assistant column was open in the window used last. Only the first window of a
    /// launch starts from it. Each window then opens and closes its own column (`TabStore`).
    var assistantPanelOpenAtLaunch: Bool {
        get { shared.bool(forKey: Keys.panelOpen) }
        set { shared.set(newValue, forKey: Keys.panelOpen) }
    }
    /// Width of the assistant card, set by dragging its left edge. Clamped to `assistantPanelWidths`.
    @Published var assistantPanelWidth: Double {
        didSet { shared.set(assistantPanelWidth, forKey: Keys.assistantPanelWidth); sync(\.assistantPanelWidth) }
    }
    static let assistantPanelWidths: ClosedRange<Double> = 320...560
    static let defaultAssistantPanelWidth: Double = 400
    /// `grok`, `claude`, `codex`, `cursor`, `local`, or empty when the column has not connected.
    @Published var assistantBackend: String { didSet { shared.set(assistantBackend, forKey: Keys.assistantBackend); sync(\.assistantBackend) } }
    /// Grok Build model id. One of `GrokLaunch.models`.
    @Published var assistantGrokModel: String { didSet { shared.set(assistantGrokModel, forKey: Keys.assistantGrokModel); sync(\.assistantGrokModel) } }
    /// Grok Build reasoning effort. Empty leaves the model's own default. One of `GrokLaunch.efforts`.
    @Published var assistantGrokEffort: String { didSet { shared.set(assistantGrokEffort, forKey: Keys.assistantGrokEffort); sync(\.assistantGrokEffort) } }
    /// Claude Code model alias. One of `ClaudeLaunch.models`; `default` omits the flag.
    @Published var assistantClaudeModel: String { didSet { shared.set(assistantClaudeModel, forKey: Keys.assistantClaudeModel); sync(\.assistantClaudeModel) } }
    /// Claude Code effort. Empty leaves Claude Code's own default. One of `ClaudeLaunch.efforts`.
    @Published var assistantClaudeEffort: String { didSet { shared.set(assistantClaudeEffort, forKey: Keys.assistantClaudeEffort); sync(\.assistantClaudeEffort) } }
    /// Codex model id from its model cache; `default` omits the flag.
    @Published var assistantCodexModel: String { didSet { shared.set(assistantCodexModel, forKey: Keys.assistantCodexModel); sync(\.assistantCodexModel) } }
    /// Codex reasoning effort. Empty leaves the model's own default. One of `CodexLaunch.allEfforts`.
    @Published var assistantCodexEffort: String { didSet { shared.set(assistantCodexEffort, forKey: Keys.assistantCodexEffort); sync(\.assistantCodexEffort) } }
    /// Cursor CLI model id from `cursor-agent models`; `default` omits the flag.
    @Published var assistantCursorModel: String { didSet { shared.set(assistantCursorModel, forKey: Keys.assistantCursorModel); sync(\.assistantCursorModel) } }
    /// OpenAI-compatible base URL on this Mac. The bridge refuses any other host.
    @Published var assistantLocalURL: String { didSet { shared.set(assistantLocalURL, forKey: Keys.assistantLocalURL); sync(\.assistantLocalURL) } }
    /// Unload the local model from memory as soon as a reply finishes, instead of Ollama's 5 minutes.
    @Published var assistantLocalUnload: Bool { didSet { shared.set(assistantLocalUnload, forKey: Keys.assistantLocalUnload); sync(\.assistantLocalUnload) } }
    /// Thinking for the local model: "none" (off) or a `reasoning_effort` level. See `LocalLaunch`.
    @Published var assistantLocalEffort: String { didSet { shared.set(assistantLocalEffort, forKey: Keys.assistantLocalEffort); sync(\.assistantLocalEffort) } }
    /// Model id sent to the local server.
    @Published var assistantLocalModel: String { didSet { shared.set(assistantLocalModel, forKey: Keys.assistantLocalModel); sync(\.assistantLocalModel) } }
    /// Optional bearer token for the local server. Sent only to that loopback address.
    /// Kept encrypted (`EncryptedAssistantSecrets`); defaults only records whether one is saved.
    /// Read the first time it is used, so opening the key never happens at launch.
    var assistantLocalKey: String {
        get {
            if let localKeyCache { return localKeyCache }
            let value = shared.bool(forKey: Keys.assistantLocalKeySaved) ? (secrets.read() ?? "") : ""
            localKeyCache = value
            return value
        }
        set {
            guard newValue != assistantLocalKey else { return }
            objectWillChange.send()
            localKeyCache = newValue
            secrets.write(newValue)
            shared.set(!newValue.isEmpty, forKey: Keys.assistantLocalKeySaved)
            sync(\.assistantLocalKey)
        }
    }
    /// `assistantLocalKey` once read or set.
    private var localKeyCache: String?
    static let defaultLocalEndpoint = "http://127.0.0.1:11434/v1"
    /// Hidden note prepended to the first message of a chat. Empty sends nothing extra.
    @Published var assistantPreamble: String { didSet { shared.set(assistantPreamble, forKey: Keys.assistantPreamble); sync(\.assistantPreamble) } }
    /// Link tiles on the new-tab page, in display order.
    @Published var startShortcuts: [StartShortcut] {
        didSet { defaults.set(try? JSONEncoder().encode(startShortcuts), forKey: Keys.shortcuts) }
    }
    /// Recent assistant chats, newest first. Opening one is explicit. Launching the app does not resume.
    @Published var assistantChats: [AssistantChat] {
        didSet { defaults.set(try? JSONEncoder().encode(assistantChats), forKey: Keys.assistantChats) }
    }

    /// Whether a settings store already holds anything this app wrote (a returning profile).
    static func hasSavedSettings(_ defaults: UserDefaults) -> Bool {
        defaults.dictionaryRepresentation().keys.contains { $0.hasPrefix("settings.") || $0.hasPrefix("theme.") }
    }

    enum Keys {
        static let restore = "settings.restoreTabsOnLaunch"
        static let appearance = "settings.appearance"
        static let searchEngine = "settings.searchEngine"
        static let showGrok = "settings.newTab.showGrokPrompt"  // stored key kept from before the rename
        static let showSiteArt = "settings.newTab.showSiteArt"
        static let tabPlacement = "settings.tabs.placement"
        static let tabRailCollapsed = "settings.tabs.railCollapsed"
        static let showStartSearch = "settings.newTab.showSearch"
        static let showStartShortcuts = "settings.newTab.showShortcuts"
        static let showStartRecents = "settings.newTab.showRecents"
        static let showStartClock = "settings.newTab.showClock"
        static let shortcutSize = "settings.newTab.shortcutSize"
        static let finishedFirstRun = "settings.firstRun.finished"
        static let panelOpen = "settings.grokPanelOpen"  // stored key kept from before the rename
        static let assistantPanelWidth = "settings.assistant.panelWidth"
        static let assistantBackend = "settings.assistant.backend"
        static let assistantGrokModel = "settings.assistant.grokModel"
        static let assistantGrokEffort = "settings.assistant.grokEffort"
        static let assistantClaudeModel = "settings.assistant.claudeModel"
        static let assistantClaudeEffort = "settings.assistant.claudeEffort"
        static let assistantCodexModel = "settings.assistant.codexModel"
        static let assistantCodexEffort = "settings.assistant.codexEffort"
        static let assistantCursorModel = "settings.assistant.cursorModel"
        static let assistantLocalURL = "settings.assistant.localURL"
        static let assistantLocalModel = "settings.assistant.localModel"
        static let assistantLocalUnload = "settings.assistant.localUnload"
        static let assistantLocalEffort = "settings.assistant.localEffort"
        /// Old plaintext location of the local key. Read once, moved to the encrypted secrets, deleted.
        static let assistantLocalKey = "settings.assistant.localKey"
        static let assistantLocalKeySaved = "settings.assistant.localKeySaved"
        static let assistantPreamble = "settings.assistant.preamble"
        static let assistantChats = "settings.assistant.chats"
        static let shortcuts = "settings.newTab.shortcuts"
        static let shortcutsRevision = "settings.newTab.shortcutsRevision"
        static let blockYouTubeAds = "settings.youtube.blockAds"
        static let blockPrimeVideoAds = "settings.primevideo.blockAds"
        static let blockRumbleAds = "settings.rumble.blockAds"
        static let blockTrackers = "settings.trackers.block"
        static let adBlockExceptions = "settings.trackers.exceptions"
        static let adBlockLevel = "settings.shields.level"
        static let enabledFilterLists = "settings.shields.filterLists"
        static let cosmeticFiltering = "settings.shields.cosmetic"
        static let blockSocialGoogle = "settings.shields.social.google"
        static let blockSocialFacebook = "settings.shields.social.facebook"
        static let blockSocialTwitter = "settings.shields.social.twitter"
        static let blockSocialLinkedIn = "settings.shields.social.linkedin"
        static let stripTrackingParams = "settings.privacy.stripTrackingParams"
        static let debounceRedirects = "settings.privacy.debounceRedirects"
        static let deAmp = "settings.privacy.deAmp"
        static let blockDangerousSites = "settings.security.blockDangerousSites"
        static let showBookmarksBar = "settings.bookmarks.showBar"
        static let siteSearches = "settings.search.siteSearches"
        static let autofillAddresses = "settings.autofill.addresses"
        static let offerToSavePasswords = "settings.passwords.offerToSave"
        static let passwordNeverSave = "settings.passwords.neverSave"
        static let gpc = "settings.privacy.globalPrivacyControl"
        static let crossSiteTracking = "settings.privacy.preventCrossSiteTracking"
        /// The on/off switch of older builds. Read once to seed `fingerprintingLevel`, then kept in step.
        static let fingerprinting = "settings.privacy.fingerprintingProtection"
        static let fingerprintingLevel = "settings.privacy.fingerprintingLevel"
        static let blockScripts = "settings.shields.blockScripts"
        static let forgetSitesOnClose = "settings.privacy.forgetSitesOnClose"
        static let forgetPending = "settings.privacy.forgetPending"
        static let showShieldsButton = "settings.shields.showButton"
        static let showFullURLs = "settings.toolbar.showFullURLs"
        static let shieldsShowCount = "settings.shields.showCount"
        static let blockAllCookies = "settings.privacy.blockAllCookies"
        static let clearOnQuit = "settings.privacy.clearOnQuit"
        static let askWhereToSaveDownloads = "settings.downloads.askWhereToSave"
        static let blockAutoplaySound = "settings.privacy.blockAutoplaySound"
        static let autoPictureInPicture = "settings.media.autoPictureInPicture"
        static let popOutLiveChat = "settings.media.popOutLiveChat"
        static let security = "settings.security.measures"
        static let sleepTabsAfter = "settings.performance.sleepTabsAfterMinutes"
        static let keepAwakeSites = "settings.performance.keepAwakeSites"
        static let memoryWarnings = "settings.performance.memoryWarnings"
        static let sleepingTabRing = "settings.performance.sleepingTabRing"
        static let readerFontSize = "settings.reader.fontSize"
        /// Old single list shared by every profile. Migrated into `agentGrants`.
        static let allowedHosts = "settings.agent.allowedHosts"
        static let agentGrants = "settings.agent.grants"
        static let allowedCommands = "settings.agent.allowedCommands"
        static let assistantBlockedSites = "settings.agent.blockedSites"
        static let assistantInjectionGuard = "settings.agent.injectionGuard"
        static let assistantComputerAuto = "settings.agent.computerAuto"
        static let assistantAutoAsksRisky = "settings.agent.autoAsksRisky"
        static let watchUsesLocal = "settings.watch.usesLocal"
        static let watchMinutes = "settings.watch.minutes"
        static let watchOpensTab = "settings.watch.opensTab"
        static let assistantInjectionIgnoredSites = "settings.agent.injectionIgnoredSites"
    }

    /// `defaults` holds this profile's settings, `shared` the app-wide ones. They are the same
    /// store for Personal (`.standard`) and for a lone settings object in tests.
    init(defaults: UserDefaults = .standard, shared: UserDefaults? = nil, secrets: AssistantSecretStore? = nil) {
        let shared = shared ?? defaults
        self.defaults = defaults
        self.shared = shared
        self.secrets = secrets ?? (shared === UserDefaults.standard && !PasswordStore.isRunningTests
            ? EncryptedAssistantSecrets.shared : EphemeralAssistantSecrets(owner: shared))
        func bool(_ key: String, _ fallback: Bool) -> Bool { defaults.object(forKey: key) as? Bool ?? fallback }
        func sharedBool(_ key: String, _ fallback: Bool) -> Bool { shared.object(forKey: key) as? Bool ?? fallback }
        restoreTabsOnLaunch = sharedBool(Keys.restore, true)
        sendGlobalPrivacyControl = bool(Keys.gpc, true)
        preventCrossSiteTracking = bool(Keys.crossSiteTracking, true)
        if let raw = defaults.string(forKey: Keys.fingerprintingLevel), let level = FingerprintingLevel(rawValue: raw) {
            fingerprintingLevel = level
        } else {
            // Older builds had one switch: on is Standard, off is Off.
            fingerprintingLevel = bool(Keys.fingerprinting, true) ? .standard : .off
        }
        blockScripts = bool(Keys.blockScripts, false)
        forgetSitesOnClose = bool(Keys.forgetSitesOnClose, false)
        forgetPending = defaults.stringArray(forKey: Keys.forgetPending) ?? []
        showShieldsButton = bool(Keys.showShieldsButton, true)
        showFullURLs = bool(Keys.showFullURLs, false)
        shieldsShowCount = bool(Keys.shieldsShowCount, true)
        blockAllCookies = bool(Keys.blockAllCookies, false)
        clearOnQuit = Set((defaults.stringArray(forKey: Keys.clearOnQuit) ?? []).compactMap(ClearOnQuit.init(rawValue:)))
        askWhereToSaveDownloads = bool(Keys.askWhereToSaveDownloads, true)
        blockAutoplaySound = bool(Keys.blockAutoplaySound, false)
        autoPictureInPicture = bool(Keys.autoPictureInPicture, true)
        popOutLiveChat = bool(Keys.popOutLiveChat, true)
        security = defaults.data(forKey: Keys.security)
            .flatMap { try? JSONDecoder().decode(SecurityMeasures.self, from: $0) } ?? SecurityMeasures()
        autofillAddresses = defaults.data(forKey: Keys.autofillAddresses)
            .flatMap { try? JSONDecoder().decode([AutofillAddress].self, from: $0) } ?? []
        offerToSavePasswords = bool(Keys.offerToSavePasswords, true)
        passwordNeverSave = defaults.stringArray(forKey: Keys.passwordNeverSave) ?? []
        siteSearches = defaults.data(forKey: Keys.siteSearches)
            .flatMap { try? JSONDecoder().decode([SiteSearch].self, from: $0) } ?? SiteSearch.defaults
        sleepTabsAfterMinutes = shared.object(forKey: Keys.sleepTabsAfter) as? Int ?? 60
        keepAwakeSites = shared.stringArray(forKey: Keys.keepAwakeSites) ?? []
        memoryWarnings = sharedBool(Keys.memoryWarnings, true)
        sleepingTabRing = sharedBool(Keys.sleepingTabRing, true)
        readerFontSize = min(30, max(14, defaults.object(forKey: Keys.readerFontSize) as? Int ?? 19))
        showBookmarksBar = bool(Keys.showBookmarksBar, true)
        appearance = defaults.string(forKey: Keys.appearance).flatMap(AppAppearance.init(rawValue:)) ?? .dark
        searchEngine = defaults.string(forKey: Keys.searchEngine).flatMap(SearchEngine.init(rawValue:)) ?? .default
        showAssistantPrompt = bool(Keys.showGrok, true)
        showSiteArt = bool(Keys.showSiteArt, true)
        tabPlacement = defaults.string(forKey: Keys.tabPlacement).flatMap(TabPlacement.init(rawValue:)) ?? .top
        tabRailCollapsed = bool(Keys.tabRailCollapsed, false)
        showStartSearch = bool(Keys.showStartSearch, true)
        showStartShortcuts = bool(Keys.showStartShortcuts, true)
        showStartRecents = bool(Keys.showStartRecents, true)
        showStartClock = bool(Keys.showStartClock, false)
        shortcutSize = defaults.string(forKey: Keys.shortcutSize).flatMap(ShortcutSize.init(rawValue:)) ?? .medium
        // A profile that already has settings was set up before the questions existed: don't ask it.
        finishedFirstRun = bool(Keys.finishedFirstRun, Self.hasSavedSettings(defaults))
        let savedWidth = shared.object(forKey: Keys.assistantPanelWidth) as? Double ?? Self.defaultAssistantPanelWidth
        assistantPanelWidth = min(max(savedWidth, Self.assistantPanelWidths.lowerBound), Self.assistantPanelWidths.upperBound)
        assistantBackend = shared.string(forKey: Keys.assistantBackend) ?? ""
        assistantGrokModel = GrokLaunch.model(shared.string(forKey: Keys.assistantGrokModel) ?? "") ?? GrokLaunch.defaultModel
        assistantGrokEffort = GrokLaunch.effort(shared.string(forKey: Keys.assistantGrokEffort) ?? "") ?? ""
        assistantClaudeModel = ClaudeLaunch.model(shared.string(forKey: Keys.assistantClaudeModel) ?? "") ?? ClaudeLaunch.defaultModel
        assistantClaudeEffort = ClaudeLaunch.effort(shared.string(forKey: Keys.assistantClaudeEffort) ?? "") ?? ""
        assistantCodexModel = CodexLaunch.model(shared.string(forKey: Keys.assistantCodexModel) ?? "") ?? CodexLaunch.defaultModel
        assistantCodexEffort = CodexLaunch.effort(shared.string(forKey: Keys.assistantCodexEffort) ?? "") ?? ""
        assistantCursorModel = CursorLaunch.model(shared.string(forKey: Keys.assistantCursorModel) ?? "") ?? CursorLaunch.defaultModel
        assistantLocalURL = shared.string(forKey: Keys.assistantLocalURL) ?? Self.defaultLocalEndpoint
        assistantLocalModel = shared.string(forKey: Keys.assistantLocalModel) ?? ""
        assistantLocalUnload = shared.object(forKey: Keys.assistantLocalUnload) as? Bool ?? true
        assistantLocalEffort = shared.string(forKey: Keys.assistantLocalEffort) ?? LocalLaunch.defaultEffort
        if let legacy = shared.string(forKey: Keys.assistantLocalKey) {
            // Plaintext from older builds: move it into the encrypted secrets.
            localKeyCache = legacy
            self.secrets.write(legacy)
            shared.set(!legacy.isEmpty, forKey: Keys.assistantLocalKeySaved)
            shared.removeObject(forKey: Keys.assistantLocalKey)
        }
        // Older builds saved the CLI session here. Drop it so a relaunch starts a new chat.
        defaults.removeObject(forKey: "settings.assistant.session")
        if shared.object(forKey: Keys.assistantPreamble) != nil {
            let saved = shared.string(forKey: Keys.assistantPreamble) ?? ""
            assistantPreamble = AssistantPreamble.isUneditedDefault(saved) ? AssistantPreamble.defaultText : saved
        } else {
            assistantPreamble = AssistantPreamble.defaultText
        }
        blockYouTubeAds = bool(Keys.blockYouTubeAds, true)
        blockPrimeVideoAds = bool(Keys.blockPrimeVideoAds, true)
        blockRumbleAds = bool(Keys.blockRumbleAds, true)
        blockTrackers = bool(Keys.blockTrackers, true)
        adBlockExceptions = defaults.stringArray(forKey: Keys.adBlockExceptions) ?? []
        adBlockLevel = defaults.string(forKey: Keys.adBlockLevel).flatMap(AdBlockLevel.init(rawValue:)) ?? .standard
        enabledFilterLists = defaults.stringArray(forKey: Keys.enabledFilterLists)
        cosmeticFiltering = bool(Keys.cosmeticFiltering, true)
        // Off by default: blocking these also breaks "Continue with Google" and Facebook Login
        // buttons the person clicks (claude.ai's Google sign-in, for one).
        blockSocialGoogle = bool(Keys.blockSocialGoogle, false)
        blockSocialFacebook = bool(Keys.blockSocialFacebook, false)
        blockSocialTwitter = bool(Keys.blockSocialTwitter, false)
        blockSocialLinkedIn = bool(Keys.blockSocialLinkedIn, false)
        stripTrackingParams = bool(Keys.stripTrackingParams, true)
        debounceRedirects = bool(Keys.debounceRedirects, true)
        deAmp = bool(Keys.deAmp, true)
        blockDangerousSites = bool(Keys.blockDangerousSites, true)
        defaults.removeObject(forKey: "settings.agent.paused")
        if let data = shared.data(forKey: Keys.agentGrants),
           let saved = try? JSONDecoder().decode([String: AgentGrants].self, from: data) {
            agentGrants = saved
        } else {
            // Older builds kept one list that let a site be read and changed in every profile.
            // Those entries keep exactly that: full grants in Personal and Work.
            let legacy = Set((shared.stringArray(forKey: Keys.allowedHosts) ?? []).map { $0.lowercased() })
            agentGrants = legacy.isEmpty ? [:] : [
                BrowserProfile.personal.rawValue: AgentGrants(acts: legacy),
                BrowserProfile.work.rawValue: AgentGrants(acts: legacy),
            ]
        }
        shared.removeObject(forKey: Keys.allowedHosts)
        allowedCommands = shared.stringArray(forKey: Keys.allowedCommands) ?? []
        assistantBlockedSites = shared.stringArray(forKey: Keys.assistantBlockedSites) ?? []
        assistantInjectionGuard = sharedBool(Keys.assistantInjectionGuard, true)
        assistantComputerAuto = sharedBool(Keys.assistantComputerAuto, false)
        assistantAutoAsksRisky = sharedBool(Keys.assistantAutoAsksRisky, true)
        watchUsesLocal = sharedBool(Keys.watchUsesLocal, true)
        watchMinutes = min(max(shared.object(forKey: Keys.watchMinutes) as? Double ?? 1, 0.5), 1440)
        watchOpensTab = sharedBool(Keys.watchOpensTab, false)
        assistantInjectionIgnoredSites = shared.stringArray(forKey: Keys.assistantInjectionIgnoredSites) ?? []
        assistantChats = defaults.data(forKey: Keys.assistantChats)
            .flatMap { try? JSONDecoder().decode([AssistantChat].self, from: $0) } ?? []
        let decoded = defaults.data(forKey: Keys.shortcuts)
            .flatMap { try? JSONDecoder().decode([StartShortcut].self, from: $0) }
        if defaults.integer(forKey: Keys.shortcutsRevision) < StartShortcut.defaultsRevision {
            startShortcuts = decoded.map(StartShortcut.removingRetiredDefaults) ?? StartShortcut.defaults
            // didSet doesn't run in init, so save the migrated list here or the old tiles come back.
            defaults.set(try? JSONEncoder().encode(startShortcuts), forKey: Keys.shortcuts)
            defaults.set(StartShortcut.defaultsRevision, forKey: Keys.shortcutsRevision)
        } else {
            startShortcuts = decoded ?? StartShortcut.defaults
        }
        register()
    }

    /// Inserts a chat at the front and keeps the eight newest.
    func rememberChat(_ chat: AssistantChat) {
        var chats = assistantChats.filter { $0.id != chat.id }
        chats.insert(chat, at: 0)
        assistantChats = Array(chats.prefix(8))
    }

    /// Removes a saved chat from the column's history.
    func forgetChat(_ id: String) {
        assistantChats.removeAll { $0.id == id }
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

    var shortcutsFull: Bool { startShortcuts.count >= StartShortcut.maxCount }

    /// Renames or re-points a tile, keeping its place. False when the address isn't a web address.
    @discardableResult
    func updateShortcut(id: String, title: String, address: String) -> Bool {
        guard let i = startShortcuts.firstIndex(where: { $0.id == id }),
              let made = StartShortcut.make(title: title, address: address) else { return false }
        startShortcuts[i].title = made.title
        startShortcuts[i].url = made.url
        return true
    }

    /// The tile that opens `url`, if any. "https://a.com" and "https://a.com/" are the same page.
    func shortcut(for url: URL) -> StartShortcut? {
        let key = StartShortcut.matchKey(url)
        return startShortcuts.first { StartShortcut.matchKey($0.url) == key }
    }

    /// Adds or removes the tile for `url` (from the bookmark popup). Adding fails at the limit.
    @discardableResult
    func setShortcut(_ on: Bool, for url: URL, title: String) -> Bool {
        if on {
            if let existing = shortcut(for: url) {
                let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty, let i = startShortcuts.firstIndex(of: existing) { startShortcuts[i].title = name }
                return true
            }
            return addShortcut(title: title, address: url.absoluteString)
        }
        let key = StartShortcut.matchKey(url)
        startShortcuts.removeAll { StartShortcut.matchKey($0.url) == key }
        return true
    }

    func moveShortcut(id: String, by offset: Int) {
        guard let i = startShortcuts.firstIndex(where: { $0.id == id }) else { return }
        let j = i + offset
        guard startShortcuts.indices.contains(j) else { return }
        startShortcuts.swapAt(i, j)
    }

    /// Drag and drop on the New Tab page: the dragged shortcut takes the target's place and the
    /// ones between shift over by one.
    func moveShortcut(id: String, onto targetID: String) {
        guard id != targetID,
              let from = startShortcuts.firstIndex(where: { $0.id == id }),
              let to = startShortcuts.firstIndex(where: { $0.id == targetID }) else { return }
        let item = startShortcuts.remove(at: from)
        startShortcuts.insert(item, at: to)
    }


    func agentGrants(for profile: BrowserProfile) -> AgentGrants {
        agentGrants[profile.rawValue] ?? AgentGrants()
    }

    /// Records "Always allow". Private windows keep nothing.
    func allowAgent(host: String, kind: AgentGrantKind, profile: BrowserProfile) {
        guard profile.persistsSession, !host.isEmpty else { return }
        var grants = agentGrants(for: profile)
        grants.grant(kind, host: host)
        agentGrants[profile.rawValue] = grants
    }

    /// Settings → Assistant → "Read any page without asking", for one profile. Private windows keep nothing.
    func setReadEverySite(_ on: Bool, profile: BrowserProfile) {
        guard profile.persistsSession else { return }
        var grants = agentGrants(for: profile)
        if on { grants.grant(.read, host: AgentGrants.everySite) } else { grants.revoke(host: AgentGrants.everySite) }
        agentGrants[profile.rawValue] = grants.isEmpty ? nil : grants
    }

    /// Records "Always allow" for a command. Private windows keep nothing.
    func allowCommand(_ key: String, profile: BrowserProfile) {
        guard profile.persistsSession, !key.isEmpty, !allowedCommands.contains(key) else { return }
        allowedCommands = (allowedCommands + [key]).sorted()
    }

    func revokeCommand(_ key: String) {
        allowedCommands.removeAll { $0 == key }
    }

    /// Drops a deleted profile's grants.
    func forgetAgentGrants(for profile: BrowserProfile) {
        agentGrants[profile.rawValue] = nil
    }

    /// Removes the site from every profile.
    func revokeAgent(host: String) {
        var next = agentGrants
        for (profile, var grants) in next {
            grants.revoke(host: host)
            next[profile] = grants.isEmpty ? nil : grants
        }
        agentGrants = next
    }

    // MARK: Profiles

    /// Live settings objects, so an app-wide change in one profile's window reaches the others.
    private static var peers: [WeakSettings] = []

    private struct WeakSettings { weak var value: BrowserSettings? }

    private func register() {
        Self.peers.removeAll { $0.value == nil }
        Self.peers.append(WeakSettings(value: self))
    }

    /// Copies an app-wide value to every other profile's settings that share the same store.
    private func sync<T: Equatable>(_ key: ReferenceWritableKeyPath<BrowserSettings, T>) {
        let value = self[keyPath: key]
        for peer in Self.peers.compactMap(\.value) where peer !== self && peer.shared === shared {
            if peer[keyPath: key] != value { peer[keyPath: key] = value }
        }
    }

    /// Settings that belong to one profile. Everything else in `Keys` is app-wide.
    static let profileKeys: [String] = [
        Keys.searchEngine, Keys.showGrok, Keys.shortcuts, Keys.shortcutsRevision,
        Keys.blockYouTubeAds, Keys.blockPrimeVideoAds, Keys.blockRumbleAds, Keys.blockTrackers, Keys.adBlockExceptions, Keys.showBookmarksBar,
        Keys.assistantChats, Keys.siteSearches, Keys.gpc, Keys.crossSiteTracking, Keys.fingerprinting, Keys.blockAutoplaySound,
        Keys.autoPictureInPicture, Keys.popOutLiveChat,
        Keys.adBlockLevel, Keys.enabledFilterLists, Keys.cosmeticFiltering,
        Keys.blockSocialGoogle, Keys.blockSocialFacebook, Keys.blockSocialTwitter, Keys.blockSocialLinkedIn,
        Keys.stripTrackingParams, Keys.debounceRedirects, Keys.deAmp, Keys.blockDangerousSites,
        Keys.fingerprintingLevel, Keys.blockScripts, Keys.forgetSitesOnClose, Keys.showShieldsButton, Keys.shieldsShowCount, Keys.showFullURLs,
        Keys.blockAllCookies, Keys.clearOnQuit, Keys.askWhereToSaveDownloads,
        Keys.autofillAddresses, Keys.offerToSavePasswords, Keys.passwordNeverSave, Keys.security, Keys.appearance, Keys.readerFontSize, ThemeManager.Keys.active,
    ]

    /// Settings that used to be app-wide and became per profile (theme, light or dark, reader
    /// text size). A profile that existed before the change starts from the app-wide value, so
    /// nobody's setup changes; a profile made after it starts from the defaults.
    static let movedToProfileKeys: [String] = [Keys.appearance, Keys.readerFontSize, ThemeManager.Keys.active]

    /// The settings of one profile on disk. Personal keeps `.standard`, as before profiles.
    /// Work used to share Personal's settings, so the first time it gets its own suite it
    /// starts from a copy of them. A new profile starts from the defaults, as in Chrome.
    static func forProfile(_ profile: BrowserProfile) -> BrowserSettings {
        guard let suite = profile.defaultsSuiteName, let own = UserDefaults(suiteName: suite) else {
            return BrowserSettings()
        }
        seed(own, profile: profile, from: .standard)
        return BrowserSettings(defaults: own, shared: .standard)
    }

    static let seededKey = "settings.profile.seeded"
    /// Set once a profile has its own copy of `movedToProfileKeys`.
    static let seededV2Key = "settings.profile.seeded.v2"

    /// One-time copies into a profile's own suite from the app-wide store `standard`.
    /// - Work used to share Personal's settings, so its first suite copies all of them.
    /// - A profile from before per-profile themes (already marked seeded) copies the settings
    ///   that were app-wide until then, so its theme and mode stay what they were.
    /// - A brand-new profile copies nothing and starts from the defaults, as in Chrome.
    static func seed(_ own: UserDefaults, profile: BrowserProfile, from standard: UserDefaults) {
        let existed = own.bool(forKey: seededKey)
        if profile == .work, !existed {
            for key in profileKeys {
                if let value = standard.object(forKey: key) { own.set(value, forKey: key) }
            }
        } else if existed, !own.bool(forKey: seededV2Key) {
            for key in movedToProfileKeys where own.object(forKey: key) == nil {
                if let value = standard.object(forKey: key) { own.set(value, forKey: key) }
            }
        }
        own.set(true, forKey: seededKey)
        own.set(true, forKey: seededV2Key)
    }

    /// A new profile's settings kept in memory, sharing this object's app-wide store. For tests.
    func makeEphemeralProfileSettings() -> BrowserSettings {
        BrowserSettings(defaults: UserDefaults(suiteName: "groyp.ephemeral.\(UUID().uuidString)")!,
                        shared: shared, secrets: secrets)
    }

    /// Clears one profile's settings from a store that also holds app-wide ones.
    static func removeProfileValues(from defaults: UserDefaults) {
        for key in profileKeys { defaults.removeObject(forKey: key) }
        defaults.removeObject(forKey: Keys.forgetPending)
    }
}

/// The answer to a connector confirmation.
enum AgentAnswer: Equatable {
    case once
    /// Every read and page action until this turn of the column ends (Comet's "take control").
    case task
    case always
    case deny
    /// Nobody answered in time. Treated as a denial, and said so.
    case timedOut
}
