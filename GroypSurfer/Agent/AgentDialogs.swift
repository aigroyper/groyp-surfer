import AppKit
import WebKit

/// Page pop-ups (alert, confirm, prompt, "Leave this page?") in a tab the assistant is driving.
///
/// While a pop-up is open the page's script is paused, so every page tool would hang until someone
/// answered it. In the assistant's tab Groyp Surfer holds the pop-up instead of showing a sheet: the tool
/// that opened it returns at once with the pop-up's text, other page tools on that tab are refused,
/// and the assistant answers with `handle_dialog`. If it doesn't (its turn ends, or two minutes pass),
/// the person gets the normal sheet, so a page is never left waiting with nobody to answer.
@MainActor
enum AgentDialogs {
    enum Kind: String {
        case alert, confirm, prompt, beforeunload
    }

    final class Pending {
        let kind: Kind
        let message: String
        let defaultText: String
        let site: String
        let opened = Date()
        /// Answers the page. `accept` is OK/Leave; `text` is the prompt's reply.
        fileprivate let answer: (_ accept: Bool, _ text: String?) -> Void
        /// Shows the normal sheet to the person instead.
        fileprivate let present: () -> Void
        fileprivate var done = false

        init(kind: Kind, message: String, defaultText: String = "", site: String,
             answer: @escaping (Bool, String?) -> Void, present: @escaping () -> Void) {
            self.kind = kind
            self.message = message
            self.defaultText = defaultText
            self.site = site
            self.answer = answer
            self.present = present
        }

        var json: [String: Any] {
            var body: [String: Any] = ["type": kind.rawValue, "message": String(message.prefix(1_000)), "site": site]
            if kind == .prompt { body["default"] = defaultText }
            return body
        }

        /// One line for the model.
        var line: String {
            let what: String
            switch kind {
            case .alert: what = "an alert"
            case .confirm: what = "a confirm box (OK / Cancel)"
            case .prompt: what = "a prompt asking for text"
            case .beforeunload: what = "“Leave this page? Changes you made may not be saved.” (Leave / Stay)"
            }
            let text = message.isEmpty ? "" : ": “\(message.prefix(300))”"
            return "\(site) opened \(what)\(text). The page is paused until it is answered. Answer with handle_dialog (accept true or false). Ask the person first if accepting would buy, delete, send or leave unsaved work."
        }
    }

    private static var pending: [ObjectIdentifier: Pending] = [:]
    private static var waiters: [ObjectIdentifier: [UUID: () -> Void]] = [:]
    /// Web views an agent tool is acting on now, and when the last action ended. A pop-up shortly
    /// after a real click (events arrive asynchronously) still belongs to the assistant.
    private static var acting: [ObjectIdentifier: Int] = [:]
    private static var lastAction: [ObjectIdentifier: Date] = [:]
    static let grace: TimeInterval = 1.5
    /// How long a held pop-up waits for the assistant before the person gets it.
    static var handOverAfter: TimeInterval = 120

    static func pending(for webView: WKWebView) -> Pending? { pending[ObjectIdentifier(webView)] }

    // MARK: Who answers

    static func beginAction(_ webView: WKWebView) {
        acting[ObjectIdentifier(webView), default: 0] += 1
    }

    static func endAction(_ webView: WKWebView) {
        let id = ObjectIdentifier(webView)
        acting[id] = max(0, (acting[id] ?? 1) - 1)
        lastAction[id] = Date()
    }

    /// An agent tool is acting on this web view now, or just did.
    static func isActing(on webView: WKWebView, now: Date = Date()) -> Bool {
        let id = ObjectIdentifier(webView)
        if (acting[id] ?? 0) > 0 { return true }
        if let last = lastAction[id], now.timeIntervalSince(last) < grace { return true }
        return false
    }

    /// An agent tool acted on this web view within `seconds` (a download can start a while after the click).
    static func recentlyActed(on webView: WKWebView, within seconds: TimeInterval, now: Date = Date()) -> Bool {
        let id = ObjectIdentifier(webView)
        if (acting[id] ?? 0) > 0 { return true }
        if let last = lastAction[id], now.timeIntervalSince(last) < seconds { return true }
        return false
    }

