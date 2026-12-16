import AppKit
import WebKit

/// What the password manager remembers about one tab's page. Nothing here is saved.
@MainActor
final class PasswordTabState {
    /// The login field the person last clicked, tabbed or right-clicked into, and the frame it is in.
    struct FieldRef {
        var field: PasswordForms.Field
        var frame: WKFrameInfo
        var origin: LoginOrigin
        var at: Date
    }

    var field: FieldRef?
    /// A submitted login waiting for the page to move on (`confirm`).
    var pending: (candidate: PasswordCandidate, at: Date)?
    /// A username sent on its own, for the password step that follows.
    var username: (origin: LoginOrigin, value: String, at: Date)?
    /// Strong passwords filled into new-password fields, by origin. Saved when the form is sent.
    var generated: [LoginOrigin: String] = [:]

    /// How long a submitted login waits for the page to move on, and a username for its password step.
    static let pendingLifetime: TimeInterval = 120
    static let usernameLifetime: TimeInterval = 300
}

/// "Save password?" / "Update password?" for one submitted login.
struct PasswordPrompt: Identifiable {
    let id = UUID()
    var origin: LoginOrigin
    var username: String
    var password: String
    /// The saved login this would change. Nil to save a new one.
    var replacing: SavedLogin?
    let shownAt = Date()
    /// A prompt this old goes away when the tab moves to another page. Younger ones survive the
    /// redirects that follow a sign-in.
    static let lingers: TimeInterval = 30
}

/// The built-in password manager in a window: saving after a sign-in, filling what the person
/// picks, and strong passwords for new accounts.
///
/// - Private windows never offer to save; they fill only on an explicit choice (right-click menu or
///   ⌥⌘P), from the logins of the profile they were opened from.
/// - Tor windows never save and never fill.
/// - Nothing fills while the assistant is working in the tab, and the assistant has no tool that
///   fills or reads a login.
extension TabStore {
    var passwordWindow: PasswordWindowKind {
        profile.isTor ? .tor : (profile.isPrivate ? .private : .normal)
    }

    /// The logins this window may fill from. Nil in Tor windows.
    var passwordStore: PasswordStore? {
        passwordWindow.mayFill ? PasswordStore.forProfile(ownerProfile) : nil
    }

    // MARK: Page messages

    /// A message from the password script, already checked by `PageScriptHost`: it came from the
    /// password world and from a frame whose origin is `origin`.
    func handlePasswordMessage(_ message: PasswordForms.Message, origin: LoginOrigin, frame: WKFrameInfo, tab: BrowserTab) {
        guard passwordWindow != .tor else { return }
        let state = tab.passwordState
        switch message {
        case .field(let field):
            state.field = .init(field: field, frame: frame, origin: origin, at: Date())
            showPasswordSuggestions(for: field, frame: frame, origin: origin, tab: tab)
        case .context(let field):
            state.field = .init(field: field, frame: frame, origin: origin, at: Date())
        case .move(let rect):
            PasswordSuggestions.shared.move(to: rect, tab: tab)
        case .dismiss:
            PasswordSuggestions.shared.hide(for: tab)
        case .username(let value):
            guard passwordWindow.mayOfferToSave else { return }
            state.username = (origin, value, Date())
        case let .pending(username, password, previous, kind):
            guard passwordWindow.mayOfferToSave else { return }
            var name = username
            if name.isEmpty, let earlier = state.username, earlier.origin == origin,
               Date().timeIntervalSince(earlier.at) < PasswordTabState.usernameLifetime {
                name = earlier.value
            }
            let candidate = PasswordCandidate(origin: origin, username: name, password: password,
                                              previousPassword: previous.isEmpty ? nil : previous, kind: kind)
            state.pending = (candidate, Date())
        case .confirm:
            guard let pending = state.pending, pending.candidate.origin == origin else { return }
            state.pending = nil
            offerToSave(pending.candidate, tab: tab)
        }
    }

    /// A new document committed in the tab's main frame: a login sent just before is confirmed,
    /// in case the page's own message didn't arrive.
    func passwordsPageCommitted(_ tab: BrowserTab) {
        PasswordSuggestions.shared.hide(for: tab)
        if let prompt = tab.passwordPrompt, Date().timeIntervalSince(prompt.shownAt) > PasswordPrompt.lingers {
            tab.passwordPrompt = nil
        }
        let state = tab.passwordState
        state.field = nil
        if let pending = state.pending {
            state.pending = nil
            if Date().timeIntervalSince(pending.at) < PasswordTabState.pendingLifetime {
                offerToSave(pending.candidate, tab: tab)
            }
        }
    }

    // MARK: Saving

