import AppKit
import Combine
import WebKit

/// Safari-style web extensions (WebKit's WKWebExtension, macOS 15.4 and later).
///
/// Each local profile has one `ExtensionManager` with its own extension controller, list of
/// extensions, and extension storage, as Chrome profiles do. Private windows run no extensions.
/// Every tab's web view gets its profile's controller in `WebViewFactory.makeConfiguration`.
///
/// Extensions come from two places: Safari web extensions inside apps on this Mac (App Store apps
/// such as Bitwarden carry one in `Contents/PlugIns`), and folders or .zip files picked with
/// Load Unpacked. Talking to an extension's own Mac app (native messaging) is not supported.
@available(macOS 15.4, *)
@MainActor
final class ExtensionHub {
    static let shared = ExtensionHub()

    private var managers: [BrowserProfile: ExtensionManager] = [:]
    private var appObserver: AnyCancellable?
    private var focusObserver: AnyCancellable?
    private var watches: [ObjectIdentifier: StoreWatch] = [:]
    private var tabRefs: [UUID: ExtensionTabRef] = [:]
    private var windowRefs: [ObjectIdentifier: ExtensionWindowRef] = [:]
    private weak var focused: TabStore?
    /// Where the last extension button click happened, so the popup drops from that button.
    var lastAnchor: (window: NSWindow, rect: NSRect)?

    /// The controller for web views using `store`, or nil for private (non-persistent) stores.
    func controller(for store: WKWebsiteDataStore) -> WKWebExtensionController? {
        guard store.isPersistent, let profile = profile(for: store) else { return nil }
        return manager(for: profile)?.controller
    }

    func manager(for profile: BrowserProfile) -> ExtensionManager? {
        guard !profile.isPrivate else { return nil }
        if let existing = managers[profile] { return existing }
        let manager = ExtensionManager(profile: profile)
        managers[profile] = manager
        attachIfNeeded()
        for watch in watches.values where watch.store?.profile == profile { watch.announce(to: manager) }
        return manager
    }

    private func profile(for store: WKWebsiteDataStore) -> BrowserProfile? {
        guard let id = store.identifier else { return .personal }
        if id == BrowserProfile.workIdentifier { return .work }
        return BrowserProfile(rawValue: id.uuidString.lowercased())
    }

    // MARK: Windows and tabs as extensions see them

    func ref(for tab: BrowserTab) -> ExtensionTabRef {
        if let ref = tabRefs[tab.id], ref.tab === tab { return ref }
        let ref = ExtensionTabRef(tab: tab)
        tabRefs[tab.id] = ref
        return ref
    }

    func ref(for store: TabStore) -> ExtensionWindowRef {
        let key = ObjectIdentifier(store)
        if let ref = windowRefs[key], ref.store === store { return ref }
        let ref = ExtensionWindowRef(store: store)
        windowRefs[key] = ref
        return ref
    }

    func store(containing tab: BrowserTab) -> TabStore? {
        AppModel.current?.stores.first { $0.tabs.contains { $0 === tab } }
    }

    /// The profile's windows, the one used last first.
    func windows(of profile: BrowserProfile) -> [TabStore] {
        guard let app = AppModel.current else { return [] }
        var stores = app.stores.filter { $0.profile == profile }
        if let key = app.keyStore, let i = stores.firstIndex(where: { $0 === key }) {
            stores.insert(stores.remove(at: i), at: 0)
        }
        return stores
    }

    func focusedWindow(of profile: BrowserProfile) -> TabStore? {
        if let key = AppModel.current?.keyStore, key.profile == profile { return key }
        return windows(of: profile).first
    }

    private func managers(for store: TabStore) -> [ExtensionManager] {
        managers[store.profile].map { [$0] } ?? []
    }

    // MARK: Telling WebKit what changed

