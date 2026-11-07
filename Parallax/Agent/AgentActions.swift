import AppKit
import WebKit

/// What the local agent (Cursor's Grok bot, via the MCP bridge) can do in this window.
@MainActor
enum AgentActions {
    static func perform(_ name: String, _ args: [String: Any], store: TabStore) async -> [String: Any] {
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
            return ["ok": true, "tab": tabJSON(tab, index: (store.selectedIndex ?? 0) + 1, selected: true)]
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
            return ["ok": true, "url": url.absoluteString, "tab": tab.id.uuidString]
        case "back":
            guard let tab = page(args, store: store) else { return error("No tab") }
            tab.goBack(); return ["ok": true]
        case "forward":
            guard let tab = page(args, store: store) else { return error("No tab") }
            tab.goForward(); return ["ok": true]
        case "reload":
            guard let tab = page(args, store: store) else { return error("No tab") }
            tab.reload(); return ["ok": true]
        case "stop":
            guard let tab = page(args, store: store) else { return error("No tab") }
            tab.stop(); return ["ok": true]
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
            store.openGrokPanel()
            store.grokPanel.loadPrompt(prompt)
            return ["ok": true, "url": GrokLink.promptURL(prompt).absoluteString]
        case "read_grok":
            store.openGrokPanel()
            return await read(.web(store.grokPanel.webView))
        default:
            return error("Unknown tool \(name)")
        }
    }

    // MARK: Targets

    private enum Surface {
        case tab(BrowserTab)
        case web(WKWebView)
        var webView: WKWebView {
            switch self {
            case .tab(let tab): tab.webView
            case .web(let web): web
            }
        }
    }

    /// `target: "grok"` acts in the side panel. Otherwise a tab id, 1-based index, or the selected tab.
    private static func surface(_ args: [String: Any], store: TabStore) -> Surface? {
        if (args["target"] as? String)?.lowercased() == "grok" {
            store.openGrokPanel()
            return .web(store.grokPanel.webView)
        }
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

    // MARK: Page scripting

    private static func read(_ surface: Surface?) async -> [String: Any] {
        guard let surface else { return error("No tab") }
        let js = """
        (() => JSON.stringify({
          title: document.title || "",
          url: location.href,
          text: (document.body && document.body.innerText || "").slice(0, 20000)
        }))()
        """
        guard let raw = await evalRaw(js, webView: surface.webView),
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
        let selector = args["selector"] as? String ?? ""
        let text = args["text"] as? String ?? ""
        guard !selector.isEmpty || !text.isEmpty else { return error("Need selector or text") }
        let js = """
        (() => {
          const selector = \(json(selector));
          const text = \(json(text)).trim().toLowerCase();
          const visible = (el) => {
            const r = el.getBoundingClientRect();
            return r.width > 0 && r.height > 0;
          };
          let el = selector ? document.querySelector(selector) : null;
          if (!el && text) {
            const all = document.querySelectorAll("a, button, input, [role=button], summary, label");
            el = [...all].find((n) => visible(n) && (n.innerText || n.value || n.getAttribute("aria-label") || "").trim().toLowerCase().includes(text));
          }
          if (!el) return JSON.stringify({ok:false, error:"not found"});
          el.scrollIntoView({block:"center", inline:"center"});
          el.click();
          return JSON.stringify({ok:true, tag: el.tagName, text: (el.innerText || el.value || "").slice(0, 120)});
        })()
        """
        return await jsonResult(js, webView: surface.webView)
    }

    private static func type(_ args: [String: Any], on surface: Surface?) async -> [String: Any] {
        guard let surface else { return error("No tab") }
        guard let text = args["text"] as? String else { return error("Need text") }
        let selector = args["selector"] as? String ?? ""
        let submit = (args["submit"] as? Bool) ?? ((args["submit"] as? NSNumber)?.boolValue ?? false)
        let js = """
        (() => {
          const selector = \(json(selector));
          const text = \(json(text));
          const submit = \(submit ? "true" : "false");
          const el = selector ? document.querySelector(selector) : document.activeElement;
          if (!el) return JSON.stringify({ok:false, error:"no field"});
          el.focus();
          const proto = el.tagName === "TEXTAREA" ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
          const setter = Object.getOwnPropertyDescriptor(proto, "value")?.set;
          if (setter && ("value" in el)) setter.call(el, text);
          else if ("value" in el) el.value = text;
          else el.textContent = text;
          el.dispatchEvent(new Event("input", {bubbles:true}));
          el.dispatchEvent(new Event("change", {bubbles:true}));
          if (submit) {
            if (el.form && el.form.requestSubmit) el.form.requestSubmit();
            else el.dispatchEvent(new KeyboardEvent("keydown", {key:"Enter", code:"Enter", bubbles:true}));
          }
          return JSON.stringify({ok:true});
        })()
        """
        return await jsonResult(js, webView: surface.webView)
    }

    private static func press(_ args: [String: Any], on surface: Surface?) async -> [String: Any] {
        guard let surface else { return error("No tab") }
        guard let key = args["key"] as? String, !key.isEmpty else { return error("Need key") }
        let js = """
        (() => {
          const key = \(json(key));
          const el = document.activeElement || document.body;
          el.dispatchEvent(new KeyboardEvent("keydown", {key, bubbles:true}));
          el.dispatchEvent(new KeyboardEvent("keyup", {key, bubbles:true}));
          return JSON.stringify({ok:true, key});
        })()
        """
        return await jsonResult(js, webView: surface.webView)
    }

    private static func eval(_ script: String, on surface: Surface?) async -> [String: Any] {
        guard let surface else { return error("No tab") }
        guard script.count < 100_000 else { return error("Script too long") }
        let wrapped = "(() => { try { const v = (\(script)); return JSON.stringify({ok:true, value: v === undefined ? null : v}); } catch (e) { return JSON.stringify({ok:false, error: String(e)}); } })()"
        return await jsonResult(wrapped, webView: surface.webView)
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

    private static func jsonResult(_ js: String, webView: WKWebView) async -> [String: Any] {
        guard let raw = await evalRaw(js, webView: webView),
              let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return error("Script returned nothing")
        }
        return obj
    }

    private static func evalRaw(_ js: String, webView: WKWebView) async -> String? {
        await withCheckedContinuation { cont in
            webView.evaluateJavaScript(js) { value, _ in
                if let s = value as? String { cont.resume(returning: s) }
                else if let value { cont.resume(returning: String(describing: value)) }
                else { cont.resume(returning: nil) }
            }
        }
    }

    private static func json(_ string: String) -> String {
        (try? String(data: JSONSerialization.data(withJSONObject: [string]), encoding: .utf8)).map { "\($0.dropFirst().dropLast())" } ?? "\"\""
    }
}