    /// Shows "Save password?" or "Update password?" for a sent login, when the rules allow it. A
    /// strong password the browser generated here is saved without asking.
    func offerToSave(_ candidate: PasswordCandidate, tab: BrowserTab) {
        guard passwordWindow.mayOfferToSave, let store = passwordStore else { return }
        postPasswordStoreNotice(store)
        if store.lock != nil { return }
        if let generated = tab.passwordState.generated[candidate.origin], generated == candidate.password {
            tab.passwordState.generated[candidate.origin] = nil
            let existing = store.logins.first { $0.origin == candidate.origin.description && $0.username == candidate.username }
            let saved = existing.map { store.update($0, password: candidate.password) }
                ?? (store.add(origin: candidate.origin, username: candidate.username, password: candidate.password) != nil)
            if saved {
                post(Notice(text: "Password saved for \(candidate.origin.displayHost)", symbol: .keyRound, kind: .success,
                            actionTitle: "Manage", action: { [weak self] in self?.showPasswordSettings() }))
            }
            return
        }
        let decision = PasswordRules.decide(candidate, existing: store.logins, passwordOf: { store.password(for: $0) },
                                            neverSave: settings.passwordNeverSave, offerToSave: settings.offerToSavePasswords,
                                            window: passwordWindow)
        switch decision {
        case .none: return
        case .save:
            tab.passwordPrompt = PasswordPrompt(origin: candidate.origin, username: candidate.username,
                                                password: candidate.password, replacing: nil)
        case .update(let login):
            tab.passwordPrompt = PasswordPrompt(origin: candidate.origin, username: login.username,
                                                password: candidate.password, replacing: login)
        }
    }

    /// The prompt's Save or Update button.
    func acceptPasswordPrompt(_ prompt: PasswordPrompt, username: String? = nil, in tab: BrowserTab) {
        defer { tab.passwordPrompt = nil }
        guard passwordWindow.mayOfferToSave, let store = passwordStore else { return }
        let ok: Bool
        if let login = prompt.replacing, let current = store.logins.first(where: { $0.id == login.id }) {
            ok = store.update(current, password: prompt.password)
        } else {
            ok = store.add(origin: prompt.origin, username: username ?? prompt.username, password: prompt.password) != nil
        }
        post(ok ? Notice(text: prompt.replacing == nil ? "Password saved" : "Password updated", symbol: .keyRound, kind: .success)
                : Notice(text: store.lastError ?? "The password couldn’t be saved.", symbol: .key, kind: .error))
    }

    /// The prompt's "Never for this site".
    func neverSavePasswords(for prompt: PasswordPrompt, in tab: BrowserTab) {
        tab.passwordPrompt = nil
        settings.neverSavePasswords(on: prompt.origin)
    }

    func dismissPasswordPrompt(in tab: BrowserTab) {
        tab.passwordPrompt = nil
    }

    func showPasswordSettings() {
        showSettings(.autofill)
    }

    /// Tells the person, once, that the profile's saved passwords are locked (the key's keychain
    /// prompt was denied, or the key is missing) or that a damaged file was set aside. Browsing goes
    /// on without saved passwords; the notice can try the key again. True when a notice was shown.
    @discardableResult
    func postPasswordStoreNotice(_ store: PasswordStore, always: Bool = false) -> Bool {
        let pending = store.takeNotice()
        guard let text = pending ?? (always ? store.lock?.message : nil) else { return false }
        if store.lock != nil {
            post(Notice(text: text, symbol: .key, kind: .error, actionTitle: "Try Again", action: { [weak self, weak store] in
                PasswordStore.retryLocked()
                guard let self, let store else { return }
                if store.lock == nil {
                    self.post(Notice(text: "Saved passwords are unlocked.", symbol: .keyRound, kind: .success))
                } else {
                    self.post(Notice(text: store.lock?.message ?? "Saved passwords are still locked.", symbol: .key, kind: .error,
                                     actionTitle: "Manage", action: { [weak self] in self?.showPasswordSettings() }))
                }
            }))
        } else {
            post(Notice(text: text, symbol: .key, kind: .info,
                        actionTitle: "Manage", action: { [weak self] in self?.showPasswordSettings() }))
        }
        return true
    }

    // MARK: Suggestions

