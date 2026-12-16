import AppKit
import WebKit
import SwiftUI

/// Owns every browser window. Each local profile keeps its own data (see `ProfileContext`);
/// tab restore and the assistant setup are app-wide; theme and light or dark mode are per profile. Private windows are left out of the saved session.
@MainActor
final class AppModel: ObservableObject {
    enum Timing {
        /// Quiet period after a tab change before the session file is written.
        static let saveDelay: TimeInterval = 0.75
        /// How often tabs are asked whether they are playing audio.
        static let audioPoll: TimeInterval = 2
        /// How often WebKit's per-tab interaction blobs are refreshed for the next save.
        static let interactionSnapshot: TimeInterval = 180
    }

    static weak var current: AppModel?

    /// App-wide settings (appearance, restore, assistant). The default profile's settings object;
    /// app-wide values are kept the same in every profile's settings.
    let settings: BrowserSettings
    /// The local profiles, in the order the menu lists them.
    let profiles: ProfileStore
    private var contexts: [BrowserProfile: ProfileContext] = [:]
    private let makeContext: (BrowserProfile) -> ProfileContext
    /// False in tests: deleting a profile leaves the disk alone.
    private let erasesDeletedProfiles: Bool
    private let persistsWindows: Bool
    private var pending: [SessionDocument.Window] = []
    private var didOpenExtras = false
    private var didLaunchServices = false
    private var didSeedAssistantPanel = false
    private var saveWork: DispatchWorkItem?
    /// Links that arrived before any window existed. The first window opens them.
    private var incomingURLs: [URL] = []
    /// Links handed to Groyp Surfer before the app model existed (a cold launch by a link).
    static var launchURLs: [URL] = []
    /// When each window last became key, to send links to the window used last.
    private var activation: [ObjectIdentifier: Int] = [:]
    private var activationCount = 0
    private var recentIncoming: [(URL, Date)] = []
    private var audioTimer: Timer?
    private var interactionTimer: Timer?
    private var memoryPressure: DispatchSourceMemoryPressure?
    private var memoryTimer: Timer?
    /// Pages already warned about, so one heavy page gets one notice.
    private var memoryWarned = Set<String>()
    /// The memory pressure macOS reported last.
    private(set) var memoryPressureLevel: MemorySaver.Pressure = .normal
    /// While memory is critically short, sleeps one more tab every few seconds.
    private var criticalMemoryTimer: Timer?
    /// When the last low-memory offer was shown (`offerToSleepHeavyTabs`).
    private var lastMemoryOffer: Date?

