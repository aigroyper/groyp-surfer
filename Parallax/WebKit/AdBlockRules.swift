import WebKit

/// Compiles Safari content-rule lists and installs the ones that are turned on.
/// One installer owns the controller's rule lists, so YouTube and Prime Video don't wipe each other.
@MainActor
final class AdBlockRules {
    private weak var controller: WKUserContentController?
    private var wanted: [String: String] = [:]
    private var compiled: [String: WKContentRuleList] = [:]
    private var compiling: Set<String> = []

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
        for (identifier, list) in compiled where wanted[identifier] != nil {
            controller.add(list)
        }
    }

    private func compile(identifier: String, json: String) {
        guard compiled[identifier] == nil, !compiling.contains(identifier),
              let store = WKContentRuleListStore.default() else { return }
        compiling.insert(identifier)
        store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: json) { [weak self] list, _ in
            Task { @MainActor in
                guard let self else { return }
                self.compiling.remove(identifier)
                guard let list else { return }
                self.compiled[identifier] = list
                self.install()
            }
        }
    }
}
