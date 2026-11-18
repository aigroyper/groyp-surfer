import AppKit
import UserNotifications
import WebKit

// Tab watches: "tell me when Nick goes live". A watch re-reads one tab on a timer (reloading it when
// nobody is looking at it), compares the page's text with the last check, and asks a model only when
// the text changed. The model has no tools and answers YES or NO (the bridge's `judge` request), so a
// page can't make it do anything; at most it can make a notification show. Watches are kept in memory
// for this launch only and never leave the Mac unless the person chose a cloud model for them.

/// Which model judges a watch's checks.
struct WatchJudge: Equatable {
    var backend: String
    var model: String

    var isLocal: Bool { backend == "local" }

    var label: String {
        switch backend {
        case "local": model.isEmpty ? "Local model" : model
        case "claude": model.isEmpty ? "Claude" : "Claude \(model.capitalized)"
        case "grok": model.isEmpty ? "Grok" : model
        default: backend.capitalized
        }
    }

    /// Backends the bridge's judge request supports.
    static let backends: Set<String> = ["local", "claude", "grok"]

    /// The local model, when one is named in Settings.
    @MainActor static func local(_ settings: BrowserSettings) -> WatchJudge? {
        let name = settings.assistantLocalModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : WatchJudge(backend: "local", model: name)
    }

    /// The chat's own model, when it can judge a watch.
    @MainActor static func chat(_ settings: BrowserSettings) -> WatchJudge? {
        switch settings.assistantBackend {
        case "local": local(settings)
        case "claude": WatchJudge(backend: "claude", model: settings.assistantClaudeModel)
        case "grok": WatchJudge(backend: "grok", model: settings.assistantGrokModel)
        default: nil
        }
    }

    /// Settings → Assistant → "Check watches with a local model" decides; the chat's model is the fallback.
    @MainActor static func preferred(_ settings: BrowserSettings) -> WatchJudge? {
        if settings.watchUsesLocal, let local = local(settings) { return local }
        return chat(settings) ?? local(settings)
    }
}

/// Pure text comparison for watches. Lines are compared as multisets, so a line moving doesn't count.
enum WatchDiff {
    struct Change: Equatable {
        var added: [String] = []
        var removed: [String] = []
        /// Every changed line differs from a removed one only in its digits (a viewer count, a clock).
        var numbersOnly = false
        var isEmpty: Bool { added.isEmpty && removed.isEmpty }
    }

    /// Non-empty lines with runs of spaces folded, and the page's own furniture skipped.
    static func lines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).compactMap { raw in
            let line = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return line.isEmpty ? nil : line
        }
    }

    /// A line with every digit run replaced, so "1,204 viewers" and "1,311 viewers" match.
    static func shape(_ line: String) -> String {
        line.replacingOccurrences(of: "[0-9][0-9.,:]*", with: "#", options: .regularExpression)
    }

    static func compare(old: [String], new: [String]) -> Change {
        var counts: [String: Int] = [:]
        for line in old { counts[line, default: 0] += 1 }
        var added: [String] = []
        for line in new {
            if let n = counts[line], n > 0 { counts[line] = n - 1 } else { added.append(line) }
        }
        let removed = old.filter { line in
            guard let n = counts[line], n > 0 else { return false }
            counts[line] = n - 1
            return true
        }
        var change = Change(added: added, removed: removed)
        if !change.isEmpty {
            change.numbersOnly = added.map(shape).sorted() == removed.map(shape).sorted()
        }
        return change
    }

    /// The condition is about a number (a price, a count, a time), so number-only changes are checked too.
    static func numbersMatter(_ condition: String) -> Bool {
        let text = condition.lowercased()
        if text.rangeOfCharacter(from: .decimalDigits) != nil { return true }
        let words = ["price", "$", "€", "£", "cost", "below", "above", "under", "over", "less", "more", "cheaper",
                     "drop", "rise", "count", "number", "score", "viewers", "followers", "stock", "percent", "%",
                     "time", "minutes", "hours", "temperature", "reaches", "hits"]
        return words.contains { text.contains($0) }
    }

    /// "+ line" / "- line", capped, for the model.
    static func summary(_ change: Change, limit: Int = 3_000) -> String {
        var out = ""
        for line in change.removed.map({ "- " + $0 }) + change.added.map({ "+ " + $0 }) {
            if out.count + line.count > limit { out += "[…]"; break }
            out += line + "\n"
        }
        return out
    }
}

@MainActor
final class TabWatch: ObservableObject, Identifiable {
    enum State: Equatable {
        case waiting
        case checking
        case asking
        case matched
        case stopped
        case tabClosed
    }