    /// The list under a login field the person clicked or tabbed into.
    private func showPasswordSuggestions(for field: PasswordForms.Field, frame: WKFrameInfo, origin: LoginOrigin, tab: BrowserTab) {
        guard passwordWindow.showsSuggestionsOnFocus, !agentDrives(tab), visiblePanes.contains(where: { $0 === tab }),
              let window = tab.webView.window, window.isKeyWindow, let store = passwordStore else { return }
        postPasswordStoreNotice(store)
        if store.lock != nil { return }
        var entries: [PasswordSuggestions.Entry] = []
        if field.kind == .new {
            guard passwordWindow.mayGenerate, settings.offerToSavePasswords,
                  !settings.passwordNeverSave.contains(origin.description) else { return }
            entries.append(.init(title: "Use a strong password", detail: "Saved when you send the form", symbol: .keyRound) {
                [weak self, weak tab] in
                guard let self, let tab, let ref = tab.passwordState.field else { return }
                self.useStrongPassword(in: tab, at: ref)
            })
        } else {
            let suggestions = store.suggestions(for: origin)
            guard !suggestions.isEmpty else { return }
            for suggestion in suggestions.prefix(8) {
                let login = suggestion.login
                entries.append(.init(title: login.username.isEmpty ? "(no username)" : login.username,
                                     detail: suggestion.match == .exact ? "••••••••" : login.displayHost,
                                     symbol: .user) { [weak self, weak tab] in
                    guard let self, let tab else { return }
                    self.fillLogin(login, in: tab, at: tab.passwordState.field)
                })
            }
        }
        entries.append(.init(title: "Manage passwords…", detail: nil, symbol: .key, isFooter: true) { [weak self] in
            self?.showPasswordSettings()
        })
        guard let rect = field.rect else { return }
        PasswordSuggestions.shared.show(entries, below: rect, in: tab)
    }

    // MARK: Filling

    /// Fills a saved login into the field the person chose it for (`ref`), or else the main frame's
    /// focused or first login field. Called only from the person's own choice: the suggestion list,
    /// the right-click menu, or ⌥⌘P.
    func fillLogin(_ login: SavedLogin, in tab: BrowserTab, at ref: PasswordTabState.FieldRef? = nil) {
        PasswordSuggestions.shared.hide()
        guard passwordWindow.mayFill, let store = passwordStore else {
            post(Notice(text: "Passwords aren’t filled in Tor windows.", symbol: .key, kind: .info)); return
        }
        guard !agentDrives(tab) else {
            post(Notice(text: "Not filled: the assistant is working in this tab.", symbol: .key, kind: .error)); return
        }
        let page = LoginOrigin(url: tab.webView.url)
        var frame: WKFrameInfo? = nil
        var origin = page
        var fieldID = ""
        if let ref {
            // The frame must still be on the origin the login was offered for, and on the page's origin.
            guard let now = PasswordForms.origin(of: ref.frame.securityOrigin), now == ref.origin, now == page else {
                post(Notice(text: "Not filled: the page changed.", symbol: .key, kind: .error)); return
            }
            frame = ref.frame
            origin = ref.origin
            fieldID = ref.field.id
        }
        guard let origin, PasswordRules.mayFill(login, into: origin) else {
            post(Notice(text: "That login isn’t for this site.", symbol: .key, kind: .error)); return
        }
        guard let password = store.password(for: login) else {
            post(Notice(text: store.lastError ?? "The password couldn’t be read.", symbol: .key, kind: .error)); return
        }
        let args: [String: Any] = ["id": fieldID, "username": login.username, "password": password, "origin": origin.description]
        tab.webView.callAsyncJavaScript(
            "return window.__groypPasswords ? window.__groypPasswords.fill(id, username, password, origin) : null",
            arguments: args, in: frame, in: PasswordForms.world) { [weak self, weak store] result in
            let reply = (try? result.get()) as? [String: Any]
            if reply?["ok"] as? Bool == true {
                store?.noteUsed(login)
            } else {
                self?.post(Notice(text: "No login field to fill. Click the username or password field, then try again.",
                                  symbol: .key, kind: .error))
            }
        }
    }

    /// Fills a new strong password into the new-password field the person is in (and its confirm field).
    func useStrongPassword(in tab: BrowserTab, at ref: PasswordTabState.FieldRef) {
        PasswordSuggestions.shared.hide()
        guard passwordWindow.mayGenerate, settings.offerToSavePasswords, !agentDrives(tab), ref.field.kind == .new,
              let now = PasswordForms.origin(of: ref.frame.securityOrigin), now == ref.origin,
              now == LoginOrigin(url: tab.webView.url) else { return }
        let password = PasswordGenerator.generate(minLength: ref.field.minLength, maxLength: ref.field.maxLength)
        let args: [String: Any] = ["id": ref.field.id, "password": password, "origin": ref.origin.description]
        tab.webView.callAsyncJavaScript(
            "return window.__groypPasswords ? window.__groypPasswords.generate(id, password, origin) : null",
            arguments: args, in: ref.frame, in: PasswordForms.world) { [weak self, weak tab] result in
            let reply = (try? result.get()) as? [String: Any]
            guard reply?["ok"] as? Bool == true, let tab else { return }
            tab.passwordState.generated[ref.origin] = password
            self?.post(Notice(text: "Strong password filled. It’s saved when you send the form.", symbol: .keyRound, kind: .success))
        }
    }

