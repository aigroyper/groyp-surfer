#if DEBUG
import AppKit
import WebKit

/// DEBUG-only scripted driver used to verify the app end-to-end and capture README
/// screenshots without Screen Recording permission. Compiled out of Release builds.
///
/// Launch with:  Parallax.app/Contents/MacOS/Parallax -NGAutomation "cmd1|cmd2|…"
/// Commands:
///   fresh              – close all tabs, start from a single start page
///   type:<text>        – submit text through the address bar logic
///   grok:<text>        – submit through the start page Grok field
///   shortcut:<id>      – click a start-page shortcut (x, youtube, americafirst, spotify, grok, amazon)
///   newtab | close | reopen | select:<n> | find:<text>
///   appearance:<system|light|dark> | grokbar:<on|off> | addshortcut:<address> | rmshortcut:<id>
///   wait:<seconds>
///   snap:<name>        – save <container tmp>/ng-automation/<name>.png
///   dump:<label>       – append tab state + a small DOM probe to automation.log
///   copy:<text> | clip – set / log the clipboard
///   fill | passwords   – Fill from Clipboard / Open Passwords (same as the menu items)
///   login              – log whether the page shows a password field
///   pagejs:<code>      – run JS in the page's own world (like the site's scripts would)
///   quit
/// Automation always runs with an in-memory session, so it never touches saved tabs.
@MainActor
enum DebugAutomation {
    static var script: [String]? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-NGAutomation"), i + 1 < args.count else { return nil }
        return args[i + 1].components(separatedBy: "|").filter { !$0.isEmpty }
    }

    static var outputDir: URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ng-automation", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func run(_ commands: [String], store: TabStore) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            log("=== run \(Date()) ===")
            for raw in commands {
                let (cmd, arg) = split(raw)
                log("> \(raw)")
                switch cmd {
                case "fresh":
                    for t in store.tabs.dropFirst() { store.closeTab(t) }
                    if let first = store.tabs.first { store.closeTab(first) }
                case "type": store.submitAddress(arg)
                case "grok": store.askAssistant(arg)
                case "connect": store.assistant.connect(arg)
                case "send": store.sendPanelDraft()
                case "shortcut":
                    if let s = store.settings.startShortcuts.first(where: { $0.id == arg }) { store.navigateSelected(to: s.url) }
                case "appearance":
                    if let a = AppAppearance(rawValue: arg) { store.settings.appearance = a }
                case "grokbar": store.settings.showAssistantPrompt = arg != "off"
                case "addshortcut": store.settings.addShortcut(title: "", address: arg)
                case "rmshortcut": store.settings.removeShortcut(id: arg)
                case "newtab": store.newTab()
                case "close": store.closeSelected()
                case "reopen": store.reopenLastClosed()
                case "select": store.select(index: Int(arg) ?? 0)
                case "focus": store.requestAddressFocus()
                case "find":
                    store.showFindBar(); store.findQuery = arg
                    try? await Task.sleep(for: .milliseconds(300))
                    store.findInPage(backwards: false)
                case "wait": try? await Task.sleep(for: .seconds(Double(arg) ?? 1))
                case "snap": await snapshot(name: arg)
                case "dump": await dump(label: arg, store: store)
                case "menus": dumpMenus()
                case "js":
                    let r = try? await store.selectedTab?.webView.evaluateJavaScript(arg)
                    log("  js -> \(String(describing: r))")
                case "sheets":
                    log("  sheets=\(NSApp.windows.compactMap { $0.attachedSheet }.map { ($0 as? NSPanel)?.title ?? String(describing: type(of: $0)) })")
                    for w in NSApp.windows { if let a = w.attachedSheet { log("  sheet text: \(a.contentView?.subviews.compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: " | ") ?? "")") } }
                case "autosave": store.downloads.debugAutoSaveDirectory = outputDir
                case "downloads":
                    for d in store.downloads.items { log("  download \(d.filename) state=\(d.state) dest=\(d.destination?.path ?? "-")") }
                    log("  sheets=\(NSApp.windows.compactMap { $0.attachedSheet }.map { String(describing: type(of: $0)) })")
                case "copy":
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(arg, forType: .string)
                case "clip": log("  clipboard=\(NSPasteboard.general.string(forType: .string)?.debugDescription ?? "nil")")
                case "fill": store.fillFromClipboard()
                case "passwords": store.openPasswords()
                case "login":
                    store.selectedTab?.refreshLoginFormState()
                    try? await Task.sleep(for: .milliseconds(300))
                    log("  hasLoginForm=\(store.selectedTab?.hasLoginForm ?? false)")
                case "notice": log("  notice=\(store.notice?.text.debugDescription ?? "nil")")
                case "pagejs":
                    let r = try? await store.selectedTab?.webView.evaluateJavaScript(arg, in: nil, contentWorld: .page)
                    log("  pagejs -> \(String(describing: r))")
                case "quit": NSApp.terminate(nil)
                default: log("unknown command \(cmd)")
                }
            }
        }
    }

    private static func dumpMenus() {
        func walk(_ menu: NSMenu, _ path: String) {
            for item in menu.items {
                if let sub = item.submenu { walk(sub, path + item.title + " ▸ ") }
                else if !item.keyEquivalent.isEmpty {
                    var m = ""
                    if item.keyEquivalentModifierMask.contains(.control) { m += "⌃" }
                    if item.keyEquivalentModifierMask.contains(.option) { m += "⌥" }
                    if item.keyEquivalentModifierMask.contains(.shift) { m += "⇧" }
                    if item.keyEquivalentModifierMask.contains(.command) { m += "⌘" }
                    log("  menu \(m)\(item.keyEquivalent.debugDescription) \(path)\(item.title)")
                }
            }
        }
        if let main = NSApp.mainMenu { walk(main, "") }
    }

    private static func split(_ s: String) -> (String, String) {
        guard let c = s.firstIndex(of: ":") else { return (s, "") }
        return (String(s[..<c]), String(s[s.index(after: c)...]))
    }

    static func log(_ line: String) {
        let url = outputDir.appendingPathComponent("automation.log")
        let data = (line + "\n").data(using: .utf8)!
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            try? data.write(to: url)
        }
    }

    private static func dump(label: String, store: TabStore) async {
        log("[\(label)] tabs=\(store.tabs.count) selected=\(store.selectedIndex ?? -1) closed=\(store.closedTabs.count)")
        for (i, t) in store.tabs.enumerated() {
            log("  [\(i)] title=\(t.displayTitle.debugDescription) url=\(t.displayURL?.absoluteString ?? "nil") loading=\(t.isLoading) loads=\(t.loadRequestCount) error=\(t.loadError?.title ?? "-") favicon=\(t.favicon != nil)")
        }
        guard let tab = store.selectedTab, !tab.isStartPage else { return }
        // Probe: what's in the page's prompt box / how many user messages exist (used to
        // verify whether Grok prefilled and/or auto-submitted a ?q= prompt).
        let js = """
        (() => {
          const ta = document.querySelector('textarea, [contenteditable="true"]');
          const box = ta ? (ta.value !== undefined ? ta.value : ta.innerText) : null;
          return JSON.stringify({ href: location.href, title: document.title,
            inputBox: box, bodyStart: (document.body ? document.body.innerText : '').slice(0, 600) });
        })()
        """
        let result = try? await tab.webView.evaluateJavaScript(js, in: nil, contentWorld: .defaultClient)
        log("  probe=\((result as? String) ?? "nil")")
    }

    private static func snapshot(name: String) async {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
              let content = window.contentView else { log("no window"); return }
        let bounds = content.bounds
        guard let rep = content.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        content.cacheDisplay(in: bounds, to: rep)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(rep)

        // WKWebView content is rendered out-of-process; composite its own snapshot on top.
        if let web = findVisibleWebView(in: content), let snap = try? await web.takeSnapshot(configuration: nil),
           !isCovered(web) {
            let frame = web.convert(web.bounds, to: content)
            image.lockFocus()
            snap.draw(in: content.isFlipped ? NSRect(x: frame.minX, y: bounds.height - frame.maxY, width: frame.width, height: frame.height) : frame)
            image.unlockFocus()
        }
        guard let tiff = image.tiffRepresentation, let bmp = NSBitmapImageRep(data: tiff),
              let png = bmp.representation(using: .png, properties: [:]) else { return }
        let url = outputDir.appendingPathComponent("\(name).png")
        try? png.write(to: url)
        log("  saved \(url.path)")
    }

    private static func findVisibleWebView(in view: NSView) -> WKWebView? {
        if let w = view as? WKWebView, w.window != nil, !w.isHiddenOrHasHiddenAncestor { return w }
        for sub in view.subviews { if let w = findVisibleWebView(in: sub) { return w } }
        return nil
    }

    /// The start page / error page overlays cover the web view; don't paint over them.
    private static func isCovered(_ web: WKWebView) -> Bool {
        web.url == nil
    }
}
#endif
