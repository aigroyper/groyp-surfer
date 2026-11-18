import AppKit

/// Every user-facing question the browser asks (permissions, external apps, JS dialogs).
/// Abstracted so tab-lifecycle tests can run without modal UI.
@MainActor
protocol UserPrompting: AnyObject {
    func confirm(title: String, message: String, confirmTitle: String, cancelTitle: String,
                 style: NSAlert.Style, completion: @escaping (Bool) -> Void)
    func alert(title: String, message: String, completion: @escaping () -> Void)
    func textInput(title: String, message: String, defaultText: String, completion: @escaping (String?) -> Void)
    /// Returns the index of the chosen option. The first option is the default.
    func choose(title: String, message: String, options: [String], completion: @escaping (Int) -> Void)
    /// HTTP login. Nil username means Cancel.
    func credentials(title: String, message: String, username: String, completion: @escaping (String?, String?) -> Void)
    /// Withdraws pending `choose` questions with this title, shown or queued, after the asker gave up
    /// waiting. Their completion is not called again. The default does nothing.
    func withdrawChoice(title: String)
}

extension UserPrompting {
    func withdrawChoice(title: String) {}
}

/// NSAlert-backed prompts, shown as sheets on the browser window. Requests queue so that
/// two sites can't stack sheets on top of each other.
@MainActor
final class AlertPrompter: UserPrompting {
    private var queue: [(NSWindow?) -> Void] = []
    private var isShowing = false
    /// The browser window these prompts belong to. Set by the window that owns the tab store, so a
    /// background window's sheet doesn't land on whichever window is in front. Falls back to the key window.
    weak var window: NSWindow?
    /// Titles of `choose` questions withdrawn before they were answered.
    private var withdrawn: Set<String> = []
    /// The `choose` sheet on screen, so a withdrawal can take it down.
    private var shownChoice: (title: String, alert: NSAlert)?

    func withdrawChoice(title: String) {
        withdrawn.insert(title)
        if let shown = shownChoice, shown.title == title, let sheet = shown.alert.window.sheetParent {
            sheet.endSheet(shown.alert.window, returnCode: .abort)
        }
    }

    private func enqueue(_ show: @escaping (NSWindow?, @escaping () -> Void) -> Void) {
        queue.append { [weak self] window in
            show(window) { self?.isShowing = false; self?.drain() }
        }
        drain()
    }

    private func drain() {
        guard !isShowing, !queue.isEmpty else { return }
        isShowing = true
        let next = queue.removeFirst()
        next(window ?? NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible })
    }

    private func run(_ alert: NSAlert, on window: NSWindow?, done: @escaping (NSApplication.ModalResponse) -> Void) {
        if let window {
            alert.beginSheetModal(for: window, completionHandler: done)
        } else {
            done(alert.runModal())
        }
    }

    func confirm(title: String, message: String, confirmTitle: String, cancelTitle: String,
                 style: NSAlert.Style, completion: @escaping (Bool) -> Void) {
        enqueue { [weak self] window, finished in
            let a = NSAlert()
            a.alertStyle = style
            a.messageText = title
            a.informativeText = message
            // Cancel is first (default/Return) so the safe answer is the easy one.
            a.addButton(withTitle: cancelTitle)
            a.addButton(withTitle: confirmTitle)
            self?.run(a, on: window) { resp in
                completion(resp == .alertSecondButtonReturn)
                finished()
            }
        }
    }

    func alert(title: String, message: String, completion: @escaping () -> Void) {
        enqueue { [weak self] window, finished in
            let a = NSAlert()
            a.messageText = title
            a.informativeText = message
            a.addButton(withTitle: "OK")
            self?.run(a, on: window) { _ in completion(); finished() }
        }
    }

    func credentials(title: String, message: String, username: String, completion: @escaping (String?, String?) -> Void) {
        enqueue { [weak self] window, finished in
            let a = NSAlert()
            a.messageText = title
            a.informativeText = message
            let user = NSTextField(frame: NSRect(x: 0, y: 32, width: 280, height: 24))
            let pass = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
            user.placeholderString = "Name"
            pass.placeholderString = "Password"
            user.stringValue = username
            let box = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 56))
            box.addSubview(user)
            box.addSubview(pass)
            a.accessoryView = box
            a.addButton(withTitle: "Sign In")
            a.addButton(withTitle: "Cancel")
            a.window.initialFirstResponder = username.isEmpty ? user : pass
            self?.run(a, on: window) { resp in
                if resp == .alertFirstButtonReturn {
                    completion(user.stringValue, pass.stringValue)
                } else {
                    completion(nil, nil)
                }
                finished()
            }
        }
    }

    func choose(title: String, message: String, options: [String], completion: @escaping (Int) -> Void) {
        withdrawn.remove(title)
        enqueue { [weak self] window, finished in
            // Withdrawn while it waited in the queue: never show a question nobody is waiting on.
            if let self, self.withdrawn.remove(title) != nil {
                finished()
                return
            }
            let a = NSAlert()
            a.alertStyle = .warning
            a.messageText = title
            a.informativeText = message
            for option in options.prefix(3) { a.addButton(withTitle: option) }
            self?.shownChoice = (title, a)
            self?.run(a, on: window) { resp in
                self?.shownChoice = nil
                self?.withdrawn.remove(title)
                guard resp != .abort else { finished(); return }
                let index: Int
                switch resp {
                case .alertSecondButtonReturn: index = 1
                case .alertThirdButtonReturn: index = 2
                default: index = 0
                }
                completion(index)
                finished()
            }
        }
    }

    func textInput(title: String, message: String, defaultText: String, completion: @escaping (String?) -> Void) {
        enqueue { [weak self] window, finished in
            let a = NSAlert()
            a.messageText = title
            a.informativeText = message
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
            field.stringValue = defaultText
            a.accessoryView = field
            a.addButton(withTitle: "OK")
            a.addButton(withTitle: "Cancel")
            a.window.initialFirstResponder = field
            self?.run(a, on: window) { resp in
                completion(resp == .alertFirstButtonReturn ? field.stringValue : nil)
                finished()
            }
        }
    }
}

/// Test double: answers every question with a fixed response and records what was asked.
@MainActor
final class ScriptedPrompter: UserPrompting {
    var answer: Bool
    /// Index returned by `choose`. 0 is Deny.
    var choice = 0
    private(set) var asked: [String] = []
    init(answer: Bool = false) { self.answer = answer }

    func confirm(title: String, message: String, confirmTitle: String, cancelTitle: String,
                 style: NSAlert.Style, completion: @escaping (Bool) -> Void) {
        asked.append(title); completion(answer)
    }
    func alert(title: String, message: String, completion: @escaping () -> Void) {
        asked.append(title); completion()
    }
    func textInput(title: String, message: String, defaultText: String, completion: @escaping (String?) -> Void) {
        asked.append(title); completion(answer ? defaultText : nil)
    }
    /// Runs while the question is "on screen", before the answer: a test can press Stop there.
    var whileAsking: (() -> Void)?
    private(set) var lastOptions: [String] = []
    private(set) var lastMessage: String?
    func choose(title: String, message: String, options: [String], completion: @escaping (Int) -> Void) {
        asked.append(title)
        lastOptions = options
        lastMessage = message
        whileAsking?()
        completion(choice)
    }
    func credentials(title: String, message: String, username: String, completion: @escaping (String?, String?) -> Void) {
        asked.append(title)
        completion(nil, nil)
    }
}
