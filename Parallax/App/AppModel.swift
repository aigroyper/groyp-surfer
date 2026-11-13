import AppKit
import SwiftUI

/// Owns every browser window. Personal and Work share the assistant settings and nothing else.
/// Private windows are left out of the saved session.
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

    let settings: BrowserSettings
    private let personalHistory: HistoryStore
    private let workHistory: HistoryStore
    private let personalBookmarks: BookmarkStore
    private let workBookmarks: BookmarkStore
    private let personalSites: SiteSettingsStore
    private let workSites: SiteSettingsStore
    private let persistsWindows: Bool
    private var pending: [SessionDocument.Window] = []
    private var didOpenExtras = false
    private var didLaunchServices = false
    private var saveWork: DispatchWorkItem?
    private var incomingURL: URL?
    private var recentIncoming: [(URL, Date)] = []
    private var audioTimer: Timer?
    private var interactionTimer: Timer?
    /// Profile and optional URL for the next window SwiftUI creates.
    private var queued: (BrowserProfile, URL?)?
    var openHandler: ((BrowserProfile) -> Void)?

    @Published private(set) var stores: [TabStore] = []
    /// Bumped when the key window changes so menu commands rebuild.
    @Published private(set) var revision = 0
    weak var keyStore: TabStore?

    init(settings: BrowserSettings,
         personalHistory: HistoryStore, workHistory: HistoryStore,
         personalBookmarks: BookmarkStore? = nil, workBookmarks: BookmarkStore? = nil,
         personalSites: SiteSettingsStore, workSites: SiteSettingsStore,
         document: SessionDocument?, restore: Bool, persistsWindows: Bool) {
        self.settings = settings
        self.personalHistory = personalHistory
        self.workHistory = workHistory
        self.personalBookmarks = personalBookmarks ?? BookmarkStore()
        self.workBookmarks = workBookmarks ?? BookmarkStore()
        self.personalSites = personalSites
        self.workSites = workSites
        self.persistsWindows = persistsWindows
        if restore, let document {
            pending = document.windows.filter { $0.profile != BrowserProfile.private.rawValue && !$0.tabs.isEmpty }
        }
    }

    /// The running app. Tests and the automation flag get a store that does not touch saved windows.
    static func live() -> AppModel {
        let testing = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || ProcessInfo.processInfo.arguments.contains("-NGAutomation")
        if testing {
            let defaults = UserDefaults(suiteName: "parallax.ephemeral.\(UUID().uuidString)")!
            let model = AppModel(settings: BrowserSettings(defaults: defaults),
                                  personalHistory: HistoryStore(), workHistory: HistoryStore(),
                                  personalSites: SiteSettingsStore(), workSites: SiteSettingsStore(),
                                  document: nil, restore: false, persistsWindows: false)
            current = model
            return model
        }
        let settings = BrowserSettings()
        // Once windows.json exists it is the only source, even when it holds no windows, so a
        // closed-out session never falls back to the old single-window key.
        let document = Self.documentExists ? Self.loadDocument() : SessionStore.standard.load().map {
            SessionDocument(windows: [.init(profile: BrowserProfile.personal.rawValue, tabs: $0.tabs, selectedIndex: $0.selectedIndex)])
        }
        VaultRemoval.removeLeftovers()
        let model = AppModel(settings: settings,
                              personalHistory: HistoryStore(fileURL: AppSupport.file("history-personal.json")),
                              workHistory: HistoryStore(fileURL: AppSupport.file("history-work.json")),
                              personalBookmarks: BookmarkStore(fileURL: AppSupport.file("bookmarks-personal.json")),
                              workBookmarks: BookmarkStore(fileURL: AppSupport.file("bookmarks-work.json")),
                              personalSites: SiteSettingsStore(fileURL: AppSupport.file("sites-personal.json")),
                              workSites: SiteSettingsStore(fileURL: AppSupport.file("sites-work.json")),
                              document: document, restore: settings.restoreTabsOnLaunch, persistsWindows: true)
        current = model
        model.startAudioPoll()
        model.startInteractionSnapshots()
        return model
    }

    /// Takes the next saved window, or opens a fresh one for `requested`.
    func claim(requested: BrowserProfile) -> TabStore {
        if let queued, queued.0 == requested {
            let url = queued.1
            self.queued = nil
            let store = build(profile: requested, snapshot: nil)
            if let url { store.selectedTab?.load(url) }
            attach(store)
            return store
        }
        if !pending.isEmpty {
            let window = pending.removeFirst()
            let profile = BrowserProfile(rawValue: window.profile) ?? requested
            let snap = SessionSnapshot(tabs: window.tabs, selectedIndex: window.selectedIndex)
            let store = build(profile: profile, snapshot: SessionStore.cleaned(snap))
            attach(store)
            return store
        }
        let store = build(profile: requested, snapshot: nil)
        attach(store)
        return store
    }

    func openWindow(profile: BrowserProfile, url: URL? = nil) {
        if let openHandler {
            queued = (profile, url)
            openHandler(profile)
        } else {
            let store = build(profile: profile, snapshot: nil)
            if let url { store.selectedTab?.load(url) }
            attach(store)
        }
    }

    func windowDidBecomeKey(_ store: TabStore) {
        keyStore = store
        revision += 1
    }

    /// Ends the assistant chat in every window. The next message starts a new conversation.
    func endAssistantConversations() {
        for store in stores { store.assistant.newChat() }
    }

    func windowWillClose(_ store: TabStore) {
        store.assistant.setPanelWatch(false)
        store.assistant.setSettingsWatch(false)
        store.rememberInteractions()
        saveNow()
        stores.removeAll { $0 === store }
        if keyStore === store { keyStore = stores.first }
        for tab in store.tabs { tab.tearDown() }
    }

    /// Opens one SwiftUI window per saved window after the first. Safe to call from every window.
    func openRestoredWindows() {
        guard !didOpenExtras else { return }
        didOpenExtras = true
        let extras = pending
        for window in extras {
            let profile = BrowserProfile(rawValue: window.profile) ?? .personal
            openHandler?(profile)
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
        let windows = stores.filter { $0.profile.persistsSession }.map { store in
            let snap = store.snapshot()
            return SessionDocument.Window(profile: store.profile.rawValue, tabs: snap.tabs, selectedIndex: snap.selectedIndex)
        }
        guard let data = try? JSONEncoder().encode(SessionDocument(windows: windows)) else { return }
        let url = AppSupport.file("windows.json")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try data.write(to: url, options: .atomic)
            SessionStore.standard.clear()
        } catch {}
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
        store.onCloseLastStartPage = { [weak self, weak store] in
            guard let self, let store else { return }
            if self.stores.count <= 1 { NSApp.terminate(nil) }
            else { store.window?.close() }
        }
        stores.append(store)
        if keyStore == nil { keyStore = store }
        revision += 1
        if let incomingURL {
            self.incomingURL = nil
            store.newTab(url: incomingURL, select: true, focusAddressBar: false)
        }
    }

    /// A link handed to Parallax by another app, or by the default-browser setting.
    func openIncoming(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return }
        let now = Date()
        recentIncoming.removeAll { now.timeIntervalSince($0.1) > 1.5 }
        if recentIncoming.contains(where: { $0.0 == url }) { return }
        recentIncoming.append((url, now))
        if let store = keyStore ?? stores.first {
            store.newTab(url: url, select: true, focusAddressBar: false)
            store.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            incomingURL = url
        }
    }

    private func build(profile: BrowserProfile, snapshot: SessionSnapshot?) -> TabStore {
        let history = profile == .work ? workHistory : personalHistory
        let bookmarks = profile == .work ? workBookmarks : personalBookmarks
        let sites = profile == .work ? workSites : (profile == .private ? SiteSettingsStore() : personalSites)
        return TabStore(session: nil, prompter: AlertPrompter(), restore: false,
                        settings: settings, profile: profile,
                        history: history, bookmarks: bookmarks, siteSettings: sites, restored: snapshot)
    }

    private func startAudioPoll() {
        audioTimer = Timer.scheduledTimer(withTimeInterval: Timing.audioPoll, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                for store in self?.stores ?? [] { store.sampleVisibleAudio() }
            }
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

struct WindowHost: View {
    @ObservedObject var app: AppModel
    var requested: BrowserProfile
    @Environment(\.openWindow) private var openWindow
    @State private var store: TabStore?
    @State private var didStart = false

    var body: some View {
        Group {
            if let store {
                BrowserWindowView(store: store)
                    .onAppear { appear(store) }
            } else {
                Theme.window.onAppear {
                    if store == nil { store = app.claim(requested: requested) }
                }
            }
        }
        .frame(minWidth: 760, minHeight: 480)
        .onReceive(app.settings.$appearance) { NSApp.appearance = $0.nsAppearance }
        .onOpenURL { app.openIncoming($0) }
    }

    private func appear(_ store: TabStore) {
        app.openHandler = { profile in
            openWindow(id: "browser", value: profile.rawValue)
        }
        guard !didStart else { return }
        didStart = true
        app.openRestoredWindows()
        app.startServices(for: store)
    }
}