    let id = UUID()
    let tabID: UUID
    /// What the person is waiting for, in the assistant's words: "Nick is live on kick.com/nick".
    let condition: String
    /// The notification's title: "Nick is live".
    let title: String
    let created = Date()
    @Published var minutes: Double { didSet { if minutes != oldValue { reschedule() } } }
    @Published var opensTab: Bool
    @Published var judge: WatchJudge?
    @Published fileprivate(set) var state: State = .waiting
    @Published fileprivate(set) var host: String
    @Published fileprivate(set) var lastChecked: Date?
    @Published fileprivate(set) var checks = 0
    @Published fileprivate(set) var modelCalls = 0
    /// The latest result, as a short line: "No change", "Only numbers changed", "Asked qwen3.5:2b: no".
    @Published fileprivate(set) var detail = "Starting"
    @Published fileprivate(set) var matchedAt: Date?
    @Published fileprivate(set) var matchNote = ""
    fileprivate var baseline: [String]?
    fileprivate var loop: Task<Void, Never>?
    fileprivate weak var center: TabWatches?

    init(tabID: UUID, condition: String, title: String, minutes: Double, opensTab: Bool, judge: WatchJudge?, host: String) {
        self.tabID = tabID
        self.condition = condition
        self.title = title
        self.minutes = minutes
        self.opensTab = opensTab
        self.judge = judge
        self.host = host
    }

    var isActive: Bool { state != .matched && state != .stopped && state != .tabClosed }

    /// "every minute", "every 5 min", "every 30 s".
    var intervalText: String { Self.intervalText(minutes) }

    nonisolated static func intervalText(_ minutes: Double) -> String {
        if minutes < 1 { return "every \(Int((minutes * 60).rounded())) s" }
        if minutes == 1 { return "every minute" }
        if minutes >= 60, minutes.truncatingRemainder(dividingBy: 60) == 0 {
            let hours = Int(minutes / 60)
            return hours == 1 ? "every hour" : "every \(hours) hours"
        }
        return "every \(Int(minutes.rounded())) min"
    }

    fileprivate func reschedule() {
        guard isActive, loop != nil else { return }
        center?.schedule(self, firstCheckIn: minutes * 60)
    }

    func json() -> [String: Any] {
        var out: [String: Any] = [
            "id": id.uuidString, "tab": tabID.uuidString, "condition": condition, "title": title,
            "every_minutes": minutes, "site": host, "state": "\(state)", "checks": checks,
            "model_calls": modelCalls, "detail": detail, "model": judge?.label ?? "none", "open_tab": opensTab,
        ]
        if let matchedAt { out["matched_at"] = ISO8601DateFormatter().string(from: matchedAt) }
        return out
    }
}

/// Every watch in the app. Windows come and go; a watch finds its tab by id in any window.
@MainActor
final class TabWatches: ObservableObject {
    static let shared = TabWatches()

    @Published private(set) var watches: [TabWatch] = []
    weak var app: AppModel?
    /// Reads and asks run through these; tests replace them.
    var readPage: (BrowserTab, TabStore) async -> String? = TabWatches.pageText
    var ask: (TabWatch, [String: Any], TabStore) async -> [String: Any] = { _, request, store in
        await store.assistant.judge(request)
    }
    var notify: (TabWatch, String) -> Void = { watch, body in WatchNotifier.shared.post(watch, body: body) }
    /// Reloads the tab before a read. Tests skip it.
    var refreshTab: ((BrowserTab, TabStore) async -> Void)?
    /// Windows to look for a watch's tab in. Tests list their own store.
    var windows: (() -> [TabStore])?

    static let minMinutes = 0.5
    static let maxMinutes = 1_440.0
    /// Choices offered in a watch's menu.
    static let intervalChoices: [Double] = [0.5, 1, 2, 5, 10, 15, 30, 60]

    var active: [TabWatch] { watches.filter(\.isActive) }

    func watches(on tabID: UUID) -> [TabWatch] { watches.filter { $0.tabID == tabID && $0.isActive } }
    func isWatching(_ tabID: UUID) -> Bool { watches.contains { $0.tabID == tabID && $0.isActive } }