    /// Edit ▸ Fill Password (⌥⌘P): this page's logins, filled at once when there is one, or a menu
    /// at the login field to pick from. The field the person was last in counts for a minute.
    func fillPasswordCommand() {
        guard let tab = selectedTab, !tab.isStartPage, tab.internalPage == nil else { return }
        guard passwordWindow.mayFill, let store = passwordStore else {
            post(Notice(text: "Passwords aren’t filled in Tor windows.", symbol: .key, kind: .info)); return
        }
        guard let origin = LoginOrigin(url: tab.webView.url) else {
            post(Notice(text: "There’s no web page to fill.", symbol: .key, kind: .error)); return
        }
        if store.lock != nil {
            _ = postPasswordStoreNotice(store, always: true); return
        }
        let suggestions = store.suggestions(for: origin)
        guard !suggestions.isEmpty else {
            post(Notice(text: "No saved passwords for \(origin.displayHost)", symbol: .key, kind: .info,
                        actionTitle: "Manage", action: { [weak self] in self?.showPasswordSettings() }))
            return
        }
        let recent = tab.passwordState.field.flatMap { Date().timeIntervalSince($0.at) < 60 && $0.field.kind != .new ? $0 : nil }
        if suggestions.count == 1 {
            fillLogin(suggestions[0].login, in: tab, at: recent)
            return
        }
        let showMenu = { [weak self, weak tab] (rect: CGRect?) in
            guard let self, let tab else { return }
            let menu = NSMenu()
            for suggestion in suggestions {
                let login = suggestion.login
                menu.addItem(ClosureMenuItem(Self.menuTitle(for: suggestion)) { [weak self, weak tab] in
                    guard let self, let tab else { return }
                    self.fillLogin(login, in: tab, at: recent)
                })
            }
            let shown = rect.map { self.viewRect(for: $0, in: tab.webView) }
            let point = shown.map { NSPoint(x: $0.minX, y: $0.maxY + 4) } ?? NSPoint(x: 40, y: 40)
            menu.popUp(positioning: nil, at: point, in: tab.webView)
        }
        if let recent { showMenu(recent.field.rect); return }
        // Where the menu opens: the login field the page has in focus, or its first one.
        tab.webView.callAsyncJavaScript("return window.__groypPasswords ? window.__groypPasswords.target() : null",
                                        arguments: [:], in: nil, in: PasswordForms.world) { result in
            var body = ((try? result.get()) as? [String: Any]) ?? [:]
            body["type"] = "field"
            body["origin"] = origin.description
            if case .field(let field)? = PasswordForms.parse(body)?.message { showMenu(field.rect) } else { showMenu(nil) }
        }
    }

    static func menuTitle(for suggestion: LoginSuggestion) -> String {
        let login = suggestion.login
        return (login.username.isEmpty ? "(no username)" : login.username)
            + (suggestion.match == .sameSite ? " — \(login.displayHost)" : "")
    }

    /// A rect in the page's CSS pixels, in the web view's own coordinates (flipped, like the page).
    func viewRect(for css: CGRect, in webView: WKWebView) -> NSRect {
        let zoom = max(0.1, webView.pageZoom * webView.magnification)
        return NSRect(x: css.minX * zoom, y: css.minY * zoom, width: css.width * zoom, height: css.height * zoom)
    }

    // MARK: Right-click menu

    /// "Passwords" for a login field's right-click menu: this page's logins and, in a new-password
    /// field, a strong password. Nil when the field isn't a login field or there's nothing to offer.
    func passwordMenuItem(for tab: BrowserTab) -> NSMenuItem? {
        guard passwordWindow.mayFill, let ref = tab.passwordState.field, Date().timeIntervalSince(ref.at) < 3,
              let store = passwordStore, store.lock == nil else { return nil }
        let sub = NSMenu()
        if ref.field.kind == .new {
            if passwordWindow.mayGenerate, settings.offerToSavePasswords {
                sub.addItem(ClosureMenuItem("Use a Strong Password") { [weak self, weak tab] in
                    guard let self, let tab else { return }
                    self.useStrongPassword(in: tab, at: ref)
                })
            }
        } else {
            for suggestion in store.suggestions(for: ref.origin) {
                let login = suggestion.login
                sub.addItem(ClosureMenuItem(Self.menuTitle(for: suggestion)) { [weak self, weak tab] in
                    guard let self, let tab else { return }
                    self.fillLogin(login, in: tab, at: ref)
                })
            }
        }
        guard !sub.items.isEmpty else { return nil }
        sub.addItem(.separator())
        sub.addItem(ClosureMenuItem("Manage Passwords…") { [weak self] in self?.showPasswordSettings() })
        let item = NSMenuItem(title: "Passwords", action: nil, keyEquivalent: "")
        item.submenu = sub
        return item
    }
}
