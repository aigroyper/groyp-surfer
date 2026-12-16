import WebKit
import os

private let rulesLog = Logger(subsystem: "GroypSurfer", category: "FilterLists")

/// Builds Safari content-blocker JSON with `JSONSerialization`, so no rule is hand-escaped.
enum ContentRules {
    typealias Rule = [String: Any]

    /// Blocks URLs matching `filter` (a regular expression) on pages of the listed domains.
    static func block(_ filter: String, ifDomain domains: [String]) -> Rule {
        ["trigger": ["url-filter": filter, "if-domain": domains], "action": ["type": "block"]]
    }

    /// Blocks URLs matching `filter` when the top-level page URL matches one of `topURLs`.
    static func block(_ filter: String, ifTopURL topURLs: [String]) -> Rule {
        ["trigger": ["url-filter": filter, "if-top-url": topURLs], "action": ["type": "block"]]
    }

    /// `text` with its dots escaped, the only metacharacter these host and path strings contain.
    /// WebKit's content-blocker regex is a small subset, so nothing else is escaped.
    static func literal(_ text: String) -> String {
        text.replacingOccurrences(of: ".", with: "\\.")
    }

    static func json(_ rules: [Rule]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys])) ?? Data("[]".utf8)
        return String(data: data, encoding: .utf8) ?? "[]"
    }
}

/// Compiles Safari content-rule lists and installs the ones that are turned on.
/// One installer owns a controller's rule lists, so YouTube and Prime Video don't wipe each other.
/// Compiled lists are shared by every window.
///
/// Two kinds of list:
/// - Small built-in lists (`update(identifier:json:)`), compiled once per process. Their names
///   don't change when an app update changes their rules, so a stored copy is never trusted.
/// - Groups of large lists (`updateGroup`), the downloaded filter lists. Compiling those takes
///   seconds, so each is named by a digest of everything that went into it, looked up in
///   WebKit's store first, and compiled only when missing. A group's previous lists stay
///   installed until all the new ones are ready, and names no window uses any more are removed.
@MainActor
final class AdBlockRules {
    private weak var controller: WKUserContentController?
    private var wanted: [String: String] = [:]
    /// Lists installed only while a group isn't: the built-in tracker list until the
    /// downloaded filter lists are ready. Identifier → group.
    private var fallbacks: [String: String] = [:]
    private var groups: [String: GroupState] = [:]
    private var idleWaiters: [() -> Void] = []

    private static var compiled: [String: WKContentRuleList] = [:]
    private static var compiling: [String: [AdBlockRules]] = [:]
    /// Run once a list is installed (or failed to compile), such as a reload after a site exception changes.
    private static var readyWaiters: [String: [() -> Void]] = [:]
    /// Groups being looked up or compiled, by group and key, shared so two windows wait on one compile.
    private static var loading: [String: Task<[String], Error>] = [:]
    private static let live = NSHashTable<AdBlockRules>.weakObjects()

    private struct GroupState {
        /// The key asked for, and the one whose lists are installed now.
        var target: String
        var active: String?
        var identifiers: [String] = []
        var failed = false
    }

    init() {
        Self.live.add(self)
    }

    /// Calls `block` once `identifier` is compiled and installed; right away if it already is.
    func whenReady(_ identifier: String, _ block: @escaping () -> Void) {
        if Self.compiled[identifier] != nil || Self.compiling[identifier] == nil {
            block()
        } else {
            Self.readyWaiters[identifier, default: []].append(block)
        }
    }

    /// Calls `block` once nothing this installer wants is still compiling.
    func whenIdle(_ block: @escaping () -> Void) {
        if isIdle { block() } else { idleWaiters.append(block) }
    }

    private var isIdle: Bool {
        !wanted.keys.contains { Self.compiling[$0] != nil }
            && !groups.values.contains { $0.active != $0.target && !$0.failed }
    }

    private func flushIdleWaiters() {
        guard isIdle, !idleWaiters.isEmpty else { return }
        let waiting = idleWaiters
        idleWaiters = []
        waiting.forEach { $0() }
    }

    /// `json == nil` removes that list. Compiles each list once per process. With `fallbackFor`,
    /// the list is installed only while that group has no lists in place.
    func update(identifier: String, json: String?, controller: WKUserContentController, fallbackFor group: String? = nil) {
        self.controller = controller
        if let json { wanted[identifier] = json } else { wanted.removeValue(forKey: identifier) }
        if let group, json != nil { fallbacks[identifier] = group } else { fallbacks.removeValue(forKey: identifier) }
        install()
        if let json { compile(identifier: identifier, json: json) }
    }

    /// Whether `group` has lists installed now (possibly older ones while new ones compile).
    func hasInstalled(_ group: String) -> Bool {
        groups[group]?.active != nil
    }