    /// Chrome's urgent discarding. A memory warning offers to sleep the heaviest background tabs
    /// (when memory warnings are on) and sleeps nothing by itself. Critical pressure sleeps one
    /// background tab, the one unused longest, then one more every few seconds until it eases.
    func memoryPressureChanged(_ level: MemorySaver.Pressure, now: Date = Date()) {
        memoryPressureLevel = level
        criticalMemoryTimer?.invalidate()
        criticalMemoryTimer = nil
        switch level {
        case .normal:
            break
        case .warning:
            offerToSleepHeavyTabs(now: now)
        case .critical:
            sleepOneTabForLowMemory(now: now)
            criticalMemoryTimer = Timer.scheduledTimer(withTimeInterval: MemorySaver.criticalInterval, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard let self, self.memoryPressureLevel == .critical else { return timer.invalidate() }
                    self.sleepOneTabForLowMemory()
                }
            }
        }
    }

    /// Sleeps the background tab, in any window, that was used longest ago, when that was at least
    /// 10 minutes ago. "Never" in Settings ▸ Performance keeps every tab loaded, even now.
    @discardableResult
    func sleepOneTabForLowMemory(now: Date = Date()) -> Bool {
        guard settings.sleepTabsAfterMinutes > 0 else { return false }
        var owners: [UUID: (tab: BrowserTab, store: TabStore)] = [:]
        for store in stores {
            for tab in store.memorySaverCandidates() { owners[tab.id] = (tab, store) }
        }
        let candidates = owners.values.map { MemorySaver.Candidate(id: $0.tab.id, lastActiveAt: $0.tab.lastActiveAt) }
        guard let id = MemorySaver.pressureVictim(candidates, now: now), let owner = owners[id],
              owner.tab.sleep() else { return false }
        owner.store.scheduleSave()
        return true
    }

    /// Chrome's performance alert for memory: the window in use offers to sleep the background tabs
    /// that hold the most memory. At most once every 15 minutes, and only when it would free a lot.
    func offerToSleepHeavyTabs(now: Date = Date()) {
        guard settings.memoryWarnings else { return }
        if let last = lastMemoryOffer, now.timeIntervalSince(last) < MemorySaver.offerInterval { return }
        var sizes: [(id: UUID, bytes: UInt64)] = []
        for store in stores {
            for tab in store.memorySaverCandidates() {
                if let bytes = TabMemory.footprint(of: tab) { sizes.append((tab.id, bytes)) }
            }
        }
        guard let offer = MemorySaver.offer(sizes), let window = keyStore ?? stores.first else { return }
        lastMemoryOffer = now
        let count = offer.ids.count
        let ids = offer.ids
        window.post(Notice(text: "Memory is running low. \(count == 1 ? "A background tab is" : "\(count) background tabs are") using \(TabMemory.format(offer.bytes)).",
                           symbol: .memoryStick, kind: .info,
                           actionTitle: count == 1 ? "Sleep Tab" : "Sleep Tabs",
                           action: { [weak self] in self?.sleepTabs(ids) }))
    }

    /// Sleeps these tabs wherever they are, unless they've since come on screen or started playing.
    func sleepTabs(_ ids: [UUID]) {
        for store in stores {
            var slept = false
            for tab in store.tabs where ids.contains(tab.id) && !store.isShowing(tab) && store.mayAutoSleep(tab) {
                if tab.sleep() { slept = true }
            }
            if slept { store.scheduleSave() }
        }
    }

    /// Chrome's high memory notice: one tab above `TabMemory.warningBytes` gets a notice in its
    /// window, with a button to sleep it when it is in the background or reload it when it is not.
    func checkTabMemory() {
        guard settings.memoryWarnings else { return }
        for store in stores {
            for tab in store.tabs where !tab.isAsleep && tab.pendingURL == nil && !tab.isStartPage {
                guard let bytes = TabMemory.footprint(of: tab), bytes > TabMemory.warningBytes else { continue }
                let key = "\(tab.id)|\(tab.url?.absoluteString ?? "")"
                guard memoryWarned.insert(key).inserted else { continue }
                let name = tab.displayTitle
                let background = tab.id != store.selectedID
                store.post(Notice(text: "“\(name)” is using \(TabMemory.format(bytes)) of memory",
                                  symbol: .memoryStick, kind: .error,
                                  actionTitle: background ? "Sleep Tab" : "Reload",
                                  action: { [weak store, weak tab] in
                                      guard let tab else { return }
                                      if background { if tab.sleep() { store?.rememberInteractions() } } else { tab.reload() }
                                  }))
            }
        }
    }
    /// Windows asked of SwiftUI and not built yet, keyed by the token in their window value.
    private var queued: [String: PendingWindow] = [:]
    /// Asks SwiftUI for a window with this value (see `WindowRequest`).
    var openHandler: ((String) -> Void)?

    @Published private(set) var stores: [TabStore] = []
    /// True while the launch window shows the profile chooser instead of a browser window.
    @Published private(set) var isChoosingProfile = false
    /// Saved windows of profiles not opened yet this launch. They stay in the session file and
    /// come back when their profile is opened, as Chrome keeps each profile's last session.
    private var deferred: [SessionDocument.Window] = []
    /// Bumped when the key window changes so menu commands rebuild.
    @Published private(set) var revision = 0
    weak var keyStore: TabStore?

    init(settings: BrowserSettings, profiles: ProfileStore, contexts: [ProfileContext] = [],
         makeContext: @escaping (BrowserProfile) -> ProfileContext,
         document: SessionDocument?, restore: Bool, persistsWindows: Bool, erasesDeletedProfiles: Bool = false) {
        self.settings = settings
        self.profiles = profiles
        self.makeContext = makeContext
        self.persistsWindows = persistsWindows
        self.erasesDeletedProfiles = erasesDeletedProfiles
        ProfileStore.current = profiles
        for context in contexts { self.contexts[context.profile] = context }
        if restore, let document {
            pending = document.windows.filter { !(BrowserProfile(rawValue: $0.profile)?.isPrivate ?? false) && !$0.tabs.isEmpty }
        }
    }

    /// Personal and Work with the given stores, as before profiles. Tests build the app this way.
    convenience init(settings: BrowserSettings,
                     personalHistory: HistoryStore, workHistory: HistoryStore,
                     personalBookmarks: BookmarkStore? = nil, workBookmarks: BookmarkStore? = nil,
                     personalSites: SiteSettingsStore, workSites: SiteSettingsStore,
                     document: SessionDocument?, restore: Bool, persistsWindows: Bool) {
        self.init(settings: settings, profiles: ProfileStore(profiles: ProfileStore.standardSeed()),
                  contexts: [
                    ProfileContext(profile: .personal, settings: settings, history: personalHistory,
                                   bookmarks: personalBookmarks ?? BookmarkStore(), sites: personalSites),
                    ProfileContext(profile: .work, settings: settings, history: workHistory,
                                   bookmarks: workBookmarks ?? BookmarkStore(), sites: workSites),
                  ],
                  makeContext: { profile in
                      ProfileContext(profile: profile, settings: settings.makeEphemeralProfileSettings(),
                                     history: HistoryStore(), bookmarks: BookmarkStore(), sites: SiteSettingsStore())
                  },
                  document: document, restore: restore, persistsWindows: persistsWindows)
    }

    /// The running app. Tests and the automation flag get a store that does not touch saved windows.
    static func live() -> AppModel {
        let testing = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || ProcessInfo.processInfo.arguments.contains("-NGAutomation")
        if testing {
            let defaults = UserDefaults(suiteName: "groyp.ephemeral.\(UUID().uuidString)")!
            let model = AppModel(settings: BrowserSettings(defaults: defaults),
                                  personalHistory: HistoryStore(), workHistory: HistoryStore(),
                                  personalSites: SiteSettingsStore(), workSites: SiteSettingsStore(),
                                  document: nil, restore: false, persistsWindows: false)
            current = model
            model.installThemeLookup()
            return model
        }
        let profiles = ProfileStore.live()
        let first = ProfileContext.live(profiles.defaultProfile)
        let settings = first.settings
        // Once windows.json exists it is the only source, even when it holds no windows, so a
        // closed-out session never falls back to the old single-window key.
        let document = Self.documentExists ? Self.loadDocument() : SessionStore.standard.load().map {
            SessionDocument(windows: [.init(profile: BrowserProfile.personal.rawValue, tabs: $0.tabs, selectedIndex: $0.selectedIndex)])
        }
        VaultRemoval.removeLeftovers()
        // ~/Documents/Parallax Notes and ~/Downloads/Parallax Recordings take the app's new name.
        NotesLibrary.renameLegacyDefaultFolder()
        MeetingRecorder.renameLegacyDefaultFolder()
        let model = AppModel(settings: settings, profiles: profiles, contexts: [first],
                              makeContext: ProfileContext.live,
                              document: document, restore: settings.restoreTabsOnLaunch,
                              persistsWindows: true, erasesDeletedProfiles: true)
        current = model
        model.isChoosingProfile = profiles.opensChooserAtLaunch
        model.installThemeLookup()
        for url in launchURLs { model.openIncoming(url) }
        launchURLs = []
        model.startAudioPoll()
        model.startInteractionSnapshots()
        return model
    }

    /// The stores one profile shares across its windows. Made on first use.
    func context(for profile: BrowserProfile) -> ProfileContext {
        let id = profile.isPrivate ? profiles.defaultProfile : profiles.resolve(profile)
        if let context = contexts[id] { return context }
        let context = makeContext(id)
        context.downloads.onNotice = { [weak self] notice in self?.postDownloadNotice(notice, profile: id) }
        contexts[id] = context
        return context
    }

    /// A download notice goes to the profile's key window, else any of its windows.
    private func postDownloadNotice(_ notice: Notice, profile: BrowserProfile) {
        let mine = stores.filter { $0.profile == profile }
        let target = mine.first { $0 === keyStore } ?? mine.first
        target?.post(notice)
    }

    /// Takes the window queued under `token`, else the next saved window, else a fresh one for `requested`.
    func claim(requested: BrowserProfile, token: String? = nil) -> TabStore {
        if let token, let request = queued.removeValue(forKey: token) {
            let store = build(request)
            attach(store)
            return store
        }
        if !pending.isEmpty {
            let window = pending.removeFirst()
            let profile = profiles.resolve(BrowserProfile(rawValue: window.profile) ?? requested)
            let snap = SessionSnapshot(tabs: window.tabs, selectedIndex: window.selectedIndex)
            let store = build(profile: profile, snapshot: SessionStore.cleaned(snap))
            attach(store)
            return store
        }
        let store = build(profile: requested, snapshot: nil)
        attach(store)
        return store
    }

    /// A private window borrows the settings of the profile in front, as Incognito does.
    func openWindow(profile: BrowserProfile, url: URL? = nil) {
        let owner = profile.isPrivate ? (keyStore?.ownerProfile ?? profiles.defaultProfile) : profile
        open(PendingWindow(profile: profiles.resolve(profile), url: url, owner: owner))
    }

    /// Moves a live tab out of `source` into a new window at `frame`. The page keeps running.
    /// The tab's private session (if any) comes along, so the new window shares it.
    @discardableResult
    func detach(_ tab: BrowserTab, from source: TabStore, frame: NSRect?) -> TabStore? {
        guard source.tabs.count > 1, source.release(tab) else { return nil }
        return open(PendingWindow(profile: source.profile, adopting: tab, dataStore: source.dataStore, frame: frame,
                                 owner: source.ownerProfile))
    }

    /// Moves a live tab into another window's strip at `index`. A window left with no tabs closes.
    @discardableResult
    func transfer(_ tab: BrowserTab, from source: TabStore, to target: TabStore, at index: Int) -> Bool {
        guard source !== target, Self.canMerge(source, into: target),
              source.tabs.contains(where: { $0.id == tab.id }), source.release(tab) else { return false }
        target.adopt(tab, at: index, select: true)
        target.window?.makeKeyAndOrderFront(nil)
        if source.tabs.isEmpty {
            if let window = source.window {
                window.close()
            } else {
                stores.removeAll { $0 === source }
                if keyStore === source { keyStore = target }
            }
        }
        return true
    }

    /// Tabs move only between windows of one profile. Each private or Tor window is its own
    /// session, so its tab joins only the window that shares its data store.
    static func canMerge(_ source: TabStore, into target: TabStore) -> Bool {
        guard source.profile == target.profile else { return false }
        return !source.profile.isPrivate || source.dataStore === target.dataStore
    }

    @discardableResult
    private func open(_ request: PendingWindow) -> TabStore? {
        if let openHandler {
            let token = UUID().uuidString
            queued[token] = request
            openHandler(WindowRequest(profile: request.profile, token: token).value)
            return nil
        }
        let store = build(request)
        attach(store)
        return store
    }

    /// Something a menu title reads from the key window changed, such as its assistant column.
    func windowStateChanged() { revision += 1 }

    /// Lets AppKit code find a window's theme (`ThemeManager.forWindow`). Views get theirs from
    /// the window root's environment instead (`ProfileTheme`).
    func installThemeLookup() {
        ThemeManager.resolver = { [weak self] window in
            MainActor.assumeIsolated { self?.stores.first(where: { $0.window === window })?.settings.theme }
        }
    }

    /// The theme a window opened for `value` (a `WindowRequest` value) will use.
    func theme(forWindowValue value: String) -> ThemeManager { settings(for: WindowRequest(value: value)).theme }

    /// The settings, theme included, of the profile a window opened for `request` draws with:
    /// for a private window, the profile it borrows from.
    func settings(for request: WindowRequest) -> BrowserSettings {
        let profile = request.profile
        let owner = profile.isPrivate ? (keyStore?.ownerProfile ?? profiles.defaultProfile) : profiles.resolve(profile)
        return context(for: owner).settings
    }

    func windowDidBecomeKey(_ store: TabStore) {
        keyStore = store
        activationCount += 1
        activation[ObjectIdentifier(store)] = activationCount
        revision += 1
    }

    /// Ends the assistant chat in every window. The next message starts a new conversation.
    func endAssistantConversations() {
        for store in stores { store.endAllTasks() }
    }

    func windowWillClose(_ store: TabStore) {
        store.endAllTasks()
        store.assistant.setPanelWatch(false)
        store.assistant.setSettingsWatch(false)
        store.rememberInteractions()
        saveNow()
        stores.removeAll { $0 === store }
        activation[ObjectIdentifier(store)] = nil
        if keyStore === store { keyStore = stores.first }
        for tab in store.tabs { tab.tearDown() }
        // Closing a window closes its tabs: their sites may be ready to forget.
        for site in Set(store.tabs.compactMap { $0.committedSite ?? SiteHost.key(for: $0.displayURL) }) {
            store.tabLeftSite(site)
        }
    }

    /// Opens one SwiftUI window per saved window after the first. Safe to call from every window.
    func openRestoredWindows() {
        // Until a profile is chosen, the saved windows aren't sorted into open and held back.
        guard !didOpenExtras, !isChoosingProfile else { return }
        didOpenExtras = true
        let extras = pending
        for window in extras {
            let profile = profiles.resolve(BrowserProfile(rawValue: window.profile) ?? profiles.defaultProfile)
            openHandler?(WindowRequest(profile: profile, token: UUID().uuidString).value)
        }
    }

    func startServices(for store: TabStore) {
        guard !didLaunchServices else { return }
        didLaunchServices = true
        store.startAgent()
        #if DEBUG
        if let script = DebugAutomation.script { DebugAutomation.run(script, store: store) }
        #endif
    }

    func saveNow() {
        guard persistsWindows, settings.restoreTabsOnLaunch else { return }
        guard let data = try? JSONEncoder().encode(SessionDocument(windows: sessionWindows())) else { return }
        let url = AppSupport.file("windows.json")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try data.write(to: url, options: .atomic)
            SessionStore.standard.clear()
        } catch {}
    }

    /// What the session file holds: the open windows, then saved windows of profiles not opened
    /// this launch (all of them while the chooser is still up).
    func sessionWindows() -> [SessionDocument.Window] {
        let open = stores.filter { $0.profile.persistsSession && profiles.contains($0.profile) }.map { store in
            let snap = store.snapshot()
            return SessionDocument.Window(profile: store.profile.rawValue, tabs: snap.tabs, selectedIndex: snap.selectedIndex)
        }
        let waiting = (deferred + (isChoosingProfile ? pending : [])).filter {
            profiles.contains(BrowserProfile(rawValue: $0.profile) ?? .private)
        }
        return open + waiting
    }

    func scheduleSave() {
        guard persistsWindows else { return }
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveNow() }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Timing.saveDelay, execute: work)
    }

    private func attach(_ store: TabStore) {
        store.app = self
        store.onCloseLastTab = { [weak self, weak store] in
            guard let self, let store else { return }
            if self.stores.count <= 1 { NSApp.terminate(nil) }
            else { store.window?.close() }
        }
        // The first window of a launch reopens the assistant column if it was open last time.
        // Every later window starts with it closed and keeps its own.
        if !didSeedAssistantPanel {
            didSeedAssistantPanel = true
            if !store.profile.isPrivate { store.assistantPanelOpen = store.settings.assistantPanelOpenAtLaunch }
        }
        stores.append(store)
        if keyStore == nil { keyStore = store }
        revision += 1
        if !incomingURLs.isEmpty {
            let urls = incomingURLs
            incomingURLs = []
            for url in urls { openLink(url, in: store) }
        }
    }

    /// The window an outside link opens in: the regular window used last, as in Chrome and
    /// Safari. A private window only gets outside links when it is the only kind open, and then
    /// the link opens in a new window of the profile it was opened from instead.
    var windowForIncomingLinks: TabStore? {
        stores.filter { !$0.profile.isPrivate && $0.window?.isMiniaturized != true }
            .max { (activation[ObjectIdentifier($0)] ?? 0) < (activation[ObjectIdentifier($1)] ?? 0) }
            ?? stores.first { !$0.profile.isPrivate }
    }

    /// Opens `url` in `store` as a new tab, or in place of a lone empty New Tab (a window that
    /// was opened just to show the link).
    private func openLink(_ url: URL, in store: TabStore) {
        if NoteFiles.isMarkdown(url) {
            store.openMarkdownFile(url)
            return
        }
        if store.tabs.count == 1, let only = store.tabs.first, only.isStartPage, only.internalPage == nil {
            store.navigateSelected(to: url)
        } else {
            store.newTab(url: url, select: true, focusAddressBar: false)
        }
    }

    /// A link handed to Groyp Surfer by another app, or by the default-browser setting.
    func openIncoming(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" || NoteFiles.isMarkdown(url) else { return }
        let now = Date()
        recentIncoming.removeAll { now.timeIntervalSince($0.1) > 1.5 }
        if recentIncoming.contains(where: { $0.0 == url }) { return }
        recentIncoming.append((url, now))
        if let store = windowForIncomingLinks {
            openLink(url, in: store)
            store.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else if let privateStore = stores.first, openHandler != nil {
            // Only private windows are open: keep the link out of them.
            openWindow(profile: privateStore.ownerProfile, url: url)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            incomingURLs.append(url)
        }
    }

    private func build(_ request: PendingWindow) -> TabStore {
        let store = build(profile: request.profile, snapshot: nil, adopting: request.adopting,
                          dataStore: request.dataStore, owner: request.owner)
        store.pendingFrame = request.frame
        if let url = request.url {
            if NoteFiles.isMarkdown(url) { store.openMarkdownFile(url) } else { store.selectedTab?.load(url) }
        }
        return store
    }

    private func build(profile: BrowserProfile, snapshot: SessionSnapshot?,
                       adopting: BrowserTab? = nil, dataStore: WKWebsiteDataStore? = nil,
                       owner: BrowserProfile? = nil) -> TabStore {
        let profile = profiles.resolve(profile)
        // A Tor window connects as it opens; its pages wait until Tor is ready.
        if profile.isTor { TorLauncher.shared.start() }
        let ownerProfile = profile.isPrivate
            ? profiles.resolve(owner ?? keyStore?.ownerProfile ?? profiles.defaultProfile)
            : profile
        let context = context(for: ownerProfile)
        let store = TabStore(session: nil, prompter: AlertPrompter(),
                             downloads: profile.isPrivate ? nil : context.downloads, restore: false,
                             settings: context.settings, profile: profile,
                             history: context.history, bookmarks: context.bookmarks,
                             siteSettings: profile.isPrivate ? SiteSettingsStore() : context.sites,
                             restored: snapshot, adopting: adopting, dataStore: dataStore, ownerProfile: ownerProfile)
        if !profile.isPrivate {
            // The list is shared, so its notices go to whichever window of the profile is in front.
            context.downloads.onNotice = { [weak self] notice in self?.postDownloadNotice(notice, profile: profile) }
        }
        return store
    }

    // MARK: Profiles

    /// Makes a profile and, unless told not to, opens a window in it.
    @discardableResult
    func createProfile(name: String, color: ProfileColor? = nil, openWindow open: Bool = true) -> ProfileInfo {
        let info = profiles.create(name: name, color: color)
        revision += 1
        if open { openWindow(profile: info.id) }
        return info
    }

    func renameProfile(_ profile: BrowserProfile, to name: String) {
        profiles.rename(profile, to: name)
        refreshWindowTitles()
    }

    func recolorProfile(_ profile: BrowserProfile, to color: ProfileColor) {
        profiles.recolor(profile, to: color)
        revision += 1
    }

    /// Brings a window of `profile` to the front, or opens one. Chrome does the same when you
    /// pick a profile from its menu.
    func switchTo(_ profile: BrowserProfile) {
        let profile = profiles.resolve(profile)
        if let store = stores.first(where: { $0.profile == profile && $0 === keyStore }) ?? stores.first(where: { $0.profile == profile }),
           let window = store.window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else if !reopenDeferred(profile) {
            openWindow(profile: profile)
        }
    }

    // MARK: Profile chooser

    /// The chooser's pick. Only `profile`'s saved windows reopen; the others wait in `deferred`
    /// for their profile. Private opens one private window and keeps every saved window.
    /// Returns the profile the launch window should claim.
    func chooseProfile(_ profile: BrowserProfile) -> BrowserProfile {
        let profile = profiles.resolve(profile)
        isChoosingProfile = false
        let mine = pending.filter { $0.profile == profile.rawValue }
        deferred += pending.filter { $0.profile != profile.rawValue }
        pending = mine
        return profile
    }

    /// Opens the windows `profile` had open when Groyp Surfer last quit, if any were held back.
    private func reopenDeferred(_ profile: BrowserProfile) -> Bool {
        guard !profile.isPrivate, openHandler != nil else { return false }
        let mine = deferred.filter { $0.profile == profile.rawValue }
        guard !mine.isEmpty else { return false }
        deferred.removeAll { $0.profile == profile.rawValue }
        pending += mine
        for _ in mine {
            openHandler?(WindowRequest(profile: profile, token: UUID().uuidString).value)
        }
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    /// Windows of `profile`, including private windows opened from it.
    func windowCount(of profile: BrowserProfile) -> Int {
        stores.filter { $0.ownerProfile == profile }.count
    }

    /// Closes the profile's windows (and private windows opened from it), then erases its
    /// cookies and site data, history, bookmarks, site permissions and settings. The last
    /// profile can't be deleted.
    @discardableResult
    func deleteProfile(_ profile: BrowserProfile) -> Bool {
        guard !profile.isPrivate, profiles.contains(profile), profiles.profiles.count > 1 else { return false }
        let doomed = stores.filter { $0.ownerProfile == profile }
        let keepsWindows = stores.contains { $0.ownerProfile != profile }
        if let context = contexts[profile] {
            for item in context.downloads.items where item.isActive { item.cancel() }
        }
        profiles.remove(profile)
        settings.forgetAgentGrants(for: profile)
        pending.removeAll { $0.profile == profile.rawValue }
        deferred.removeAll { $0.profile == profile.rawValue }
        contexts[profile] = nil
        // Open a window in another profile first, or closing the last window quits the app.
        if !keepsWindows { openWindow(profile: profiles.defaultProfile) }
        let close = { [weak self] in
            for store in doomed {
                if let window = store.window {
                    window.close()
                } else {
                    self?.stores.removeAll { $0 === store }
                    for tab in store.tabs { tab.tearDown() }
                }
            }
            if let self, self.erasesDeletedProfiles {
                ProfileEraser.erase(profile)
                PasswordStore.eraseProfile(profile)
            }
            self?.saveNow()
        }
        if keepsWindows || openHandler == nil {
            close()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { MainActor.assumeIsolated { close() } }
        }
        revision += 1
        return true
    }

    /// The title macOS shows for a window: in the Window menu and Mission Control.
    static func windowTitle(for store: TabStore) -> String {
        if let name = store.windowName, !name.isEmpty { return name }
        if store.profile.isTor { return "Groyp Surfer — Tor" }
        if store.profile.isPrivate { return "Groyp Surfer — Private" }
        let multiple = (ProfileStore.current?.profiles.count ?? 1) > 1
        return multiple ? "Groyp Surfer — \(store.profile.label)" : "Groyp Surfer"
    }

    private func refreshWindowTitles() {
        for store in stores { store.window?.title = Self.windowTitle(for: store) }
        revision += 1
    }

    private func startAudioPoll() {
        audioTimer = Timer.scheduledTimer(withTimeInterval: Timing.audioPoll, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                for store in self?.stores ?? [] { store.sampleVisibleAudio() }
            }
        }
        // Low memory, as Chrome handles it: see `MemorySaver` and `memoryPressureChanged`.
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        pressure.setEventHandler { [weak self, weak pressure] in
            MainActor.assumeIsolated {
                guard let self, let pressure else { return }
                self.memoryPressureChanged(MemorySaver.pressure(pressure.data))
            }
        }
        pressure.activate()
        memoryPressure = pressure
        memoryTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkTabMemory() }
        }
    }

    /// Interaction blobs are large and wake web processes. A few minutes is enough between captures.
    private func startInteractionSnapshots() {
        interactionTimer = Timer.scheduledTimer(withTimeInterval: Timing.interactionSnapshot, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                for store in self?.stores ?? [] { store.rememberInteractions() }
            }
        }
    }

    private static var documentExists: Bool {
        FileManager.default.fileExists(atPath: AppSupport.file("windows.json").path)
    }

    private static func loadDocument() -> SessionDocument? {
        let url = AppSupport.file("windows.json")
        guard let data = try? Data(contentsOf: url),
              let document = try? JSONDecoder().decode(SessionDocument.self, from: data) else { return nil }
        let windows = document.windows.compactMap { window -> SessionDocument.Window? in
            let snap = SessionStore.cleaned(SessionSnapshot(tabs: window.tabs, selectedIndex: window.selectedIndex))
            guard let snap else { return nil }
            return SessionDocument.Window(profile: window.profile, tabs: snap.tabs, selectedIndex: snap.selectedIndex)
        }
        return windows.isEmpty ? nil : SessionDocument(windows: windows)
    }
}

