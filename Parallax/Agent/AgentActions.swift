import AppKit
import WebKit

/// What the assistant column and a loopback terminal client can do in this window.
/// Which tools exist, and what each touches, is declared once in `AgentTool.all`.
@MainActor
enum AgentActions {
    private static let world = WKContentWorld.world(name: "parallax.agent")

    static func perform(_ name: String, _ args: [String: Any], store: TabStore, caller: AgentCaller = .local) async -> [String: Any] {
        if let rejected = rejectColumnTarget(name, args) { return rejected }
        if let id = args["tab"] as? String, matchingTabs(id, store: store).count > 1 {
            return error("That tab id matches more than one tab. Use more of the id, or the index.")
        }
        if let denied = await gate(name, args, store: store, caller: caller) { return denied }
        let watching = AgentTool.named(name)?.watchesWindow ?? false
        if watching { store.beginAgentAttention() }
        defer { if watching { store.endAgentAttention() } }
        switch name {
        case "status":
            return [
                "ok": true,
                "assistantPanelOpen": store.assistantPanelOpen,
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
        case "scroll":
            return await scroll(args, on: surface(args, store: store))
        case "click":
            return await click(args, on: surface(args, store: store))
        case "type_text":
            return await type(args, on: surface(args, store: store))
        case "press_key":
            return await press(args, on: surface(args, store: store))
        case "wait":
            return await wait(args, on: surface(args, store: store))
        case "screenshot":
            return await shot(surface(args, store: store))
        case "grok_panel":
            switch (args["state"] as? String)?.lowercased() {
            case "open": store.openAssistantPanel()
            case "collapse", "close": store.setAssistantPanelOpen(false)
            default: store.toggleAssistantPanel(); if store.assistantPanelOpen { store.openAssistantPanel() }
            }
            return ["ok": true, "open": store.assistantPanelOpen]
        case "ask_grok":
            guard let prompt = args["prompt"] as? String, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return error("Need prompt")
            }
            return await store.askInPanel(prompt)
        case "read_grok":
            store.openAssistantPanel()
            return ["ok": true, "text": store.assistant.transcript.text]
        case "create_file":
            switch AssistantFileDraft.make(name: args["name"] as? String, content: args["content"] as? String) {
            case .failure(let problem):
                return error(problem.message)
            case .success(let draft):
                return await store.saveAssistantFile(draft)
            }
        case "run_command":
            // Parallax only approves. The panel bridge, outside the sandbox, runs the command it sent here
            // once this returns approved, so the text the person saw is the text that runs.
            switch AssistantCommand.make(command: args["command"] as? String, cwd: args["cwd"] as? String) {
            case .failure(let problem):
                return error(problem.message)
            case .success(let command):
                return await store.approveAssistantCommand(command)
            }
        default:
            return error("Unknown tool \(name)")
        }
    }