    /// Starts following the app's windows. Safe to call more than once; waits for the app model.
    func attachIfNeeded() {
        guard appObserver == nil else { return }
        guard let app = AppModel.current else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.attachIfNeeded() }
            return
        }
        appObserver = app.$stores.receive(on: RunLoop.main).sink { [weak self] stores in
            self?.sync(stores: stores)
        }
        focusObserver = app.$revision.receive(on: RunLoop.main).sink { [weak self] _ in
            guard let self, let app = AppModel.current else { return }
            let key = app.keyStore
            guard key !== self.focused else { return }
            self.focused = key
            for manager in self.managers.values {
                let window = key.flatMap { $0.profile == manager.profile ? self.ref(for: $0) : nil }
                manager.controller.didFocusWindow(window)
            }
        }
    }

    private func sync(stores: [TabStore]) {
        let live = Set(stores.map(ObjectIdentifier.init))
        for (key, watch) in watches where !live.contains(key) {
            if let profile = watch.profile, let manager = managers[profile] {
                for ref in watch.knownTabs.values { manager.controller.didCloseTab(ref, windowIsClosing: true) }
                manager.controller.didCloseWindow(watch.windowRef)
            }
            watches[key] = nil
            windowRefs[key] = nil
        }
        for store in stores where !store.profile.isPrivate && watches[ObjectIdentifier(store)] == nil {
            let watch = StoreWatch(store: store, hub: self)
            watches[ObjectIdentifier(store)] = watch
            if let manager = managers[store.profile] { watch.announce(to: manager) }
        }
    }

    fileprivate func tabsChanged(in watch: StoreWatch, opened: [BrowserTab], closed: [ExtensionTabRef]) {
        guard let store = watch.store else { return }
        for manager in managers(for: store) {
            for ref in closed { manager.controller.didCloseTab(ref, windowIsClosing: false) }
            for tab in opened { manager.controller.didOpenTab(ref(for: tab)) }
        }
        for ref in closed { if let id = ref.tabID { tabRefs[id] = nil } }
    }

    fileprivate func activated(_ tab: BrowserTab, previous: BrowserTab?, in store: TabStore) {
        for manager in managers(for: store) {
            manager.controller.didActivateTab(ref(for: tab), previousActiveTab: previous.map(ref(for:)))
            manager.actionRevision += 1
        }
    }

    fileprivate func changed(_ properties: WKWebExtension.TabChangedProperties, tab: BrowserTab, in store: TabStore) {
        for manager in managers(for: store) {
            manager.controller.didChangeTabProperties(properties, for: ref(for: tab))
        }
    }
}

/// Follows one window's tabs, selection and page changes for the hub.
@available(macOS 15.4, *)
@MainActor
private final class StoreWatch {
    weak var store: TabStore?
    let profile: BrowserProfile?
    let windowRef: ExtensionWindowRef
    var knownTabs: [UUID: ExtensionTabRef] = [:]
    private var lastSelected: BrowserTab?
    private var observers: [AnyCancellable] = []
    private var tabObservers: [UUID: AnyCancellable] = [:]
    private unowned let hub: ExtensionHub

    init(store: TabStore, hub: ExtensionHub) {
        self.store = store
        self.profile = store.profile
        self.hub = hub
        self.windowRef = hub.ref(for: store)
        for tab in store.tabs { track(tab) }
        lastSelected = store.selectedTab
        observers.append(store.$tabs.dropFirst().receive(on: RunLoop.main).sink { [weak self] tabs in
            self?.update(tabs)
        })
        observers.append(store.$selectedID.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in
            guard let self, let store = self.store, let tab = store.selectedTab, tab !== self.lastSelected else { return }
            let previous = self.lastSelected
            self.lastSelected = tab
            self.hub.activated(tab, previous: previous, in: store)
        })
    }

    /// Tells a newly made manager about this window and its tabs.
    func announce(to manager: ExtensionManager) {
        manager.controller.didOpenWindow(windowRef)
        guard let store else { return }
        for tab in store.tabs { manager.controller.didOpenTab(hub.ref(for: tab)) }
        if let tab = store.selectedTab {
            manager.controller.didActivateTab(hub.ref(for: tab), previousActiveTab: nil)
        }
    }

    private func track(_ tab: BrowserTab) {
        knownTabs[tab.id] = hub.ref(for: tab)
        let url = tab.$url.removeDuplicates().map { _ in WKWebExtension.TabChangedProperties.URL }.eraseToAnyPublisher()
        let title = tab.$title.removeDuplicates().map { _ in WKWebExtension.TabChangedProperties.title }.eraseToAnyPublisher()
        let loading = tab.$isLoading.removeDuplicates().map { _ in WKWebExtension.TabChangedProperties.loading }.eraseToAnyPublisher()
        let pinned = tab.$isPinned.removeDuplicates().map { _ in WKWebExtension.TabChangedProperties.pinned }.eraseToAnyPublisher()
        let muted = tab.$isAudioMuted.removeDuplicates().map { _ in WKWebExtension.TabChangedProperties.muted }.eraseToAnyPublisher()
        tabObservers[tab.id] = Publishers.MergeMany(url, title, loading, pinned, muted)
            .dropFirst(5)
            .receive(on: RunLoop.main)
            .sink { [weak self, weak tab] change in
                guard let self, let tab, let store = self.store else { return }
                self.hub.changed(change, tab: tab, in: store)
            }
    }

    private func update(_ tabs: [BrowserTab]) {
        let ids = Set(tabs.map(\.id))
        let closed = knownTabs.filter { !ids.contains($0.key) }
        for id in closed.keys { knownTabs[id] = nil; tabObservers[id] = nil }
        let opened = tabs.filter { knownTabs[$0.id] == nil }
        for tab in opened { track(tab) }
        if !opened.isEmpty || !closed.isEmpty {
            hub.tabsChanged(in: self, opened: opened, closed: Array(closed.values))
        }
    }
}