/// A window SwiftUI has not built yet.
struct PendingWindow {
    var profile: BrowserProfile
    var url: URL? = nil
    /// A live tab torn out of another window.
    var adopting: BrowserTab? = nil
    var dataStore: WKWebsiteDataStore? = nil
    var frame: NSRect? = nil
    /// For a private window, the profile whose settings it borrows.
    var owner: BrowserProfile? = nil
}

/// The value a browser window is opened with: `profile#token`. The token makes every request
/// unique. SwiftUI brings an open window to the front instead of opening a second one for a
/// value it already shows, so a bare profile name could not open two windows of one profile.
struct WindowRequest: Equatable {
    var profile: BrowserProfile
    var token: String?

    init(profile: BrowserProfile, token: String?) {
        self.profile = profile
        self.token = token
    }

    init(value: String?) {
        let parts = (value ?? "").split(separator: "#", maxSplits: 1).map(String.init)
        profile = parts.first.flatMap(BrowserProfile.init(rawValue:)) ?? .personal
        token = parts.count > 1 ? parts[1] : nil
    }

    var value: String { token.map { "\(profile.rawValue)#\($0)" } ?? profile.rawValue }
}

struct WindowHost: View {
    @ObservedObject var app: AppModel
    var request: WindowRequest
    @Environment(\.openWindow) private var openWindow
    @State private var store: TabStore?
    @State private var didStart = false

