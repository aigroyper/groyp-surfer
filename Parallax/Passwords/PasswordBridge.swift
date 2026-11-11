import AppKit
import WebKit

/// Connects web pages to `PasswordStore`.
///
/// Security model:
/// - The script runs in WebKit's isolated `.defaultClient` content world, main frame only.
///   Page JavaScript can't see its functions or variables, and can't post to its message
///   handler (that handler exists only in the isolated world).
/// - The site a message belongs to comes from WebKit's `frameInfo.securityOrigin`, never from
///   anything the page reports.
/// - The page is never told what's saved. Usernames appear only in Parallax's native dropdown,
///   and a saved login is filled only after you click it.
/// - Nothing is saved or filled on plain-HTTP pages (except localhost).
///
/// This type also owns the shared content controller, so it installs the YouTube and Prime Video
/// ad-block scripts alongside the password script. Those scripts run in the page world; this one
/// stays in the isolated world.
@MainActor
final class PasswordBridge: NSObject, WKScriptMessageHandler {
    static let handlerName = "parallaxPasswords"

    /// Shared by every tab's configuration (popups inherit it from their opener), so
    /// turning the feature on or off applies to every page on its next load.
    let contentController = WKUserContentController()
    let store: PasswordStore
    let settings: BrowserSettings
    /// Resolves a message's web view to its tab.
    var tabForWebView: ((WKWebView) -> BrowserTab?)?
    var post: ((Notice) -> Void)?
    let adBlockRules = AdBlockRules()
    let notifications = WebNotificationBridge()
    /// Skips a rebuild when the panel or another unrelated setting changes.
    private var appliedScriptKey = ""

    init(store: PasswordStore, settings: BrowserSettings) {
        self.store = store
        self.settings = settings
        super.init()
        contentController.add(WeakHandler(self), contentWorld: .defaultClient, name: Self.handlerName)
        contentController.add(WeakHandler(self), contentWorld: .defaultClient, name: LinkContext.handlerName)
        contentController.add(WeakHandler(self), contentWorld: .defaultClient, name: PagePaint.handlerName)
        contentController.addScriptMessageHandler(notifications, contentWorld: .page, name: WebNotificationBridge.handlerName)
        applySettings()
    }

    /// Installs or removes the page script to match the settings.
    func applySettings() {
        let key = [
            settings.offerToSavePasswords, settings.suggestSavedLogins,
            settings.blockYouTubeAds, settings.blockPrimeVideoAds, settings.blockTrackers,
        ].map { $0 ? "1" : "0" }.joined()
        if key == appliedScriptKey { return }
        appliedScriptKey = key
        contentController.removeAllUserScripts()
        // Installed first, and always: page scripts read outerWidth during their own startup.
        contentController.addUserScript(ViewportMetrics.pageScript)
        contentController.addUserScript(LinkContext.pageScript)
        contentController.addUserScript(PagePaint.pageScript)
        if settings.passwordManagerActive {
            contentController.addUserScript(WKUserScript(source: Self.pageScript, injectionTime: .atDocumentEnd,
                                                         forMainFrameOnly: true, in: .defaultClient))
        }
        if settings.blockYouTubeAds {
            contentController.addUserScript(YouTubeAdBlock.pageScript)
        }
        if settings.blockPrimeVideoAds {
            contentController.addUserScript(PrimeVideoAdBlock.pageScript)
        }
        adBlockRules.update(identifier: YouTubeAdBlock.ruleIdentifier,
                            json: settings.blockYouTubeAds ? YouTubeAdBlock.rulesJSON : nil,
                            controller: contentController)
        adBlockRules.update(identifier: PrimeVideoAdBlock.ruleIdentifier,
                            json: settings.blockPrimeVideoAds ? PrimeVideoAdBlock.rulesJSON : nil,
                            controller: contentController)
        adBlockRules.update(identifier: TrackerBlock.ruleIdentifier,
                            json: settings.blockTrackers ? TrackerBlock.rulesJSON : nil,
                            controller: contentController)
    }