// MARK: - One profile's extensions

@available(macOS 15.4, *)
@MainActor
final class ExtensionManager: NSObject, ObservableObject, WKWebExtensionControllerDelegate {
    let profile: BrowserProfile
    let controller: WKWebExtensionController

    @Published private(set) var records: [ExtensionRecord] = []
    /// Parsed extensions, loaded or not, by record id.
    @Published private(set) var extensions: [String: WKWebExtension] = [:]
    /// Running extensions by record id.
    @Published private(set) var contexts: [String: WKWebExtensionContext] = [:]
    /// Why an extension couldn't be read or started, by record id.
    @Published private(set) var problems: [String: String] = [:]
    /// Safari extensions in apps on this Mac that aren't added yet.
    @Published private(set) var available: [URL] = []
    /// Bumped when a toolbar button's icon, badge or title may have changed.
    @Published var actionRevision = 0
    @Published private(set) var busy: String?

    private let fileURL: URL
    private var permissionObservers: [NSObjectProtocol] = []

    init(profile: BrowserProfile) {
        self.profile = profile
        let configuration: WKWebExtensionController.Configuration
        if profile == .personal {
            configuration = .default()
        } else if let id = profile.dataStoreIdentifier {
            configuration = WKWebExtensionController.Configuration(identifier: id)
        } else {
            configuration = .nonPersistent()
        }
        configuration.defaultWebsiteDataStore = profile.makeDataStore()
        controller = WKWebExtensionController(configuration: configuration)
        #if DEBUG
        // Scripted runs keep their extension list out of the person's profile.
        if DebugAutomation.script != nil {
            fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("ng-automation-extensions-\(profile.rawValue).json")
        } else {
            fileURL = profile.dataFile("extensions")
        }
        #else
        fileURL = profile.dataFile("extensions")
        #endif
        super.init()
        controller.delegate = self
        observePermissionChanges()
        records = Self.read(fileURL)
        Task { await loadAll() }
    }

    // MARK: Saved list