    var body: some View {
        Group {
            if let store {
                BrowserWindowView(store: store)
                    .modifier(ProfileTheme(settings: store.settings))
                    .onAppear { appear(store) }
            } else if app.isChoosingProfile, request.token == nil {
                // The launch window asks which profile to open, as Chrome's profile picker does.
                ProfileChooser(profiles: app.profiles) { picked in
                    let profile = app.chooseProfile(picked)
                    store = app.claim(requested: profile)
                }
                .modifier(ProfileTheme(settings: app.settings))
                .background(ChooserWindowSizing())
                .onAppear(perform: installOpenHandler)
            } else {
                // A beat before the window's tabs exist: already in its profile's window color.
                Color(nsColor: app.settings(for: request).theme.tokens.windowNS).onAppear {
                    if store == nil { store = app.claim(requested: request.profile, token: request.token) }
                }
            }
        }
        .frame(minWidth: 760, minHeight: 480)
        // An open window takes links from other apps, so SwiftUI doesn't make a new window for
        // each one; `openIncoming` puts the link in the window used last. With no window open,
        // SwiftUI makes one and the link opens in it.
        .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        .onOpenURL { app.openIncoming($0) }
    }

    private func installOpenHandler() {
        app.openHandler = { value in
            openWindow(id: "browser", value: value)
        }
    }

    private func appear(_ store: TabStore) {
        installOpenHandler()
        guard !didStart else { return }
        didStart = true
        app.openRestoredWindows()
        app.startServices(for: store)
    }
}
