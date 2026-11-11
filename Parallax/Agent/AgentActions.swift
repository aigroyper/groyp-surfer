import AppKit
import WebKit

/// What Grok (through the connector) and the local bot can do in this window.
@MainActor
enum AgentActions {
    private static let world = WKContentWorld.world(name: "parallax.agent")

    static func perform(_ name: String, _ args: [String: Any], store: TabStore, caller: AgentCaller = .local) async -> [String: Any] {
        if let rejected = rejectColumnTarget(name, args) { return rejected }
        if let denied = await gate(name, args, store: store, caller: caller) { return denied }
        switch name {
        case "status":
            return [
                "ok": true,
                "grokPanel": store.settings.grokPanelOpen,
                "tabs": store.tabs.count,
                "selected": store.selectedTab?.id.uuidString ?? "",
            ]
        case "list_tabs":
            return ["ok": true, "tabs": store.tabs.enumerated().map { i, tab in tabJSON(tab, index: i + 1, selected: tab.id == store.selectedID) }]
        case "new_tab":
            let url = (args["url"] as? String).flatMap(httpURL)
            let tab = store.newTab(url: url, focusAddressBar: false)
            let ready = url != nil ? await settle(tab) : true
            var body = tabJSON(tab, index: (store.selectedIndex ?? 0) + 1, selected: true)
            body["ready"] = ready
            return ["ok": true, "tab": body, "ready": ready]
        case "select_tab":
            guard let tab = resolve(args, store: store, fallbackSelected: false) else { return error("No tab matches that id or index") }
            store.select(tab)
            return ["ok": true, "tab": tab.id.uuidString]
        case "close_tab":
            guard let tab = resolve(args, store: store, fallbackSelected: true) else { return error("No tab") }
            store.closeTab(tab)
            return ["ok": true]
        case "navigate":
            guard let raw = args["url"] as? String, let url = httpURL(raw) else { return error("Need an http(s) url") }
            let tab = resolve(args, store: store, fallbackSelected: true) ?? store.selectedTab
            guard let tab else { return error("No tab") }
            store.select(tab)
            tab.load(url)
            let ready = await settle(tab)
            return ["ok": true, "url": url.absoluteString, "tab": tab.id.uuidString, "ready": ready]
        case "back":
            guard let tab = page(args, store: store) else { return error("No tab") }
            tab.goBack()
            return ["ok": true, "ready": await settle(tab)]
        case "forward":
            guard let tab = page(args, store: store) else { return error("No tab") }
            tab.goForward()
            return ["ok": true, "ready": await settle(tab)]
        case "reload":
            guard let tab = page(args, store: store) else { return error("No tab") }
            tab.reload()
            return ["ok": true, "ready": await settle(tab)]
        case "stop":
            guard let tab = page(args, store: store) else { return error("No tab") }
            tab.stop()
            return ["ok": true]
        case "read_page":
            return await read(surface(args, store: store))
        case "click":
            return await click(args, on: surface(args, store: store))
        case "type_text":
            return await type(args, on: surface(args, store: store))
        case "press_key":
            return await press(args, on: surface(args, store: store))
        case "eval":
            guard let script = args["script"] as? String, !script.isEmpty else { return error("Need script") }
            return await eval(script, on: surface(args, store: store))
        case "screenshot":
            return await shot(surface(args, store: store))
        case "grok_panel":
            switch (args["state"] as? String)?.lowercased() {
            case "open": store.openGrokPanel()
            case "collapse", "close": store.settings.grokPanelOpen = false
            default: store.toggleGrokPanel(); if store.settings.grokPanelOpen { store.openGrokPanel() }
            }
            return ["ok": true, "open": store.settings.grokPanelOpen]
        case "ask_grok":
            guard let prompt = args["prompt"] as? String, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return error("Need prompt")
            }
            return await store.askInPanel(prompt, includePage: false)
        case "read_grok":
            store.openGrokPanel()
            return ["ok": true, "text": store.grokPanel.transcript.text]
        default:
            return error("Unknown tool \(name)")
        }
    }

    /// Title, URL, page text, and control ids for the tab the user is looking at.
    static func brief(_ tab: BrowserTab) async -> (title: String, url: String, pageText: String, controls: [GrokPrompt.Control]) {
        let snapshot = await read(.tab(tab))
        let title = (snapshot["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? tab.displayTitle
        let url = (snapshot["url"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? tab.displayURL?.absoluteString ?? ""
        let pageText = snapshot["text"] as? String ?? ""
        let controls = (snapshot["elements"] as? [[String: Any]] ?? []).compactMap { item -> GrokPrompt.Control? in
            guard let id = item["id"] as? String else { return nil }
            return GrokPrompt.Control(id: id, kind: item["kind"] as? String ?? "control", label: item["label"] as? String ?? "")
        }
        return (title, url, pageText, controls)
    }

    // MARK: Permission gate

    /// The assistant column is not a web page. Click, type, and screenshot cannot target it.
    private static func rejectColumnTarget(_ name: String, _ args: [String: Any]) -> [String: Any]? {
        let pageTools: Set<String> = ["read_page", "click", "type_text", "press_key", "eval", "screenshot"]
        guard pageTools.contains(name), (args["target"] as? String)?.lowercased() == "grok" else { return nil }
        return error("The assistant column is not a web page.")
    }

    /// Nil when the action may proceed. An error dictionary when it must not.
    private static func gate(_ name: String, _ args: [String: Any], store: TabStore, caller: AgentCaller) async -> [String: Any]? {
        let host = actionHost(name, args, store: store)
        if store.settings.assistantPaused {
            AgentAudit.record(tool: name, host: host, caller: caller, decision: "paused")
            return error("The assistant is paused")
        }
        switch AgentPermission.decide(tool: name, host: host, allowedHosts: Set(store.settings.agentAllowedHosts), paused: false) {
        case .allow:
            AgentAudit.record(tool: name, host: host, caller: caller, decision: "allow")
            return nil
        case .deny:
            AgentAudit.record(tool: name, host: host, caller: caller, decision: "deny")
            return error("Scripts are off")
        case .ask:
            let choice = await store.askAgent(tool: name, detail: actionDetail(name, args, host: host), host: host)
            switch choice {
            case .once:
                AgentAudit.record(tool: name, host: host, caller: caller, decision: "allow once")
                return nil
            case .always:
                if store.profile != .private { store.settings.allowAgent(host: host) }
                AgentAudit.record(tool: name, host: host, caller: caller, decision: store.profile == .private ? "allow once" : "always")
                return nil
            case .deny:
                AgentAudit.record(tool: name, host: host, caller: caller, decision: "deny")
                return error("You denied this action")
            }
        }
    }

    private static func actionHost(_ name: String, _ args: [String: Any], store: TabStore) -> String {
        if name == "navigate" || name == "new_tab" {
            if let raw = args["url"] as? String, let url = httpURL(raw) { return AgentPermission.host(of: url) }
        }
        if (args["target"] as? String)?.lowercased() == "grok" { return "grok.com" }
        let tab = resolve(args, store: store, fallbackSelected: true) ?? store.selectedTab
        return AgentPermission.host(of: tab?.displayURL)
    }

    private static func actionDetail(_ name: String, _ args: [String: Any], host: String) -> String {
        let site = host.isEmpty ? "this tab" : host
        switch name {
        case "navigate": return "Go to \(args["url"] as? String ?? site)"
        case "new_tab": return args["url"] == nil ? "Open a new tab" : "Open a tab to \(args["url"] as? String ?? "")"
        case "close_tab": return "Close the tab on \(site)"
        case "back": return "Go back on \(site)"
        case "forward": return "Go forward on \(site)"
        case "reload": return "Reload \(site)"
        case "click":
            let which = (args["ref"] as? String) ?? (args["text"] as? String) ?? (args["selector"] as? String) ?? "a control"
            return "Click \(which) on \(site)"
        case "type_text": return "Type into \(site)"
        case "press_key": return "Press \(args["key"] as? String ?? "a key") on \(site)"
        case "eval": return "Run a script on \(site)"
        default: return "Change \(site)"
        }
    }

    // MARK: Targets

    private enum Surface {
        case tab(BrowserTab)
        var tab: BrowserTab {
            switch self {
            case .tab(let tab): tab
            }
        }
        var webView: WKWebView { tab.webView }
    }

    /// A tab id, 1-based index, or the selected tab. The assistant column is not a surface.
    private static func surface(_ args: [String: Any], store: TabStore) -> Surface? {
        guard let tab = resolve(args, store: store, fallbackSelected: true) else { return nil }
        return .tab(tab)
    }

    private static func page(_ args: [String: Any], store: TabStore) -> BrowserTab? {
        resolve(args, store: store, fallbackSelected: true)
    }

    static func resolve(_ args: [String: Any], store: TabStore, fallbackSelected: Bool) -> BrowserTab? {
        if let id = args["tab"] as? String, !id.isEmpty {
            return store.tabs.first { $0.id.uuidString == id || $0.id.uuidString.hasPrefix(id) }
        }
        if let index = int(args["index"]) {
            let i = index - 1
            return store.tabs.indices.contains(i) ? store.tabs[i] : nil
        }
        return fallbackSelected ? store.selectedTab : nil
    }

    static func httpURL(_ raw: String) -> URL? {
        if case .navigate(let url) = InputClassifier.classify(raw) { return url }
        return nil
    }

    private static func tabJSON(_ tab: BrowserTab, index: Int, selected: Bool) -> [String: Any] {
        [
            "index": index,
            "id": tab.id.uuidString,
            "title": tab.displayTitle,
            "url": tab.displayURL?.absoluteString ?? "",
            "loading": tab.isLoading,
            "selected": selected,
        ]
    }

    private static func error(_ message: String) -> [String: Any] { ["ok": false, "error": message] }

    private static func int(_ value: Any?) -> Int? {
        if let n = value as? Int { return n }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }

    /// Waits until the main frame has painted. `ready` is false when that does not happen in time.
    /// A document that is only waiting on subframes counts as ready.
    private static func settle(_ tab: BrowserTab) async -> Bool {
        try? await Task.sleep(nanoseconds: 50_000_000)
        let start = Date()
        while Date().timeIntervalSince(start) < 12 {
            if tab.mainFramePainted {
                try? await Task.sleep(nanoseconds: 120_000_000)
                return tab.mainFramePainted
            }
            if !tab.webView.isLoading {
                let state = await evalRaw("document.readyState", webView: tab.webView, isolated: true)
                if state == "complete" || state == "interactive" || state == nil {
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    return tab.mainFramePainted || !tab.webView.isLoading
                }
            }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        return tab.mainFramePainted
    }

    // MARK: Page scripting

    static var pageSnapshotSource: String { snapshotJS }

    private static let snapshotJS = """
    (() => {
      const visible = (el) => {
        const r = el.getBoundingClientRect();
        if (r.width < 2 || r.height < 2) return false;
        const s = getComputedStyle(el);
        return s.visibility !== "hidden" && s.display !== "none";
      };
      const interesting = (el) => {
        const tag = el.tagName;
        if (tag === "A" || tag === "BUTTON" || tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT" || tag === "SUMMARY") return true;
        const role = (el.getAttribute("role") || "").toLowerCase();
        if (["button","link","textbox","searchbox","combobox","checkbox","radio","menuitem","tab","switch"].includes(role)) return true;
        return el.isContentEditable === true;
      };
      const isSecret = (el) => {
        const type = (el.getAttribute("type") || "").toLowerCase();
        if (type === "password") return true;
        const ac = (el.getAttribute("autocomplete") || "").toLowerCase();
        return ac.indexOf("password") !== -1;
      };
      const labelOf = (el) => {
        const bits = [el.getAttribute("aria-label"), el.getAttribute("name"), el.getAttribute("placeholder"), el.innerText];
        if (!isSecret(el)) bits.push(el.value);
        bits.push(el.getAttribute("title"), el.getAttribute("alt"));
        const text = (bits.find((v) => v && String(v).trim()) || el.tagName).replace(/\\s+/g, " ").trim();
        return text.slice(0, 80);
      };
      const roleOf = (el) => {
        const role = (el.getAttribute("role") || "").toLowerCase();
        if (role) return role;
        const tag = el.tagName;
        if (tag === "A") return "link";
        if (tag === "BUTTON") return "button";
        if (tag === "TEXTAREA") return "textbox";
        if (tag === "SELECT") return "combobox";
        if (tag === "INPUT") {
          const type = (el.getAttribute("type") || "text").toLowerCase();
          if (type === "checkbox") return "checkbox";
          if (type === "radio") return "radio";
          if (type === "button" || type === "submit") return "button";
          return "textbox";
        }
        if (el.isContentEditable) return "textbox";
        return tag.toLowerCase();
      };
      const frames = [];
      const docs = [];
      const pushFrame = (id, url, sameOrigin, doc) => {
        frames.push({id, url: url || "", sameOrigin});
        if (sameOrigin && doc) docs.push({id, doc});
      };
      pushFrame("f0", location.href, true, document);
      const nodes = document.querySelectorAll("iframe, frame");
      for (const frame of nodes) {
        let same = false;
        let url = frame.src || "";
        let doc = null;
        try {
          doc = frame.contentDocument;
          same = !!doc;
          if (same && frame.contentWindow) url = frame.contentWindow.location.href;
        } catch (e) { same = false; doc = null; }
        pushFrame("f" + frames.length, url, same, doc);
      }
      const all = [];
      const walk = (root, frameId) => {
        const list = root.querySelectorAll ? root.querySelectorAll("*") : [];
        for (const el of list) {
          if (el.shadowRoot) walk(el.shadowRoot, frameId);
          if (interesting(el) && visible(el)) all.push({el, frameId});
        }
      };
      for (const item of docs) walk(item.doc, item.id);
      if (!globalThis.__pxRefs) globalThis.__pxRefs = new Map();
      globalThis.__pxRefs.clear();
      const elements = [];
      for (const item of all) {
        if (elements.length >= 80) break;
        const id = "e" + (elements.length + 1);
        globalThis.__pxRefs.set(id, item.el);
        elements.push({id, frame: item.frameId, role: roleOf(item.el), kind: roleOf(item.el), label: labelOf(item.el)});
      }
      const text = docs.map((item) => (item.doc.body && item.doc.body.innerText) || "").join("\\n").slice(0, 12000);
      return JSON.stringify({
        title: document.title || "",
        url: location.href,
        ready: document.readyState !== "loading",
        text,
        frames,
        elements
      });
    })()
    """

    private static func read(_ surface: Surface?) async -> [String: Any] {
        guard let surface else { return error("No tab") }
        guard let raw = await evalRaw(snapshotJS, webView: surface.webView, isolated: true),
              let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return error("Page had no document yet")
        }
        var result = obj
        result["ok"] = true
        return result
    }

    private static func click(_ args: [String: Any], on surface: Surface?) async -> [String: Any] {
        guard let surface else { return error("No tab") }
        let ref = args["ref"] as? String ?? ""
        let selector = args["selector"] as? String ?? ""
        let text = args["text"] as? String ?? ""
        guard !ref.isEmpty || !selector.isEmpty || !text.isEmpty else { return error("Need ref, selector, or text") }
        let js = """
        (() => {
          const ref = \(json(ref));
          const selector = \(json(selector));
          const text = \(json(text)).trim().toLowerCase();
          const visible = (el) => {
            const r = el.getBoundingClientRect();
            return r.width > 0 && r.height > 0;
          };
          let el = ref && globalThis.__pxRefs ? globalThis.__pxRefs.get(ref) : null;
          if (ref && !el) return JSON.stringify({ok:false, error:"ref expired, read the page again"});
          if (!el && selector) el = document.querySelector(selector);
          if (!el && text) {
            const all = [];
            const walk = (root) => {
              const nodes = root.querySelectorAll ? root.querySelectorAll("a, button, input, textarea, select, summary, [role=button], [role=link]") : [];
              for (const n of nodes) { if (n.shadowRoot) walk(n.shadowRoot); all.push(n); }
            };
            walk(document);
            el = all.find((n) => visible(n) && (n.innerText || n.value || n.getAttribute("aria-label") || "").trim().toLowerCase().includes(text));
          }
          if (!el || !el.isConnected) return JSON.stringify({ok:false, error:"not found"});
          el.scrollIntoView({block:"center", inline:"center"});
          el.click();
          return JSON.stringify({ok:true, ref, tag: el.tagName, text: (el.innerText || el.value || "").slice(0, 120)});
        })()
        """
        var result = await jsonResult(js, webView: surface.webView, isolated: true)
        result["ready"] = await settle(surface.tab)
        return result
    }

    private static func type(_ args: [String: Any], on surface: Surface?) async -> [String: Any] {
        guard let surface else { return error("No tab") }
        guard let text = args["text"] as? String else { return error("Need text") }
        let ref = args["ref"] as? String ?? ""
        let selector = args["selector"] as? String ?? ""
        let submit = (args["submit"] as? Bool) ?? ((args["submit"] as? NSNumber)?.boolValue ?? false)
        let js = """
        (() => {
          const ref = \(json(ref));
          const selector = \(json(selector));
          const text = \(json(text));
          const submit = \(submit ? "true" : "false");
          let el = ref && globalThis.__pxRefs ? globalThis.__pxRefs.get(ref) : null;
          if (ref && !el) return JSON.stringify({ok:false, error:"ref expired, read the page again"});
          if (!el) el = selector ? document.querySelector(selector) : document.activeElement;
          if (!el) return JSON.stringify({ok:false, error:"no field"});
          el.focus();
          if (el.isContentEditable) {
            el.textContent = text;
            el.dispatchEvent(new InputEvent("input", {bubbles:true, data: text}));
          } else {
            const proto = el.tagName === "TEXTAREA" ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
            const setter = Object.getOwnPropertyDescriptor(proto, "value")?.set;
            if (setter && ("value" in el)) setter.call(el, text);
            else if ("value" in el) el.value = text;
            else el.textContent = text;
            el.dispatchEvent(new Event("input", {bubbles:true}));
            el.dispatchEvent(new Event("change", {bubbles:true}));
          }
          if (submit) {
            if (el.form && el.form.requestSubmit) el.form.requestSubmit();
            else el.dispatchEvent(new KeyboardEvent("keydown", {key:"Enter", code:"Enter", bubbles:true}));
          }
          return JSON.stringify({ok:true, ref});
        })()
        """
        return await jsonResult(js, webView: surface.webView, isolated: true)
    }

    private static func press(_ args: [String: Any], on surface: Surface?) async -> [String: Any] {
        guard let surface else { return error("No tab") }
        guard let key = args["key"] as? String, !key.isEmpty else { return error("Need key") }
        let ref = args["ref"] as? String ?? ""
        let js = """
        (() => {
          const key = \(json(key));
          const ref = \(json(ref));
          let el = ref && globalThis.__pxRefs ? globalThis.__pxRefs.get(ref) : null;
          if (ref && !el) return JSON.stringify({ok:false, error:"ref expired, read the page again"});
          el = el || document.activeElement || document.body;
          el.focus();
          el.dispatchEvent(new KeyboardEvent("keydown", {key, bubbles:true}));
          el.dispatchEvent(new KeyboardEvent("keyup", {key, bubbles:true}));
          return JSON.stringify({ok:true, key, ref});
        })()
        """
        return await jsonResult(js, webView: surface.webView, isolated: true)
    }

    private static func eval(_ script: String, on surface: Surface?) async -> [String: Any] {
        guard let surface else { return error("No tab") }
        guard script.count < 100_000 else { return error("Script too long") }
        let wrapped = "(() => { try { const v = (\(script)); return JSON.stringify({ok:true, value: v === undefined ? null : v}); } catch (e) { return JSON.stringify({ok:false, error: String(e)}); } })()"
        return await jsonResult(wrapped, webView: surface.webView, isolated: false)
    }

    private static func shot(_ surface: Surface?) async -> [String: Any] {
        guard let surface else { return error("No tab") }
        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = true
        let image: NSImage? = await withCheckedContinuation { cont in
            surface.webView.takeSnapshot(with: config) { image, _ in cont.resume(returning: image) }
        }
        guard let image, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else {
            return error("Snapshot failed")
        }
        let sized = resized(rep, maxWidth: 1280)
        guard let png = sized.representation(using: .png, properties: [:]) else { return error("Encode failed") }
        return ["ok": true, "image_png_base64": png.base64EncodedString(), "bytes": png.count]
    }

    private static func resized(_ rep: NSBitmapImageRep, maxWidth: CGFloat) -> NSBitmapImageRep {
        let w = CGFloat(rep.pixelsWide)
        guard w > maxWidth, w > 0 else { return rep }
        let scale = maxWidth / w
        let size = NSSize(width: maxWidth, height: CGFloat(rep.pixelsHigh) * scale)
        guard let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                          colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: out) else { return rep }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        rep.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return out
    }

    private static func jsonResult(_ js: String, webView: WKWebView, isolated: Bool) async -> [String: Any] {
        guard let raw = await evalRaw(js, webView: webView, isolated: isolated),
              let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return error("Script returned nothing")
        }
        return obj
    }

    private static func evalRaw(_ js: String, webView: WKWebView, isolated: Bool) async -> String? {
        await withCheckedContinuation { cont in
            let finish: (Any?) -> Void = { value in
                if let s = value as? String { cont.resume(returning: s) }
                else if let value { cont.resume(returning: String(describing: value)) }
                else { cont.resume(returning: nil) }
            }
            if isolated {
                webView.evaluateJavaScript(js, in: nil, in: world) { result in
                    switch result {
                    case .success(let value): finish(value)
                    case .failure: finish(nil)
                    }
                }
            } else {
                webView.evaluateJavaScript(js) { value, _ in finish(value) }
            }
        }
    }

    private static func json(_ string: String) -> String {
        (try? String(data: JSONSerialization.data(withJSONObject: [string]), encoding: .utf8)).map { "\($0.dropFirst().dropLast())" } ?? "\"\""
    }
}