    /// Title, URL, page text, and control ids for the tab the user is looking at.
    static func brief(_ tab: BrowserTab) async -> (title: String, url: String, pageText: String, controls: [AssistantBrief.Control]) {
        let snapshot = await read(.tab(tab))
        let title = (snapshot["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? tab.displayTitle
        let url = (snapshot["url"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? tab.displayURL?.absoluteString ?? ""
        let pageText = snapshot["text"] as? String ?? ""
        let controls = (snapshot["elements"] as? [[String: Any]] ?? []).compactMap { item -> AssistantBrief.Control? in
            guard let id = item["id"] as? String else { return nil }
            return AssistantBrief.Control(id: id, kind: item["kind"] as? String ?? "control", label: item["label"] as? String ?? "")
        }
        return (title, url, pageText, controls)
    }

    /// Highlighted text in the page, capped for the assistant brief.
    static func selectedText(_ tab: BrowserTab) async -> String {
        guard !tab.isStartPage else { return "" }
        let js = "(function(){ try { return String(window.getSelection ? window.getSelection().toString() : '').replace(/\\s+/g, ' ').trim().slice(0, 2000); } catch (e) { return ''; } })()"
        let raw = await evalRaw(js, webView: tab.webView, isolated: false) ?? ""
        return String(raw.prefix(AssistantBrief.selectionLimit))
    }

    /// A JPEG of the tab small enough to ride along on a Grok launch. Nil when the page cannot be snapshotted.
    static func pageJPEG(_ tab: BrowserTab) async -> String? {
        guard !tab.isStartPage else { return nil }
        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = true
        let image: NSImage? = await withCheckedContinuation { cont in
            tab.webView.takeSnapshot(with: config) { image, _ in cont.resume(returning: image) }
        }
        guard let image, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        var width: CGFloat = 960
        var quality: CGFloat = 0.5
        var encoded = jpeg(resized(rep, maxWidth: width), quality: quality)
        if (encoded?.count ?? .max) > 280_000 {
            width = 720
            quality = 0.35
            encoded = jpeg(resized(rep, maxWidth: width), quality: quality)
        }
        guard let encoded, encoded.count <= 300_000 else { return nil }
        return encoded.base64EncodedString()
    }

    private static func jpeg(_ rep: NSBitmapImageRep, quality: CGFloat) -> Data? {
        rep.representation(using: .jpeg, properties: [.compressionFactor: quality])
    }

    // MARK: Permission gate

    /// The assistant column is not a web page. Click, type, and screenshot cannot target it.
    private static func rejectColumnTarget(_ name: String, _ args: [String: Any]) -> [String: Any]? {
        guard AgentTool.named(name)?.pageTool == true, (args["target"] as? String)?.lowercased() == "grok" else { return nil }
        return error("The assistant column is not a web page.")
    }

    /// Nil when the action may proceed. An error dictionary when it must not.
    private static func gate(_ name: String, _ args: [String: Any], store: TabStore, caller: AgentCaller) async -> [String: Any]? {
        let host = actionHost(name, args, store: store)
        let grants = store.settings.agentGrants(for: store.profile)
        let access = AgentTool.named(name)?.access
        switch AgentPermission.decide(tool: name, host: host, caller: caller, grants: grants, mode: store.assistant.mode) {
        case .allow:
            AgentAudit.record(tool: name, host: host, caller: caller, decision: "allow")
            return nil
        case .deny:
            AgentAudit.record(tool: name, host: host, caller: caller, decision: "deny")
            if access == .computer {
                return error(caller == .panel
                    ? "Computer mode is off. Ask the person to switch the assistant column to Computer."
                    : "Only the assistant column can do this, in Computer mode.")
            }
            return error("Scripts are off")
        case .ask where access == .computer:
            // The panel in `perform` is the ask: a save panel for a file, a Run / Deny sheet for a command.
            AgentAudit.record(tool: name, host: host, caller: caller, decision: "ask (\(name))")
            return nil
        case .ask:
            // "Always allow" is only offered when there is a site to remember and a kind to grant.
            let kind = host.isEmpty ? nil : AgentPermission.grantKind(for: name)
            let choice = await store.askAgent(tool: name, detail: actionDetail(name, args, host: host),
                                              host: kind == nil ? "" : host, caller: caller)
            switch choice {
            case .once:
                AgentAudit.record(tool: name, host: host, caller: caller, decision: "allow once")
                return nil
            case .always:
                let remembered = kind != nil && store.profile.persistsSession
                if remembered, let kind { store.settings.allowAgent(host: host, kind: kind, profile: store.profile) }
                let label = kind == .read ? "always (read)" : "always"
                AgentAudit.record(tool: name, host: host, caller: caller, decision: remembered ? label : "allow once")
                return nil
            case .deny:
                AgentAudit.record(tool: name, host: host, caller: caller, decision: "deny")
                return error("You denied this action")
            case .timedOut:
                AgentAudit.record(tool: name, host: host, caller: caller, decision: "deny (no answer)")
                // "denied this action" is what the bridge looks for to mark the tool line denied.
                return error("Nobody answered in time, so Parallax denied this action")
            }
        }
    }

    private static func actionHost(_ name: String, _ args: [String: Any], store: TabStore) -> String {
        // Listing tabs and the chat are not about one site, so there is nothing to always-allow.
        if let access = AgentTool.named(name)?.access, access == .listing || access == .column || access == .computer { return "" }
        if name == "navigate" || name == "new_tab" {
            if let raw = args["url"] as? String, let url = httpURL(raw) { return AgentPermission.host(of: url) }
        }
        if (args["target"] as? String)?.lowercased() == "grok" { return "grok.com" }
        guard let tab = resolve(args, store: store, fallbackSelected: true) ?? store.selectedTab else { return "" }
        return AgentPermission.grantHost(of: tab.displayURL)
    }

    private static func actionDetail(_ name: String, _ args: [String: Any], host: String) -> String {
        let site = host.isEmpty ? "this tab" : AgentPermission.displayName(host)
        switch name {
        case "read_page": return "Read \(site)"
        case "screenshot": return "Take a screenshot of \(site)"
        case "navigate": return "Go to \(args["url"] as? String ?? site)"
        case "new_tab": return args["url"] == nil ? "Open a new tab" : "Open a tab to \(args["url"] as? String ?? "")"
        case "close_tab": return "Close the tab on \(site)"
        case "back": return "Go back on \(site)"
        case "forward": return "Go forward on \(site)"
        case "reload": return "Reload \(site)"
        case "click":
            let which = (args["ref"] as? String) ?? (args["text"] as? String) ?? (args["selector"] as? String) ?? "a control"
            let mode = (args["mode"] as? String) ?? "activate"
            if mode == "scroll_into_view" { return "Scroll \(which) into view on \(site)" }
            if mode == "focus" { return "Focus \(which) on \(site)" }
            return "Click \(which) on \(site)"
        case "type_text": return "Type into \(site)"
        case "press_key": return "Press \(args["key"] as? String ?? "a key") on \(site)"
        case "scroll": return "Scroll \(site)"
        case "wait": return "Wait on \(site)"
        case "list_tabs": return "See the title and address of every tab in this window"
        case "read_grok": return "Read the assistant chat"
        case "ask_grok": return "Put a message in the assistant chat"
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
        @MainActor var webView: WKWebView { tab.webView }
    }

    /// A tab id, 1-based index, or the selected tab. The assistant column is not a surface.
    private static func surface(_ args: [String: Any], store: TabStore) -> Surface? {
        guard let tab = resolve(args, store: store, fallbackSelected: true) else { return nil }
        return .tab(tab)
    }

    private static func page(_ args: [String: Any], store: TabStore) -> BrowserTab? {
        resolve(args, store: store, fallbackSelected: true)
    }

    /// Tabs whose id is `id` or starts with it. An exact id wins over prefixes.
    static func matchingTabs(_ id: String, store: TabStore) -> [BrowserTab] {
        let hits = Set(matchingIDs(id, in: store.tabs.map(\.id.uuidString)))
        return store.tabs.filter { hits.contains($0.id.uuidString) }
    }

    /// Pure part of `matchingTabs`: ids equal to `id` (case-insensitive), else ids that start with it.
    nonisolated static func matchingIDs(_ id: String, in ids: [String]) -> [String] {
        guard !id.isEmpty else { return [] }
        let needle = id.uppercased()
        if ids.contains(needle) { return [needle] }
        return ids.filter { $0.hasPrefix(needle) }
    }

    /// A tab id (or a prefix that names exactly one tab), a 1-based index, or the selected tab.
    static func resolve(_ args: [String: Any], store: TabStore, fallbackSelected: Bool) -> BrowserTab? {
        if let id = args["tab"] as? String, !id.isEmpty {
            let found = matchingTabs(id, store: store)
            return found.count == 1 ? found[0] : nil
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

    private static func double(_ value: Any?) -> Double? {
        if let n = value as? Double { return n }
        if let n = value as? Int { return Double(n) }
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String { return Double(s) }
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

    static var pageSnapshotSource: String { AgentPageScript.snapshot }

    private static func read(_ surface: Surface?) async -> [String: Any] {
        guard let surface else { return error("No tab") }
        guard let raw = await evalRaw(AgentPageScript.snapshot, webView: surface.webView, isolated: true),
              let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return error("Page had no document yet")
        }
        var result = obj
        result["ok"] = true
        return result
    }

    private static func scroll(_ args: [String: Any], on surface: Surface?) async -> [String: Any] {
        guard let surface else { return error("No tab") }
        let direction = ((args["direction"] as? String) ?? "down").lowercased()
        let amount = ((args["amount"] as? String) ?? "page").lowercased().replacingOccurrences(of: "-", with: "_")
        let to = ((args["to"] as? String) ?? "").lowercased()
        let ref = args["ref"] as? String ?? ""
        guard ["down", "up", "left", "right"].contains(direction) else { return error("direction must be down, up, left, or right") }
        guard ["page", "half", "into_view", "pixels"].contains(amount) else { return error("amount must be page, half, into_view, or pixels") }
        guard to.isEmpty || to == "top" || to == "bottom" else { return error("to must be top or bottom") }
        if amount == "into_view" && ref.isEmpty { return error("into_view needs a ref") }
        let pixels = double(args["pixels"]) ?? 800
        let js = AgentPageScript.scroll(direction: direction, amount: amount, pixels: pixels, ref: ref, to: to)
        return await jsonResult(js, webView: surface.webView, isolated: true)
    }

    private static func click(_ args: [String: Any], on surface: Surface?) async -> [String: Any] {
        guard let surface else { return error("No tab") }
        let ref = args["ref"] as? String ?? ""
        let selector = args["selector"] as? String ?? ""
        let text = args["text"] as? String ?? ""
        let mode = ((args["mode"] as? String) ?? "activate").lowercased()
        guard !ref.isEmpty || !selector.isEmpty || !text.isEmpty else { return error("Need ref, selector, or text") }
        guard ["activate", "focus", "scroll_into_view"].contains(mode) else {
            return error("mode must be activate, focus, or scroll_into_view")
        }
        let js = AgentPageScript.click(ref: ref, selector: selector, text: text, mode: mode)
        var result = await jsonResult(js, webView: surface.webView, isolated: true)
        if mode == "activate" {
            result["ready"] = await settle(surface.tab)
        }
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
          // Passwords, card details and one-time codes are typed by the person, never the assistant.
          const kind = String(el.type || "").toLowerCase();
          const ac = String(el.getAttribute && el.getAttribute("autocomplete") || "").toLowerCase();
          if (kind === "password" || /password|one-time-code|cc-/.test(ac)) {
            return JSON.stringify({ok:false, error:"This field takes a password, card detail or one-time code. Ask the person to type it."});
          }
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
        let target = ((args["target"] as? String) ?? "").lowercased()
        guard target.isEmpty || target == "page" || target == "focused" || target == "ref" else {
            return error("target must be page, focused, or ref")
        }
        let times = min(max(int(args["repeat"]) ?? 1, 1), 20)
        let js = AgentPageScript.press(key: key, ref: ref, target: target, repeatCount: times)
        return await jsonResult(js, webView: surface.webView, isolated: true)
    }

    private static func wait(_ args: [String: Any], on surface: Surface?) async -> [String: Any] {
        guard let surface else { return error("No tab") }
        let kind = ((args["for"] as? String) ?? "ready").lowercased()
        guard ["ready", "text", "ref", "url"].contains(kind) else { return error("for must be ready, text, ref, or url") }
        let text = args["text"] as? String ?? ""
        let ref = args["ref"] as? String ?? ""
        let url = args["url"] as? String ?? ""
        if kind == "text" && text.isEmpty { return error("Need text") }
        if kind == "ref" && ref.isEmpty { return error("Need ref") }
        if kind == "url" && url.isEmpty { return error("Need url") }
        let timeout = min(max(int(args["timeoutMs"]) ?? 10_000, 0), 20_000)
        let js = AgentPageScript.waitProbe(kind: kind, text: text, ref: ref, url: url)
        let start = Date()
        while true {
            if await evalRaw(js, webView: surface.webView, isolated: true) == "yes" {
                return ["ok": true, "for": kind]
            }
            if Date().timeIntervalSince(start) * 1000 >= Double(timeout) {
                return ["ok": false, "error": "timed out", "for": kind]
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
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
