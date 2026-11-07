import WebKit

/// The collapsible Grok column. Its web view stays alive while the panel is collapsed,
/// so the conversation doesn't reload.
@MainActor
final class GrokPanelSession {
    let webView: WKWebView
    let controller: TabWebController

    init(host: TabHost) {
        controller = TabWebController(host: host)
        webView = WebViewFactory.makeWebView(configuration: host.makeWebViewConfiguration())
        webView.navigationDelegate = controller
        webView.uiDelegate = controller
    }

    func loadPrompt(_ prompt: String) {
        webView.load(URLRequest(url: GrokLink.promptURL(prompt)))
    }

    func showConnectors() {
        webView.load(URLRequest(url: GrokLink.connectors))
    }

    /// Types into the signed-in composer. Returns false when the page has no composer yet,
    /// so the caller can fall back to a `?q=` link.
    func submitToComposer(_ text: String) async -> Bool {
        if webView.url == nil {
            webView.load(URLRequest(url: GrokLink.home))
        }
        let start = Date()
        while webView.isLoading, Date().timeIntervalSince(start) < 12 {
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        let js = """
        (() => {
          const text = \(Self.json(text));
          const visible = (el) => {
            const r = el.getBoundingClientRect();
            return r.width > 0 && r.height > 0;
          };
          const fields = [...document.querySelectorAll("textarea, [contenteditable='true'], [role='textbox']")].filter(visible);
          const el = fields.sort((a, b) => b.getBoundingClientRect().bottom - a.getBoundingClientRect().bottom)[0];
          if (!el) return JSON.stringify({ok:false});
          el.focus();
          if (el.isContentEditable) {
            el.focus();
            document.execCommand("selectAll", false, null);
            const inserted = document.execCommand("insertText", false, text);
            if (!inserted) el.textContent = text;
            el.dispatchEvent(new InputEvent("input", {bubbles:true, data: text}));
          } else {
            const proto = el.tagName === "TEXTAREA" ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
            const setter = Object.getOwnPropertyDescriptor(proto, "value")?.set;
            if (setter) setter.call(el, text);
            else el.value = text;
            el.dispatchEvent(new Event("input", {bubbles:true}));
          }
          const buttons = [...document.querySelectorAll("button")].filter(visible);
          const send = buttons.find((b) => /send|submit/i.test((b.getAttribute("aria-label") || "") + " " + (b.innerText || "")));
          if (send) send.click();
          else el.dispatchEvent(new KeyboardEvent("keydown", {key:"Enter", code:"Enter", keyCode:13, which:13, bubbles:true, cancelable:true}));
          return JSON.stringify({ok:true});
        })()
        """
        let raw: String? = await withCheckedContinuation { cont in
            webView.evaluateJavaScript(js) { value, _ in
                cont.resume(returning: value as? String)
            }
        }
        guard let raw, let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return obj["ok"] as? Bool == true
    }

    private static func json(_ string: String) -> String {
        (try? String(data: JSONSerialization.data(withJSONObject: [string]), encoding: .utf8)).map { "\($0.dropFirst().dropLast())" } ?? "\"\""
    }
}
