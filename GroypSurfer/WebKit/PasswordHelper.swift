import AppKit
import WebKit

/// Whether the selected page shows a password field, so a login page's form state stays out of
/// the saved session. Runs on demand in WebKit's isolated `.defaultClient` world and never reads
/// a field's value. Saving and filling logins is the password manager (`PasswordForms`,
/// `TabStore+Passwords`).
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
}

/// Clipboard writes for secrets: optionally cleared after a delay, but only if nothing new
/// was copied meanwhile.
@MainActor
enum SensitiveClipboard {
    static func copy(_ text: String, clearAfter delay: TimeInterval?) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        // Clipboard managers that honor this marker don't keep the item.
        pb.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        if let delay { clear(after: delay, ifStill: pb.changeCount) }
    }

    static func clear(after delay: TimeInterval, ifStill changeCount: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            let pb = NSPasteboard.general
            if pb.changeCount == changeCount { pb.clearContents() }
        }
    }
}