    private static func read(_ url: URL) -> [ExtensionRecord] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([ExtensionRecord].self, from: data)) ?? []
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(records) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    private func update(_ id: String, _ change: (inout ExtensionRecord) -> Void) {
        guard let i = records.firstIndex(where: { $0.id == id }) else { return }
        change(&records[i])
        save()
    }

    // MARK: Loading

    private func loadAll() async {
        for record in records {
            await prepare(record)
        }
        refreshAvailable()
    }

    private static func parse(_ source: ExtensionRecord.Source, path: String) async throws -> WKWebExtension {
        let url = URL(fileURLWithPath: path)
        switch source {
        case .safari:
            guard let bundle = Bundle(url: url) else { throw ExtensionError.message("The extension's app is no longer at \(path).") }
            return try await WKWebExtension(appExtensionBundle: bundle)
        case .folder:
            return try await WKWebExtension(resourceBaseURL: url)
        }
    }

    private func prepare(_ record: ExtensionRecord) async {
        do {
            let ext = try await Self.parse(record.source, path: record.path)
            extensions[record.id] = ext
            problems[record.id] = nil
            if record.enabled { start(record, ext) }
        } catch {
            problems[record.id] = Self.text(for: error)
        }
    }

    private func start(_ record: ExtensionRecord, _ ext: WKWebExtension) {
        guard contexts[record.id] == nil else { return }
        let context = WKWebExtensionContext(for: ext)
        context.uniqueIdentifier = record.id
        context.isInspectable = true
        context.inspectionName = ext.displayName
        for name in record.grantedPermissions {
            context.setPermissionStatus(.grantedExplicitly, for: WKWebExtension.Permission(rawValue: name))
        }
        for name in record.deniedPermissions {
            context.setPermissionStatus(.deniedExplicitly, for: WKWebExtension.Permission(rawValue: name))
        }
        for text in record.grantedPatterns {
            if let pattern = try? WKWebExtension.MatchPattern(string: text) {
                context.setPermissionStatus(.grantedExplicitly, for: pattern)
            }
        }
        for text in record.deniedPatterns {
            if let pattern = try? WKWebExtension.MatchPattern(string: text) {
                context.setPermissionStatus(.deniedExplicitly, for: pattern)
            }
        }
        do {
            try controller.load(context)
            contexts[record.id] = context
            // Start the background page or worker now, as Safari does, so runtime.onInstalled and
            // onStartup reach it and its toolbar badge is set before the first click.
            if ext.hasBackgroundContent {
                context.loadBackgroundContent { [weak self] error in
                    guard let error else { return }
                    MainActor.assumeIsolated { self?.problems[record.id] = Self.text(for: error) }
                }
            }
            problems[record.id] = context.errors.first.map(Self.text(for:))
        } catch {
            problems[record.id] = Self.text(for: error)
        }
        actionRevision += 1
    }

    private func stop(_ id: String) {
        guard let context = contexts[id] else { return }
        try? controller.unload(context)
        contexts[id] = nil
        actionRevision += 1
    }

    private static func text(for error: Error) -> String {
        if case ExtensionError.message(let text) = error { return text }
        return (error as NSError).localizedDescription
    }

    enum ExtensionError: Error { case message(String) }

    // MARK: Adding and removing

    /// Looks for Safari extensions in the apps on this Mac.
    func refreshAvailable() {
        let added = Set(records.filter { $0.source == .safari }.map { URL(fileURLWithPath: $0.path).standardizedFileURL.path })
        Task.detached(priority: .utility) {
            let found = ExtensionLibrary.safariExtensionBundles()
            await MainActor.run {
                self.available = found.filter { !added.contains($0.standardizedFileURL.path) }
            }
        }
    }

    func addSafariExtension(at appex: URL) async {
        await add(source: .safari, path: appex.path, origin: nil, folder: nil)
    }

    /// Load Unpacked: a folder with a manifest.json, or a .zip of one. Groyp Surfer is sandboxed and
    /// may not reach the chosen folder after a relaunch, so it keeps its own copy.
    func addUnpacked(at url: URL) async {
        busy = "Adding \(url.lastPathComponent)…"
        defer { busy = nil }
        let folder = ExtensionLibrary.storageFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try await Self.copyOrUnzip(url, to: folder)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            report("Couldn't read “\(url.lastPathComponent)”: \(Self.text(for: error))")
            return
        }
        guard let root = ExtensionLibrary.manifestRoot(in: folder) else {
            try? FileManager.default.removeItem(at: folder)
            report("“\(url.lastPathComponent)” has no manifest.json. Choose the extension's folder or a .zip of it.")
            return
        }
        await add(source: .folder, path: root.path, origin: url.path, folder: folder)
    }

    /// Copies a folder (or unpacks a .zip) into `folder`, off the main thread.
    private static func copyOrUnzip(_ source: URL, to folder: URL) async throws {
        try await Task.detached {
            let fm = FileManager.default
            try fm.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
            if source.pathExtension.lowercased() == "zip" {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                process.arguments = ["-x", "-k", source.path, folder.path]
                try process.run()
                process.waitUntilExit()
                if process.terminationStatus != 0 { throw ExtensionError.message("It isn't a readable .zip file.") }
            } else {
                try fm.copyItem(at: source, to: folder)
            }
        }.value
    }

    private func add(source: ExtensionRecord.Source, path: String, origin: String?, folder: URL?) async {
        let ext: WKWebExtension
        do {
            ext = try await Self.parse(source, path: path)
        } catch {
            if let folder { try? FileManager.default.removeItem(at: folder) }
            report("Couldn't add this extension: \(Self.text(for: error))")
            return
        }
        let name = ext.displayName ?? URL(fileURLWithPath: path).lastPathComponent
        let duplicate = source == .safari
            ? records.contains { $0.path == path }
            : records.contains { $0.origin != nil && $0.origin == origin }
        if duplicate {
            if let folder { try? FileManager.default.removeItem(at: folder) }
            report("“\(name)” is already added.")
            return
        }
        let permissions = ext.requestedPermissions.map(\.rawValue).sorted()
        let patterns = ext.requestedPermissionMatchPatterns.map(\.string).sorted()
        guard confirmAdd(name: name, permissions: permissions, patterns: patterns) else {
            if let folder { try? FileManager.default.removeItem(at: folder) }
            return
        }
        var record = ExtensionRecord(id: UUID().uuidString, source: source, path: path)
        record.origin = origin
        record.folder = folder?.path
        // As in Chrome, what the person approved in the prompt is granted at install.
        record.grantedPermissions = permissions
        record.grantedPatterns = patterns
        records.append(record)
        save()
        extensions[record.id] = ext
        start(record, ext)
        refreshAvailable()
    }

    func setEnabled(_ enabled: Bool, id: String) {
        update(id) { $0.enabled = enabled }
        if enabled {
            if let record = records.first(where: { $0.id == id }), let ext = extensions[id] { start(record, ext) }
        } else {
            stop(id)
        }
    }

    func setPinned(_ pinned: Bool, id: String) {
        update(id) { $0.pinned = pinned }
        actionRevision += 1
    }

    func remove(id: String) {
        guard let record = records.first(where: { $0.id == id }) else { return }
        if let context = contexts[id] {
            let types = WKWebExtensionController.allExtensionDataTypes
            controller.fetchDataRecord(ofTypes: types, for: context) { [controller] dataRecord in
                guard let dataRecord else { return }
                controller.removeData(ofTypes: types, from: [dataRecord]) { }
            }
        }
        stop(id)
        records.removeAll { $0.id == id }
        extensions[id] = nil
        problems[id] = nil
        save()
        if let folder = record.folder, folder.hasPrefix(ExtensionLibrary.storageFolder.path) {
            try? FileManager.default.removeItem(atPath: folder)
        }
        refreshAvailable()
    }

    /// Reads an unpacked extension again: from the folder it was loaded from when Groyp Surfer can
    /// still reach it (after editing its files), otherwise from Groyp Surfer's copy.
    func reload(id: String) {
        guard var record = records.first(where: { $0.id == id }) else { return }
        stop(id)
        extensions[id] = nil
        Task {
            if let origin = record.origin, let folder = record.folder,
               FileManager.default.isReadableFile(atPath: origin) {
                let fresh = URL(fileURLWithPath: folder + "-new", isDirectory: true)
                try? FileManager.default.removeItem(at: fresh)
                if (try? await Self.copyOrUnzip(URL(fileURLWithPath: origin), to: fresh)) != nil,
                   let root = ExtensionLibrary.manifestRoot(in: fresh) {
                    let relative = root.path.dropFirst(fresh.path.count)
                    try? FileManager.default.removeItem(atPath: folder)
                    try? FileManager.default.moveItem(at: fresh, to: URL(fileURLWithPath: folder))
                    record.path = folder + relative
                    update(id) { $0.path = record.path }
                } else {
                    try? FileManager.default.removeItem(at: fresh)
                }
            }
            await prepare(record)
        }
    }

    func openOptions(id: String) {
        guard let context = contexts[id], let url = context.optionsPageURL,
              let store = ExtensionHub.shared.focusedWindow(of: profile) else { return }
        _ = store.newTab(url: url, select: true, focusAddressBar: false)
    }

    /// Runs the extension's toolbar action for the selected tab: opens its popup or tells it about the click.
    func performAction(id: String, in store: TabStore) {
        guard let context = contexts[id] else { return }
        let tab = store.selectedTab.map { ExtensionHub.shared.ref(for: $0) }
        context.performAction(for: tab)
    }

    func action(id: String, tab: BrowserTab?) -> WKWebExtension.Action? {
        contexts[id]?.action(for: tab.map { ExtensionHub.shared.ref(for: $0) })
    }

    /// The person can see and use extension menu items (right-click) for this tab.
    func menuItems(for tab: BrowserTab) -> [NSMenuItem] {
        let ref = ExtensionHub.shared.ref(for: tab)
        return records.compactMap { contexts[$0.id] }.flatMap { $0.menuItems(for: ref) }
    }

    private func report(_ text: String) {
        ExtensionHub.shared.focusedWindow(of: profile)?.post(Notice(text: text, symbol: .puzzle, kind: .error))
    }

    // MARK: Permissions

    private func confirmAdd(name: String, permissions: [String], patterns: [String]) -> Bool {
        #if DEBUG
        if DebugAutomation.script != nil { return true }
        #endif
        let alert = NSAlert()
        alert.messageText = "Add “\(name)”?"
        var lines: [String] = []
        if let sites = ExtensionLibrary.siteSummary(patterns) { lines.append(sites) }
        lines += Array(Set(permissions.map(ExtensionLibrary.describe(permission:)))).sorted()
        alert.informativeText = lines.isEmpty
            ? "It doesn't ask for any special access."
            : "It can:\n• " + lines.joined(separator: "\n• ")
        alert.addButton(withTitle: "Add Extension")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func ask(_ title: String, lines: [String]) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = lines.isEmpty ? "" : "• " + lines.joined(separator: "\n• ")
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Don't Allow")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func name(of context: WKWebExtensionContext) -> String {
        context.webExtension.displayName ?? "This extension"
    }

    private func observePermissionChanges() {
        let names: [Notification.Name] = [
            WKWebExtensionContext.permissionsWereGrantedNotification,
            WKWebExtensionContext.permissionsWereDeniedNotification,
            WKWebExtensionContext.grantedPermissionsWereRemovedNotification,
            WKWebExtensionContext.deniedPermissionsWereRemovedNotification,
            WKWebExtensionContext.permissionMatchPatternsWereGrantedNotification,
            WKWebExtensionContext.permissionMatchPatternsWereDeniedNotification,
            WKWebExtensionContext.grantedPermissionMatchPatternsWereRemovedNotification,
            WKWebExtensionContext.deniedPermissionMatchPatternsWereRemovedNotification,
        ]
        for name in names {
            permissionObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, let context = note.object as? WKWebExtensionContext else { return }
                    self.remember(context)
                }
            })
        }
    }

    /// Saves a running extension's permissions so they survive a relaunch.
    private func remember(_ context: WKWebExtensionContext) {
        guard let id = contexts.first(where: { $0.value === context })?.key else { return }
        update(id) { record in
            record.grantedPermissions = context.grantedPermissions.keys.map(\.rawValue).sorted()
            record.deniedPermissions = context.deniedPermissions.keys.map(\.rawValue).sorted()
            record.grantedPatterns = context.grantedPermissionMatchPatterns.keys.map(\.string).sorted()
            record.deniedPatterns = context.deniedPermissionMatchPatterns.keys.map(\.string).sorted()
        }
    }

    // MARK: WKWebExtensionControllerDelegate

    func webExtensionController(_ controller: WKWebExtensionController,
                                openWindowsFor extensionContext: WKWebExtensionContext) -> [any WKWebExtensionWindow] {
        ExtensionHub.shared.windows(of: profile).map { ExtensionHub.shared.ref(for: $0) }
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                focusedWindowFor extensionContext: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        ExtensionHub.shared.focusedWindow(of: profile).map { ExtensionHub.shared.ref(for: $0) }
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                openNewTabUsing configuration: WKWebExtension.TabConfiguration,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
        let hub = ExtensionHub.shared
        guard let store = (configuration.window as? ExtensionWindowRef)?.store ?? hub.focusedWindow(of: profile) else {
            completionHandler(nil, ExtensionError.message("No window is open."))
            return
        }
        let tab = store.newTab(url: configuration.url, select: configuration.shouldBeActive, focusAddressBar: false)
        if configuration.shouldBePinned { store.togglePin(tab) }
        if configuration.shouldBeMuted { tab.setMuted(true) }
        completionHandler(hub.ref(for: tab), nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                openNewWindowUsing configuration: WKWebExtension.WindowConfiguration,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionWindow)?, (any Error)?) -> Void) {
        guard let app = AppModel.current else {
            completionHandler(nil, ExtensionError.message("Groyp Surfer isn't ready."))
            return
        }
        let before = Set(app.stores.map(ObjectIdentifier.init))
        let profile = configuration.shouldBePrivate ? BrowserProfile.private : self.profile
        app.openWindow(profile: profile, url: configuration.tabURLs.first)
        // SwiftUI builds the window on a later pass; hand it back once it exists.
        func find(_ attempt: Int) {
            if let store = app.stores.first(where: { !before.contains(ObjectIdentifier($0)) }) {
                for url in configuration.tabURLs.dropFirst() { _ = store.newTab(url: url, select: false, focusAddressBar: false) }
                completionHandler(store.profile.isPrivate ? nil : ExtensionHub.shared.ref(for: store), nil)
            } else if attempt < 20 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { find(attempt + 1) }
            } else {
                completionHandler(nil, nil)
            }
        }
        find(0)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                openOptionsPageFor extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any Error)?) -> Void) {
        guard let url = extensionContext.optionsPageURL, let store = ExtensionHub.shared.focusedWindow(of: profile) else {
            completionHandler(ExtensionError.message("This extension has no options page."))
            return
        }
        _ = store.newTab(url: url, select: true, focusAddressBar: false)
        completionHandler(nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                promptForPermissions permissions: Set<WKWebExtension.Permission>,
                                in tab: (any WKWebExtensionTab)?,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.Permission>, Date?) -> Void) {
        let lines = Array(Set(permissions.map { ExtensionLibrary.describe(permission: $0.rawValue) })).sorted()
        let allowed = ask("Allow “\(name(of: extensionContext))” to do more?", lines: lines)
        completionHandler(allowed ? permissions : [], nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                promptForPermissionToAccess urls: Set<URL>,
                                in tab: (any WKWebExtensionTab)?,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<URL>, Date?) -> Void) {
        let hosts = Array(Set(urls.compactMap { $0.host() })).sorted()
        let allowed = ask("Allow “\(name(of: extensionContext))” to read and change data on these sites?", lines: hosts)
        completionHandler(allowed ? urls : [], nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                promptForPermissionMatchPatterns matchPatterns: Set<WKWebExtension.MatchPattern>,
                                in tab: (any WKWebExtensionTab)?,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.MatchPattern>, Date?) -> Void) {
        let sites = Array(Set(matchPatterns.map { ExtensionLibrary.describe(pattern: $0.string) })).sorted()
        let allowed = ask("Allow “\(name(of: extensionContext))” to read and change data on these sites?", lines: sites)
        completionHandler(allowed ? matchPatterns : [], nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, didUpdate action: WKWebExtension.Action,
                                forExtensionContext context: WKWebExtensionContext) {
        actionRevision += 1
    }

    func webExtensionController(_ controller: WKWebExtensionController, presentActionPopup action: WKWebExtension.Action,
                                for context: WKWebExtensionContext,
                                completionHandler: @escaping ((any Error)?) -> Void) {
        let store = ExtensionHub.shared.focusedWindow(of: profile)
        guard let window = store?.window else {
            completionHandler(ExtensionError.message("No window is open."))
            return
        }
        ExtensionPopup.shared.present(action, in: window)
        completionHandler(nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, sendMessage message: Any,
                                toApplicationWithIdentifier applicationIdentifier: String?,
                                for extensionContext: WKWebExtensionContext,
                                replyHandler: @escaping (Any?, (any Error)?) -> Void) {
        replyHandler(nil, ExtensionError.message("Groyp Surfer can't talk to an extension's Mac app."))
    }

    func webExtensionController(_ controller: WKWebExtensionController, connectUsing port: WKWebExtension.MessagePort,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any Error)?) -> Void) {
        completionHandler(ExtensionError.message("Groyp Surfer can't talk to an extension's Mac app."))
    }
}

