import WebKit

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
/// Compiled lists are shared by every window, so each list is compiled once per process.
@MainActor
final class AdBlockRules {
    private weak var controller: WKUserContentController?
    private var wanted: [String: String] = [:]
    private static var compiled: [String: WKContentRuleList] = [:]
    private static var compiling: [String: [AdBlockRules]] = [:]
    /// Run once a list is installed (or failed to compile), such as a reload after a site exception changes.
    private static var readyWaiters: [String: [() -> Void]] = [:]

    /// Calls `block` once `identifier` is compiled and installed; right away if it already is.
    func whenReady(_ identifier: String, _ block: @escaping () -> Void) {
        if Self.compiled[identifier] != nil || Self.compiling[identifier] == nil {
            block()
        } else {
            Self.readyWaiters[identifier, default: []].append(block)
        }
    }

    /// `json == nil` removes that list. Compiles each list once per process.
    func update(identifier: String, json: String?, controller: WKUserContentController) {
        self.controller = controller
        if let json { wanted[identifier] = json } else { wanted.removeValue(forKey: identifier) }
        install()
        if let json { compile(identifier: identifier, json: json) }
    }

    private func install() {
        guard let controller else { return }
        controller.removeAllContentRuleLists()
        for (identifier, list) in Self.compiled where wanted[identifier] != nil {
            controller.add(list)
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
                    waiting.forEach { $0.install() }
                }
                ready.forEach { $0() }
            }
        }
    }
}