    @discardableResult
    func start(tab: BrowserTab, store: TabStore, condition: String, title: String, minutes: Double?,
               opensTab: Bool?, judge: WatchJudge?, autoCheck: Bool = true) -> TabWatch {
        if app == nil { app = store.app }
        let every = min(max(minutes ?? store.settings.watchMinutes, Self.minMinutes), Self.maxMinutes)
        let watch = TabWatch(tabID: tab.id, condition: condition, title: title, minutes: every,
                             opensTab: opensTab ?? store.settings.watchOpensTab, judge: judge,
                             host: AgentPermission.host(of: tab.url ?? tab.displayURL))
        watch.center = self
        watches.append(watch)
        WatchNotifier.shared.prepare()
        if autoCheck { schedule(watch, firstCheckIn: 1) }
        return watch
    }

    func stop(_ watch: TabWatch) {
        watch.loop?.cancel()
        watch.loop = nil
        if watch.isActive {
            watch.state = .stopped
            watch.detail = "Stopped"
        }
        objectWillChange.send()
    }

    func stopAll(on tabID: UUID) {
        for watch in watches(on: tabID) { stop(watch) }
    }

    /// Takes a finished or stopped watch off the list.
    func dismiss(_ watch: TabWatch) {
        stop(watch)
        watches.removeAll { $0.id == watch.id }
    }

    func watch(id: String) -> TabWatch? {
        let needle = id.uppercased()
        return watches.first { $0.id.uuidString == needle } ?? watches.first { $0.id.uuidString.hasPrefix(needle) && !needle.isEmpty }
    }

    /// The tab closed: its watches end.
    func tabClosed(_ tabID: UUID) {
        for watch in watches(on: tabID) {
            watch.loop?.cancel()
            watch.loop = nil
            watch.state = .tabClosed
            watch.detail = "The tab was closed"
        }
    }

    /// Runs the check now, without waiting for the timer.
    func checkNow(_ watch: TabWatch) {
        guard watch.isActive else { return }
        schedule(watch, firstCheckIn: 0)
    }

    fileprivate func schedule(_ watch: TabWatch, firstCheckIn delay: Double) {
        watch.loop?.cancel()
        watch.loop = Task { [weak self, weak watch] in
            var wait = delay
            while !Task.isCancelled {
                if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
                guard !Task.isCancelled, let self, let watch, watch.isActive else { return }
                await self.check(watch)
                wait = watch.minutes * 60
            }
        }
    }

    /// The window and tab a watch is on.
    func locate(_ tabID: UUID) -> (TabStore, BrowserTab)? {
        for store in windows?() ?? app?.stores ?? [] {
            if let tab = store.tabs.first(where: { $0.id == tabID }) { return (store, tab) }
        }
        return nil
    }

    /// One check: reload (unless the person is looking at the tab), read, compare, maybe ask.
    func check(_ watch: TabWatch) async {
        guard let (store, tab) = locate(watch.tabID) else {
            tabClosed(watch.tabID)
            if watch.isActive {
                watch.state = .tabClosed
                watch.detail = "The tab was closed"
            }
            return
        }
        watch.state = .checking
        watch.host = AgentPermission.host(of: tab.url ?? tab.displayURL)
        if AgentPermission.isBlocked(watch.host, by: store.settings.assistantBlockedSites) {
            watch.detail = "Paused: the assistant may not read \(watch.host)"
            watch.state = .waiting
            return
        }
        if let refreshTab { await refreshTab(tab, store) } else { await refresh(tab, store: store) }
        guard watch.isActive else { return }
        guard let text = await readPage(tab, store), !text.isEmpty else {
            watch.checks += 1
            watch.lastChecked = Date()
            watch.detail = "Couldn't read the page"
            watch.state = .waiting
            return
        }
        guard watch.isActive else { return }
        watch.checks += 1
        watch.lastChecked = Date()
        let lines = WatchDiff.lines(text)
        var changes = ""
        if let baseline = watch.baseline {
            let change = WatchDiff.compare(old: baseline, new: lines)
            if change.isEmpty {
                watch.detail = "No change"
                watch.state = .waiting
                return
            }
            if change.numbersOnly && !WatchDiff.numbersMatter(watch.condition) {
                watch.baseline = lines
                watch.detail = "Only numbers changed"
                watch.state = .waiting
                return
            }
            changes = WatchDiff.summary(change)
        }
        guard let judge = watch.judge else {
            watch.detail = "Choose a model for this watch"
            watch.state = .waiting
            return
        }
        watch.state = .asking
        watch.detail = "Asking \(judge.label)…"
        var request: [String: Any] = [
            "backend": judge.backend, "model": judge.model, "condition": watch.condition,
            "title": tab.title, "url": (tab.url ?? tab.displayURL)?.absoluteString ?? "",
            "page": String(text.prefix(6_000)), "changes": changes,
        ]
        if judge.isLocal {
            request["endpoint"] = store.settings.assistantLocalURL
            request["key"] = store.settings.assistantLocalKey
            request["unload"] = store.settings.assistantLocalUnload
        }
        let answer = await ask(watch, request, store)
        guard watch.isActive else { return }
        watch.modelCalls += 1
        let error = answer["error"] as? String ?? ""
        guard error.isEmpty, let matched = answer["matched"] as? Bool else {
            watch.detail = "Couldn't ask \(judge.label): " + (error.isEmpty ? "no answer" : error)
            watch.state = .waiting
            return
        }
        let note = Self.clean(answer["note"] as? String ?? "")
        if matched {
            watch.loop?.cancel()
            watch.loop = nil
            watch.state = .matched
            watch.matchedAt = Date()
            watch.matchNote = note
            watch.detail = note.isEmpty ? "It happened" : note
            happened(watch, store: store)
        } else {
            watch.baseline = lines
            watch.detail = note.isEmpty ? "Not yet" : "Not yet: \(note)"
            watch.state = .waiting
        }
    }

