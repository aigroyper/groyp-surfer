import AppKit
import WebKit

/// Passwords helpers for the selected tab.
///
/// - Login-form detection and filling run *on demand* through `evaluateJavaScript` /
///   `callAsyncJavaScript` in WebKit's isolated `.defaultClient` content world: no user
///   scripts are installed, and the page's own JavaScript can't see or call this code.
/// - The value to fill is passed as a script argument, never spliced into source text.
/// - Only the main frame is touched; Parallax never reads field values back from the page.
@MainActor
enum PasswordHelper {
    // MARK: Detection

    private static let detectScript = """
    (() => {
      const visible = el => {
        if (el.disabled || el.readOnly) return false;
        const r = el.getBoundingClientRect();
        const s = getComputedStyle(el);
        return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none';
      };
      return Array.from(document.querySelectorAll('input[type="password"]')).some(visible);
    })()
    """

    /// Calls back with whether the page currently shows a password field.
    static func detectLoginForm(in webView: WKWebView, completion: @escaping (Bool) -> Void) {
        guard PasswordAssist.searchTerm(for: webView.url) != nil else { completion(false); return }
        webView.evaluateJavaScript(detectScript, in: nil, in: .defaultClient) { result in
            if case .success(let v) = result, let b = v as? Bool { completion(b) } else { completion(false) }
        }
    }

    // MARK: Fill

    /// Fills the focused username/email/password field, or else the first visible password
    /// field. `execCommand('insertText')` makes the page see real typing (React, Vue etc.
    /// pick it up); the native value setter plus input/change events is the fallback.
    private static let fillScript = """
    const visible = el => {
      if (el.disabled || el.readOnly) return false;
      const r = el.getBoundingClientRect();
      const s = getComputedStyle(el);
      return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none';
    };
    const fillable = ['text', 'email', 'tel', 'password', 'search', 'url'];
    let active = document.activeElement;
    while (active && active.shadowRoot && active.shadowRoot.activeElement) active = active.shadowRoot.activeElement;
    let target = null;
    if (active && active.tagName === 'INPUT' && fillable.includes(active.type) && visible(active)) target = active;
    if (!target) target = Array.from(document.querySelectorAll('input[type="password"]')).find(visible) || null;
    if (!target) return 'none';
    target.focus();
    target.select();
    let ok = false;
    try { ok = document.execCommand('insertText', false, value); } catch (e) { ok = false; }
    if (!ok || target.value !== value) {
      const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
      setter.call(target, value);
      target.dispatchEvent(new Event('input', { bubbles: true }));
      target.dispatchEvent(new Event('change', { bubbles: true }));
    }
    if (target.type === 'password') return 'password';
    // A username went in: put the caret in the password field, so the next fill lands there.
    const scope = target.form || document;
    const next = Array.from(scope.querySelectorAll('input[type="password"]')).find(el => visible(el) && !el.value);
    if (next) { next.focus(); return 'textThenPassword'; }
    return 'text';
    """

    /// Fills from the clipboard into `tab`, posting a notice with the result.
    static func fillFromClipboard(into tab: BrowserTab, post: @escaping (Notice) -> Void) {
        if let refusal = PasswordAssist.pageAllowsFill(tab.webView.url) {
            post(Notice(text: refusal.message, symbol: "key.slash", kind: .error)); return
        }
        let pasteboard = NSPasteboard.general
        let value: String
        switch PasswordAssist.credential(fromClipboard: pasteboard.string(forType: .string)) {
        case .failure(let refusal):
            post(Notice(text: refusal.message, symbol: "key.slash", kind: .error)); return
        case .success(let v):
            value = v
        }
        let changeCount = pasteboard.changeCount
        let webView = tab.webView
        webView.window?.makeFirstResponder(webView)
        webView.callAsyncJavaScript(fillScript, arguments: ["value": value], in: nil, in: .defaultClient) { result in
            let outcome: PasswordAssist.FillOutcome
            if case .success(let v) = result, let s = v as? String, let o = PasswordAssist.FillOutcome(rawValue: s) {
                outcome = o
            } else {
                outcome = .none
            }
            switch outcome {
            case .password:
                scheduleClipboardClear(ifStill: changeCount)
                post(Notice(text: "Password filled. Clipboard clears in \(Int(PasswordAssist.clipboardClearDelay)) s.",
                            symbol: "key.fill", kind: .success))
            case .text:
                post(Notice(text: "Filled the selected field. Now copy the password and fill again (⌥⌘P).",
                            symbol: "person.text.rectangle", kind: .info))
            case .textThenPassword:
                post(Notice(text: "Username filled. The password field is ready: copy the password and press ⌥⌘P.",
                            symbol: "person.text.rectangle", kind: .info))
            case .none:
                post(Notice(text: "No login field found. Click the field you want to fill, then try again.",
                            symbol: "key.slash", kind: .error))
            }
        }
    }

    private static func scheduleClipboardClear(ifStill changeCount: Int) {
        SensitiveClipboard.clear(after: PasswordAssist.clipboardClearDelay, ifStill: changeCount)
    }

    // MARK: Passwords app

    /// Copies the site's domain (ready to paste into Passwords' search field) and opens
    /// Apple's Passwords app, or System Settings ▸ Passwords on macOS 14.
    static func openPasswordsApp(for url: URL?, post: @escaping (Notice) -> Void) {
        let term = PasswordAssist.searchTerm(for: url)
        if let term {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(term, forType: .string)
        }
        let workspace = NSWorkspace.shared
        if let app = workspace.urlForApplication(withBundleIdentifier: "com.apple.Passwords") {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            workspace.openApplication(at: app, configuration: config) { _, error in
                if error != nil {
                    Task { @MainActor in post(Notice(text: "Couldn’t open the Passwords app.", symbol: "key.slash", kind: .error)) }
                }
            }
        } else if let settings = URL(string: "x-apple.systempreferences:com.apple.Passwords-Settings.extension") {
            workspace.open(settings)
        }
        if let term {
            post(Notice(text: "Copied “\(term)”. Paste it into Passwords’ search (⌘F, ⌘V), copy what you need, then press ⌥⌘P here.",
                        symbol: "key.fill", kind: .info))
        }
    }
}

/// Clipboard writes for secrets: optionally cleared after a delay, but only if nothing new
/// was copied meanwhile.
@MainActor
enum SensitiveClipboard {
    static func copy(_ text: String, clearAfter delay: TimeInterval?) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        if let delay { clear(after: delay, ifStill: pb.changeCount) }
    }

    static func clear(after delay: TimeInterval, ifStill changeCount: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            let pb = NSPasteboard.general
            if pb.changeCount == changeCount { pb.clearContents() }
        }
    }
}