    // MARK: Messages from the page

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == LinkContext.handlerName {
            handleLink(message)
            return
        }
        if message.name == PagePaint.handlerName {
            guard message.frameInfo.isMainFrame, let webView = message.webView,
                  let tab = tabForWebView?(webView) else { return }
            tab.noteMainFramePainted()
            return
        }
        guard message.name == Self.handlerName,
              message.frameInfo.isMainFrame, let webView = message.webView,
              let tab = tabForWebView?(webView),
              let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        let origin = message.frameInfo.securityOrigin
        guard let site = LoginSite.key(scheme: origin.protocol, host: origin.host, port: origin.port) else {
            if type == "focus" { tab.autofill = nil }
            return
        }

        switch type {
        case "focus":
            tab.sawPasswordField = true
            guard settings.suggestSavedLogins,
                  let r = body["rect"] as? [String: Double],
                  let x = r["x"], let y = r["y"], let w = r["w"], let h = r["h"] else { tab.autofill = nil; return }
            let logins = store.logins(forSite: site, window: tab.controller.host?.profile)
            guard !logins.isEmpty else { tab.autofill = nil; return }
            let z = webView.pageZoom * webView.magnification
            tab.autofill = AutofillMenu(site: site, logins: logins,
                                        fieldRect: CGRect(x: x * z, y: y * z, width: w * z, height: h * z))
        case "hide":
            tab.autofill = nil
        case "username":
            if let u = body["username"] as? String, !u.isEmpty, u.count <= 256 {
                tab.recentUsername = (site, u, Date())
            }
        case "candidate":
            guard tab.acceptsPasswordSave, settings.offerToSavePasswords,
                  let password = body["password"] as? String, !password.isEmpty, password.count <= 512 else { return }
            var username = (body["username"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            // Two-step logins (username page, then password page): reuse the recent username.
            if username.isEmpty, let recent = tab.recentUsername, recent.site == site,
               Date().timeIntervalSince(recent.at) < 300 {
                username = recent.username
            }
            let candidate = LoginCandidate(site: site, username: String(username.prefix(256)), password: password)
            tab.pendingCandidate = candidate
            // Offer it when the page navigates (didFinish), or, for in-page (SPA) logins, once
            // the password is no longer sitting in a form on the page.
            checkFormGone(tab: tab, candidate: candidate, delays: [2, 4, 8])
        default:
            break
        }
    }

    private func handleLink(_ message: WKScriptMessage) {
        guard let webView = message.webView,
              let body = message.body as? [String: Any],
              let hit = LinkContext.hit(from: body),
              let tab = tabForWebView?(webView) else { return }
        LinkContext.present(hit, from: tab, host: tab.controller.host)
    }

    private func checkFormGone(tab: BrowserTab, candidate: LoginCandidate, delays: [Double]) {
        guard let delay = delays.first else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak tab] in
            guard let self, let tab, tab.pendingCandidate == candidate else { return }
            tab.webView.callAsyncJavaScript(
                "return window.__parallaxHasPassword ? window.__parallaxHasPassword(password) : false;",
                arguments: ["password": candidate.password], in: nil, in: .defaultClient
            ) { [weak self, weak tab] result in
                guard let self, let tab, tab.pendingCandidate == candidate else { return }
                if case .success(let v) = result, (v as? Bool) == true {
                    self.checkFormGone(tab: tab, candidate: candidate, delays: Array(delays.dropFirst()))
                } else {
                    self.presentPendingCandidate(for: tab)
                }
            }
        }
    }

    /// Turns a captured login into a save/update prompt, if there's anything to offer.
    func presentPendingCandidate(for tab: BrowserTab) {
        guard let c = tab.pendingCandidate else { return }
        tab.pendingCandidate = nil
        switch store.decide(c, window: tab.controller.host?.profile) {
        case .ignore: return
        case .alreadySaved(let existing): store.markUsed(existing)
        case .offerSave: tab.savePrompt = SavePrompt(candidate: c, updating: nil)
        case .offerUpdate(let existing): tab.savePrompt = SavePrompt(candidate: c, updating: existing)
        }
    }

    // MARK: Filling

    /// Fills `login` into the tab's login form. Re-checks that the page is still on the
    /// login's site, so a navigation between menu and click can't redirect the password.
    func fill(_ login: SavedLogin, into tab: BrowserTab) {
        tab.autofill = nil
        let doFill = { [weak self, weak tab] in
            guard let self, let tab else { return }
            guard LoginSite.key(for: tab.webView.url) == login.site else {
                self.post?(Notice(text: "Not filled: the page is no longer on \(login.site).", symbol: "key.slash", kind: .error))
                return
            }
            tab.webView.window?.makeFirstResponder(tab.webView)
            tab.webView.callAsyncJavaScript(
                "return window.__parallaxFill ? window.__parallaxFill(username, password) : 'none';",
                arguments: ["username": login.username, "password": login.password],
                in: nil, in: .defaultClient
            ) { [weak self] result in
                guard let self else { return }
                if case .success(let v) = result, (v as? String) == "filled" {
                    self.store.markUsed(login)
                } else {
                    self.post?(Notice(text: "Couldn’t find the login form on this page.", symbol: "key.slash", kind: .error))
                }
            }
        }
        if settings.requireAuthToFill {
            OwnerAuth.authenticate(reason: "fill your saved password for \(login.site)") { ok in if ok { doFill() } }
        } else {
            doFill()
        }
    }

    // MARK: Page script (isolated world)

    static let pageScript = #"""
    (() => {
      if (window.__parallaxFill) return;
      const send = (m) => { try { window.webkit.messageHandlers.parallaxPasswords.postMessage(m); } catch (e) {} };
      const visible = (el) => {
        if (!el || el.disabled || el.readOnly) return false;
        const r = el.getBoundingClientRect();
        if (r.width <= 0 || r.height <= 0) return false;
        const s = getComputedStyle(el);
        return s.visibility !== 'hidden' && s.display !== 'none';
      };
      const isPass = (el) => el && el.tagName === 'INPUT' && el.type === 'password';
      const isUser = (el) => el && el.tagName === 'INPUT' &&
        (['text', 'email', 'tel'].includes(el.type) || /username|email/.test(el.autocomplete || ''));
      const scopeOf = (el) => (el && el.form) || document;
      const inputs = (scope) => Array.from(scope.querySelectorAll('input')).filter(visible);
      const passwordsIn = (scope) => inputs(scope).filter(isPass);
      // Username = an autocomplete="username" field, else the last text/email field before the password.
      const usernameFor = (pass, scope) => {
        const all = inputs(scope);
        const tagged = all.find((el) => /username/.test(el.autocomplete || '') || el.autocomplete === 'email');
        if (tagged) return tagged;
        const idx = pass ? all.indexOf(pass) : all.length;
        const before = all.slice(0, idx < 0 ? all.length : idx).filter(isUser);
        return before.length ? before[before.length - 1] : null;
      };
      // The password being set: autocomplete=new-password, else the last filled password field
      // (covers old/new/confirm change-password forms).
      const chosenPassword = (scope) => {
        const ps = passwordsIn(scope).filter((p) => p.value);
        if (!ps.length) return null;
        return ps.find((p) => p.autocomplete === 'new-password') || ps[ps.length - 1];
      };
      const looksLikeLogin = (el) => isPass(el) || (isUser(el) && (passwordsIn(scopeOf(el)).length > 0 ||
        /user|login|email|account|sign/i.test((el.name || '') + (el.id || '') + (el.autocomplete || ''))));

      let lastSent = '';
      const capture = (scope) => {
        const pass = chosenPassword(scope) || chosenPassword(document);
        if (pass) {
          const user = usernameFor(pass, scopeOf(pass));
          const msg = { type: 'candidate', username: user ? user.value : '', password: pass.value };
          const sig = msg.username + '\u0000' + msg.password;
          if (sig !== lastSent) { lastSent = sig; send(msg); }
          return;
        }
        // Username-only step of a two-step login.
        const user = usernameFor(null, scope);
        if (user && user.value && looksLikeLogin(user)) send({ type: 'username', username: user.value });
      };

      document.addEventListener('submit', (e) => capture(e.target), true);
      document.addEventListener('keydown', (e) => {
        if (e.key === 'Enter' && e.target && e.target.tagName === 'INPUT') capture(scopeOf(e.target));
        if (e.key === 'Escape') send({ type: 'hide' });
      }, true);
      document.addEventListener('click', (e) => {
        const b = e.target && e.target.closest && e.target.closest('button, input[type=submit], input[type=button], [role=button]');
        if (b) capture(scopeOf(b));
      }, true);

      // Suggestions: report the focused login field's position (never its value).
      let filling = false;
      const reportFocus = (el) => {
        if (filling) return;
        if (!looksLikeLogin(el) || !visible(el)) { send({ type: 'hide' }); return; }
        const r = el.getBoundingClientRect();
        send({ type: 'focus', rect: { x: r.left, y: r.top, w: r.width, h: r.height } });
      };
      document.addEventListener('focusin', (e) => reportFocus(e.target), true);
      document.addEventListener('mousedown', (e) => {
        if (e.target === document.activeElement && looksLikeLogin(e.target)) { reportFocus(e.target); return; }
        if (!looksLikeLogin(e.target)) send({ type: 'hide' });
      }, true);
      document.addEventListener('input', () => { if (!filling) send({ type: 'hide' }); }, true);
      window.addEventListener('scroll', () => send({ type: 'hide' }), { capture: true, passive: true });
      window.addEventListener('resize', () => send({ type: 'hide' }));

      const typeInto = (el, value) => {
        el.focus();
        el.select();
        let ok = false;
        try { ok = document.execCommand('insertText', false, value); } catch (e) { ok = false; }
        if (!ok || el.value !== value) {
          Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(el, value);
          el.dispatchEvent(new Event('input', { bubbles: true }));
          el.dispatchEvent(new Event('change', { bubbles: true }));
        }
      };

      // Whether a visible password field still holds `pw` (the login form is still up).
      window.__parallaxHasPassword = (pw) => passwordsIn(document).some((p) => p.value === pw);

      // Called by Parallax after the user picks a saved login. Fills the form around the
      // focused field, else the first form with a visible password (or username) field.
      window.__parallaxFill = (username, password) => {
        filling = true;
        try {
          const active = document.activeElement;
          let scope = looksLikeLogin(active) ? scopeOf(active) : null;
          if (!scope) { const p = passwordsIn(document)[0]; scope = p ? scopeOf(p) : null; }
          if (!scope) return 'none';
          const pass = passwordsIn(scope).find((p) => p.autocomplete !== 'new-password') || passwordsIn(scope)[0] || null;
          const user = usernameFor(pass, scope);
          if (!pass && !user) return 'none';
          if (user && username) typeInto(user, username);
          if (pass) typeInto(pass, password);
          lastSent = (username || '') + '\u0000' + password; // don't offer to save what we just filled
          return 'filled';
        } finally {
          setTimeout(() => { filling = false; }, 0);
        }
      };
    })();
    """#
}

/// The native dropdown of saved logins shown under a focused login field.
struct AutofillMenu: Equatable {
    var site: String
    var logins: [SavedLogin]
    /// Field position in web-view points (top-left origin).
    var fieldRect: CGRect
}

/// "Save password?" / "Update password?" offer for the tab.
struct SavePrompt: Identifiable, Equatable {
    let id = UUID()
    var candidate: LoginCandidate
    var updating: SavedLogin?
}

/// WKUserContentController retains its handlers; this breaks the cycle.
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(ucc, didReceive: message)
    }
}