    /// Reloads the tab and waits for it, unless the person is looking at it or it is playing sound:
    /// then the page is only read again, so nothing they are watching restarts.
    private func refresh(_ tab: BrowserTab, store: TabStore) async {
        let inFront = store.isShowing(tab) && NSApp.isActive && store.window?.isKeyWindow == true
        let playing = tab.isAudible && !tab.isAudioMuted
        guard !inFront, !playing, !tab.isLoading, tab.internalPage == nil else { return }
        if tab.isAsleep || tab.pendingURL != nil {
            tab.wakeForWatch()
        } else {
            tab.reload()
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
        let start = Date()
        while Date().timeIntervalSince(start) < 20, tab.isLoading || !tab.mainFramePainted {
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        // Pages that fill in after load (a live badge, a feed) need a moment.
        try? await Task.sleep(nanoseconds: 2_500_000_000)
    }

    private static func pageText(_ tab: BrowserTab, _ store: TabStore) async -> String? {
        let result = await AgentFrames.markdown(tab.webView, maxChars: 20_000, ref: "", all: true, links: false,
                                                blocked: store.settings.assistantBlockedSites)
        guard result["ok"] as? Bool == true else { return nil }
        return result["view"] as? String
    }

    /// The model's note goes in a notification: one line, no links, short.
    nonisolated static func clean(_ note: String) -> String {
        let plain = note.replacingOccurrences(of: "https?://\\S+", with: "", options: .regularExpression)
        let line = plain.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return String(line.prefix(120))
    }

    private func happened(_ watch: TabWatch, store: TabStore) {
        let site = watch.host.isEmpty ? "" : " · \(watch.host)"
        let body = (watch.matchNote.isEmpty || watch.matchNote == watch.title ? "" : watch.matchNote) + site
        notify(watch, body.hasPrefix(" · ") ? String(body.dropFirst(3)) : body)
        store.post(Notice(text: watch.title, symbol: .eye, kind: .info, actionTitle: "Show",
                          action: { [weak self, weak watch] in if let watch { self?.reveal(watch) } }))
        if watch.opensTab { reveal(watch) }
    }

    /// Brings the watch's tab forward: its window in front, the tab selected.
    func reveal(_ watch: TabWatch) {
        guard let (store, tab) = locate(watch.tabID) else { return }
        NSApp.activate(ignoringOtherApps: true)
        store.window?.makeKeyAndOrderFront(nil)
        store.select(tab)
    }

    func reveal(id: String) {
        if let watch = watch(id: id) { reveal(watch) }
    }
}

/// macOS notifications for watches. Clicking one shows the watch's tab.
final class WatchNotifier: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = WatchNotifier()
    private var prepared = false

    /// Becomes the notification delegate and asks for permission once, when the first watch starts.
    @MainActor func prepare() {
        guard !prepared, !Self.isTesting else { return }
        prepared = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    @MainActor func post(_ watch: TabWatch, body: String) {
        guard !Self.isTesting else { return }
        prepare()
        let content = UNMutableNotificationContent()
        content.title = watch.title
        content.body = body
        content.sound = .default
        content.userInfo = ["parallaxWatch": watch.id.uuidString]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: watch.id.uuidString, content: content, trigger: nil))
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let id = response.notification.request.content.userInfo["parallaxWatch"] as? String ?? ""
        Task { @MainActor in
            TabWatches.shared.reveal(id: id)
            completionHandler()
        }
    }

    private static var isTesting: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
}