// MARK: - Tabs and windows for WebKit

/// A Groyp Surfer tab as WebKit's extension APIs (`browser.tabs`) see it.
@available(macOS 15.4, *)
@MainActor
final class ExtensionTabRef: NSObject, WKWebExtensionTab {
    weak var tab: BrowserTab?
    let tabID: UUID?

    init(tab: BrowserTab) {
        self.tab = tab
        self.tabID = tab.id
    }

    private var store: TabStore? { tab.flatMap { ExtensionHub.shared.store(containing: $0) } }
    private static func gone() -> Error { ExtensionManager.ExtensionError.message("The tab is closed.") }

    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        store.map { ExtensionHub.shared.ref(for: $0) }
    }

    func indexInWindow(for context: WKWebExtensionContext) -> Int {
        guard let tab, let store else { return NSNotFound }
        return store.tabs.firstIndex { $0 === tab } ?? NSNotFound
    }

    func webView(for context: WKWebExtensionContext) -> WKWebView? {
        guard let tab, tab.internalPage == nil else { return nil }
        return tab.webView
    }

    func title(for context: WKWebExtensionContext) -> String? { tab?.displayTitle }
    func url(for context: WKWebExtensionContext) -> URL? { tab?.internalPage?.url ?? tab?.url }
    func pendingURL(for context: WKWebExtensionContext) -> URL? { tab?.pendingURL ?? tab?.requestedURL }
    func isLoadingComplete(for context: WKWebExtensionContext) -> Bool { !(tab?.isLoading ?? false) }
    func isPinned(for context: WKWebExtensionContext) -> Bool { tab?.isPinned ?? false }
    func isMuted(for context: WKWebExtensionContext) -> Bool { tab?.isAudioMuted ?? false }
    func isPlayingAudio(for context: WKWebExtensionContext) -> Bool { tab?.isAudible ?? false }
    func isReaderModeAvailable(for context: WKWebExtensionContext) -> Bool { tab?.readerAvailable ?? false }
    func isReaderModeActive(for context: WKWebExtensionContext) -> Bool { tab?.readerArticle != nil }
    func size(for context: WKWebExtensionContext) -> CGSize { tab?.webView.bounds.size ?? .zero }
    func zoomFactor(for context: WKWebExtensionContext) -> Double { Double(tab?.webView.pageZoom ?? 1) }

    func isSelected(for context: WKWebExtensionContext) -> Bool {
        guard let tab, let store else { return false }
        return store.selectedID == tab.id
    }

    func shouldGrantPermissionsOnUserGesture(for context: WKWebExtensionContext) -> Bool { true }

    func activate(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        guard let tab, let store else { return completionHandler(Self.gone()) }
        store.select(tab)
        store.window?.makeKeyAndOrderFront(nil)
        completionHandler(nil)
    }

    func setSelected(_ selected: Bool, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        guard let tab, let store else { return completionHandler(Self.gone()) }
        if selected { store.select(tab) }
        completionHandler(nil)
    }

    func setPinned(_ pinned: Bool, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        guard let tab, let store else { return completionHandler(Self.gone()) }
        if tab.isPinned != pinned { store.togglePin(tab) }
        completionHandler(nil)
    }

    func setMuted(_ muted: Bool, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        guard let tab else { return completionHandler(Self.gone()) }
        tab.setMuted(muted)
        completionHandler(nil)
    }

    func setZoomFactor(_ zoomFactor: Double, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        guard let tab else { return completionHandler(Self.gone()) }
        tab.setZoom(CGFloat(zoomFactor))
        completionHandler(nil)
    }

    func loadURL(_ url: URL, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        guard let tab else { return completionHandler(Self.gone()) }
        tab.load(url)
        completionHandler(nil)
    }

    func reload(fromOrigin: Bool, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        guard let tab else { return completionHandler(Self.gone()) }
        tab.reload()
        completionHandler(nil)
    }

    func goBack(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        guard let tab else { return completionHandler(Self.gone()) }
        tab.goBack()
        completionHandler(nil)
    }

    func goForward(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        guard let tab else { return completionHandler(Self.gone()) }
        tab.goForward()
        completionHandler(nil)
    }

    func close(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        guard let tab, let store else { return completionHandler(Self.gone()) }
        store.closeTab(tab)
        completionHandler(nil)
    }

    func duplicate(using configuration: WKWebExtension.TabConfiguration, for context: WKWebExtensionContext,
                   completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
        guard let tab, let store, let url = tab.url else { return completionHandler(nil, Self.gone()) }
        let copy = store.newTab(url: url, select: configuration.shouldBeActive, after: tab, focusAddressBar: false)
        completionHandler(ExtensionHub.shared.ref(for: copy), nil)
    }

    func takeSnapshot(using configuration: WKSnapshotConfiguration, for context: WKWebExtensionContext,
                      completionHandler: @escaping (NSImage?, (any Error)?) -> Void) {
        guard let tab else { return completionHandler(nil, Self.gone()) }
        tab.webView.takeSnapshot(with: configuration) { image, error in completionHandler(image, error) }
    }
}