    /// Holds a pop-up for the assistant. Returns false when one is already held (the page gets a no).
    @discardableResult
    static func hold(_ dialog: Pending, for webView: WKWebView) -> Bool {
        let id = ObjectIdentifier(webView)
        guard pending[id] == nil else {
            dialog.answer(false, nil)
            return false
        }
        pending[id] = dialog
        for (_, wake) in waiters.removeValue(forKey: id) ?? [:] { wake() }
        Task { @MainActor [weak webView] in
            try? await Task.sleep(nanoseconds: UInt64(handOverAfter * 1_000_000_000))
            guard let webView, pending[ObjectIdentifier(webView)] === dialog else { return }
            handOver(webView)
        }
        return true
    }

    /// The assistant's answer. Nil when nothing is open.
    static func answer(_ webView: WKWebView, accept: Bool, text: String?) -> Pending? {
        guard let dialog = pending.removeValue(forKey: ObjectIdentifier(webView)), !dialog.done else { return nil }
        dialog.done = true
        dialog.answer(accept, dialog.kind == .prompt ? (accept ? (text ?? dialog.defaultText) : nil) : nil)
        return dialog
    }

    /// Nobody from the assistant will answer: show the pop-up to the person as usual.
    static func handOver(_ webView: WKWebView) {
        guard let dialog = pending.removeValue(forKey: ObjectIdentifier(webView)), !dialog.done else { return }
        dialog.done = true
        dialog.present()
    }

    /// The tab is closing: the page gets a no, quietly.
    static func dismiss(_ webView: WKWebView) {
        guard let dialog = pending.removeValue(forKey: ObjectIdentifier(webView)), !dialog.done else { return }
        dialog.done = true
        dialog.answer(false, nil)
    }

    static func handOverAll(where shouldHand: (WKWebView) -> Bool, webViews: [WKWebView]) {
        for webView in webViews where pending[ObjectIdentifier(webView)] != nil && shouldHand(webView) {
            handOver(webView)
        }
    }

    // MARK: Script calls that a pop-up interrupts

    /// Runs a script call and returns its string, or nil as soon as a pop-up opens on this web view
    /// (the call's own result arrives later and is dropped). Nil at once when one is already open:
    /// the script would only queue behind it.
    static func evaluate(_ webView: WKWebView, _ start: (@escaping (String?) -> Void) -> Void) async -> String? {
        let id = ObjectIdentifier(webView)
        if pending[id] != nil { return nil }
        beginAction(webView)
        defer { endAction(webView) }
        let key = UUID()
        return await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            var finished = false
            let finish: (String?) -> Void = { value in
                guard !finished else { return }
                finished = true
                waiters[id]?[key] = nil
                cont.resume(returning: value)
            }
            waiters[id, default: [:]][key] = { finish(nil) }
            start { value in MainActor.assumeIsolated { finish(value) } }
        }
    }
}

// MARK: Which tabs the assistant drives

extension TabStore {
    /// The running assistant task whose working tab this is, if any.
    func agentTask(owning tab: BrowserTab) -> AssistantSession? {
        allTasks.first { task in
            task.busy && task.agentTurnTabs != nil && (task.agentTabID == tab.id || task.agentStageID == tab.id)
        }
    }

    /// Pop-ups and file pickers in this tab go to the assistant: it is the working tab of a running
    /// task, or an assistant tool is acting on it right now.
    func agentDrives(_ tab: BrowserTab) -> Bool {
        agentTask(owning: tab) != nil || AgentDialogs.isActing(on: tab.webView)
    }

    /// A turn ended: pop-ups it left unanswered go to the person.
    func handOverAgentDialogs() {
        AgentDialogs.handOverAll(where: { [weak self] webView in
            guard let self, let tab = self.tabs.first(where: { $0.webView === webView }) else { return true }
            return self.agentTask(owning: tab) == nil
        }, webViews: tabs.map(\.webView))
    }
}