    /// The group's state for Settings: installed lists and a failure, if the last compile failed.
    func groupInfo(_ group: String) -> (identifiers: [String], failed: Bool)? {
        groups[group].map { ($0.identifiers, $0.failed) }
    }

    private func install() {
        guard let controller else { return }
        controller.removeAllContentRuleLists()
        for (identifier, list) in Self.compiled where wanted[identifier] != nil {
            if let group = fallbacks[identifier], hasInstalled(group) { continue }
            controller.add(list)
        }
        for state in groups.values where state.active != nil {
            for identifier in state.identifiers {
                if let list = Self.compiled[identifier] { controller.add(list) }
            }
        }
    }

    private func compile(identifier: String, json: String) {
        guard Self.compiled[identifier] == nil else { return }
        if Self.compiling[identifier] != nil {
            Self.compiling[identifier]?.append(self)
            return
        }
        guard let store = WKContentRuleListStore.default() else { return }
        Self.compiling[identifier] = [self]
        store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: json) { list, _ in
            Task { @MainActor in
                let waiting = Self.compiling.removeValue(forKey: identifier) ?? []
                let ready = Self.readyWaiters.removeValue(forKey: identifier) ?? []
                if let list {
                    Self.compiled[identifier] = list
                }
                waiting.forEach { $0.install(); $0.flushIdleWaiters() }
                ready.forEach { $0() }
            }
        }
    }

    // MARK: Groups of large lists

    /// Installs the lists named `group.key.N-of-M.rules`. `key` must change whenever their
    /// content would (a digest of the inputs); nil removes the group. `build` makes the JSON
    /// and rule count for each list and only runs when the store doesn't already hold them; it runs off the
    /// main thread. `onReady` gets the rule count once they are installed, or the error.
    func updateGroup(_ group: String, key: String?, controller: WKUserContentController,
                     build: @escaping @Sendable () throws -> [(json: String, rules: Int)],
                     onReady: @escaping (Result<Int, Error>) -> Void = { _ in }) {
        self.controller = controller
        guard let key else {
            if groups.removeValue(forKey: group) != nil { install() }
            flushIdleWaiters()
            return
        }
        if groups[group]?.target == key { return }
        let previous = groups[group]?.target
        if groups[group] == nil { groups[group] = GroupState(target: key) } else { groups[group]?.target = key }
        // Several switches flipped in a row: only the last set of lists is worth compiling.
        if let previous, previous != groups[group]?.active,
           !Self.live.allObjects.contains(where: { $0.groups[group]?.target == previous }) {
            Self.loading[group + "." + previous]?.cancel()
        }
        groups[group]?.failed = false
        let loadingKey = group + "." + key
        let task: Task<[String], Error>
        if let running = Self.loading[loadingKey] {
            task = running
        } else {
            task = Task { @MainActor in try await Self.loadGroup(group: group, key: key, build: build) }
            Self.loading[loadingKey] = task
        }
        Task { @MainActor [weak self] in
            let result: Result<[String], Error>
            do { result = .success(try await task.value) } catch { result = .failure(error) }
            Self.loading.removeValue(forKey: loadingKey)
            guard let self, self.groups[group]?.target == key else { return }
            switch result {
            case .success(let identifiers):
                let replaced = self.groups[group]?.active == key ? [] : (self.groups[group]?.identifiers ?? [])
                self.groups[group]?.active = key
                self.groups[group]?.identifiers = identifiers
                self.install()
                Self.noteUsed(identifiers)
                Self.removeStale(group: group, replaced: replaced)
                onReady(.success(identifiers.compactMap(Self.ruleCount).reduce(0, +)))
            case .failure(let error):
                self.groups[group]?.failed = true
                onReady(.failure(error))
            }
            self.flushIdleWaiters()
        }
    }

    /// The rule count written into a group list's name.
    nonisolated static func ruleCount(_ identifier: String) -> Int? {
        identifier.split(separator: ".").last.flatMap { Int($0) }
    }

    /// The group's lists from memory, then WebKit's store, else built and compiled.
    private static func loadGroup(group: String, key: String, build: @escaping @Sendable () throws -> [(json: String, rules: Int)]) async throws -> [String] {
        let prefix = group + "." + key + "."
        guard let store = WKContentRuleListStore.default() else { throw CompileError.noStore }
        if let identifiers = completeSet(compiled.keys.filter { $0.hasPrefix(prefix) }, prefix: prefix) {
            return identifiers
        }
        let available = await availableIdentifiers(store)
        if let identifiers = completeSet(available.filter { $0.hasPrefix(prefix) }, prefix: prefix) {
            var found: [String: WKContentRuleList] = [:]
            for identifier in identifiers {
                guard let list = await lookUp(identifier, in: store) else { break }
                found[identifier] = list
            }
            if found.count == identifiers.count {
                compiled.merge(found) { _, new in new }
                rulesLog.info("Found \(identifiers.count) compiled rule lists for \(group, privacy: .public)")
                return identifiers
            }
        }
        let parts = try await Task.detached(priority: .userInitiated) { try build() }.value
        guard !parts.isEmpty else { throw CompileError.empty }
        try Task.checkCancellation()
        var identifiers: [String] = []
        let start = Date()
        defer {
            rulesLog.info("Compiled \(identifiers.count) of \(parts.count) rule lists for \(group, privacy: .public) in \(Date().timeIntervalSince(start), format: .fixed(precision: 1)) s")
        }
        for (index, part) in parts.enumerated() {
            try Task.checkCancellation()
            let identifier = prefix + "\(index + 1)-of-\(parts.count).\(part.rules)"
            let list = try await compileList(identifier, json: part.json, in: store)
            compiled[identifier] = list
            identifiers.append(identifier)
        }
        return identifiers
    }

    /// `prefix + "N-of-M.rules"` for every N in 1…M, in order, or nil if one is missing.
    private static func completeSet(_ identifiers: [String], prefix: String) -> [String]? {
        var byIndex: [Int: String] = [:]
        var total: Int?
        for identifier in identifiers {
            let parts = identifier.dropFirst(prefix.count).split(separator: ".")
            guard parts.count == 2 else { continue }
            let position = parts[0].split(separator: "-")
            guard position.count == 3, let index = Int(position[0]), let of = Int(position[2]) else { continue }
            if total == nil { total = of }
            guard of == total else { continue }
            byIndex[index] = identifier
        }
        guard let total, total > 0, (1...total).allSatisfy({ byIndex[$0] != nil }) else { return nil }
        return (1...total).compactMap { byIndex[$0] }
    }

    enum CompileError: LocalizedError {
        case noStore
        case empty
        case webKit(String)

        var errorDescription: String? {
            switch self {
            case .noStore: "WebKit's rule store isn't available."
            case .empty: "The lists had no rules WebKit can use."
            case .webKit(let message): "WebKit couldn't compile the lists: \(message)"
            }
        }
    }

    private static func availableIdentifiers(_ store: WKContentRuleListStore) async -> [String] {
        await withCheckedContinuation { cont in
            store.getAvailableContentRuleListIdentifiers { cont.resume(returning: $0 ?? []) }
        }
    }

    private static func lookUp(_ identifier: String, in store: WKContentRuleListStore) async -> WKContentRuleList? {
        await withCheckedContinuation { cont in
            store.lookUpContentRuleList(forIdentifier: identifier) { list, _ in cont.resume(returning: list) }
        }
    }

    private static func compileList(_ identifier: String, json: String, in store: WKContentRuleListStore) async throws -> WKContentRuleList {
        try await withCheckedThrowingContinuation { cont in
            store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: json) { list, error in
                if let list {
                    cont.resume(returning: list)
                } else {
                    cont.resume(throwing: CompileError.webKit(error?.localizedDescription ?? "unknown error"))
                }
            }
        }
    }

    // MARK: Stale lists

    private static let lastUsedKey = "parallax.contentRules.lastUsed"
    /// A group's lists that no open window uses are kept this long, so a profile opened again
    /// soon doesn't compile again.
    static let keepUnused: TimeInterval = 3 * 86_400

    private static func noteUsed(_ identifiers: [String]) {
        var used = UserDefaults.standard.dictionary(forKey: lastUsedKey) as? [String: Date] ?? [:]
        let now = Date()
        for identifier in identifiers { used[identifier] = now }
        UserDefaults.standard.set(used, forKey: lastUsedKey)
    }

    /// Removes the group's stored lists that no live installer wants: the ones just replaced
    /// by a newer version, and any not used for `keepUnused`.
    private static func removeStale(group: String, replaced: [String]) {
        guard let store = WKContentRuleListStore.default() else { return }
        var inUse = Set<String>()
        var pendingKeys = Set<String>()
        for rules in live.allObjects {
            guard let state = rules.groups[group] else { continue }
            inUse.formUnion(state.identifiers)
            pendingKeys.insert(group + "." + state.target + ".")
        }
        store.getAvailableContentRuleListIdentifiers { available in
            Task { @MainActor in
                var used = UserDefaults.standard.dictionary(forKey: lastUsedKey) as? [String: Date] ?? [:]
                let now = Date()
                for identifier in available ?? [] where identifier.hasPrefix(group + ".") {
                    guard !inUse.contains(identifier), !pendingKeys.contains(where: identifier.hasPrefix) else { continue }
                    let stale = replaced.contains(identifier)
                        || used[identifier].map { now.timeIntervalSince($0) > keepUnused } ?? true
                    guard stale else { continue }
                    compiled.removeValue(forKey: identifier)
                    used.removeValue(forKey: identifier)
                    store.removeContentRuleList(forIdentifier: identifier) { _ in }
                }
                UserDefaults.standard.set(used, forKey: lastUsedKey)
            }
        }
    }
}