/// A Groyp Surfer window as WebKit's extension APIs (`browser.windows`) see it.
@available(macOS 15.4, *)
@MainActor
final class ExtensionWindowRef: NSObject, WKWebExtensionWindow {
    weak var store: TabStore?

    init(store: TabStore) { self.store = store }

    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] {
        (store?.tabs ?? []).map { ExtensionHub.shared.ref(for: $0) }
    }

    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? {
        store?.selectedTab.map { ExtensionHub.shared.ref(for: $0) }
    }

    func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType { .normal }

    func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState {
        guard let window = store?.window else { return .normal }
        if window.isMiniaturized { return .minimized }
        if window.styleMask.contains(.fullScreen) { return .fullscreen }
        if window.isZoomed { return .maximized }
        return .normal
    }

    func setWindowState(_ state: WKWebExtension.WindowState, for context: WKWebExtensionContext,
                        completionHandler: @escaping ((any Error)?) -> Void) {
        guard let window = store?.window else { return completionHandler(nil) }
        switch state {
        case .minimized: window.miniaturize(nil)
        case .maximized: if !window.isZoomed { window.zoom(nil) }
        case .fullscreen: if !window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
        default:
            if window.isMiniaturized { window.deminiaturize(nil) }
            if window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
        }
        completionHandler(nil)
    }

    func isPrivate(for context: WKWebExtensionContext) -> Bool { store?.profile.isPrivate ?? false }

    func frame(for context: WKWebExtensionContext) -> CGRect { store?.window?.frame ?? .null }

    func screenFrame(for context: WKWebExtensionContext) -> CGRect {
        store?.window?.screen?.frame ?? NSScreen.main?.frame ?? .null
    }

    func setFrame(_ frame: CGRect, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        store?.window?.setFrame(frame, display: true)
        completionHandler(nil)
    }

    func focus(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        store?.window?.makeKeyAndOrderFront(nil)
        completionHandler(nil)
    }

    func close(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        store?.window?.performClose(nil)
        completionHandler(nil)
    }
}
