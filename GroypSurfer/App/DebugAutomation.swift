#if DEBUG
import AppKit
import WebKit

/// DEBUG-only scripted driver used to verify the app end-to-end and capture README
/// screenshots without Screen Recording permission. Compiled out of Release builds.
///
/// Launch with:  Groyp Surfer.app/Contents/MacOS/Groyp Surfer -NGAutomation "cmd1|cmd2|…"
/// Commands:
///   fresh              – close all tabs, start from a single start page
///   type:<text>        – submit text through the address bar logic
///   grok:<text>        – submit through the start page Grok field
///   shortcut:<id>      – click a start-page shortcut (x, youtube, americafirst, spotify, grok, amazon)
///   newtab | close | reopen | select:<n> | find:<text>
///   theme:<id> | radius:<points>  – apply a theme / set the corner radius
///   winsize:<w>x<h> | scrollpage:<y> – resize the window / scroll the page's main scroll view
///   appearance:<system|light|dark> | grokbar:<on|off> | addshortcut:<address> | rmshortcut:<id>
///   shortcuteditor     – open the New Tab page's "Add shortcut" dialog
///   panel:<on|off>     – open or close the assistant column
///   sidepanel:<show|hide|toggle> | sidepanelsite:<address> | sidepanelbutton:<on|off> | sidepanelstate
///                      – the side panel website column: show it, set its site / toolbar button (saved), log it
///   localpresets       – log which local model presets (Ollama, LM Studio, llama.cpp) answer
///   browsermenu:<page> – open the ⋮ menu at main|profiles|tabs|history|more|find|share|help|bookmarks
///   menu:<plus|models|sessions|off> – open one of the assistant column's menus
///   attach:<path>      – attach a file to the assistant composer
///   blockdownloads:<on|off> – Advanced security measures ▸ Block all downloads (saved; turn it off again)
///   hidetab:<n> | unhidetab:<n> | hiddentabs – hide or show tab n / open the hidden-tabs list
///   addbookmark:<title>,<url> – add a bookmark to the bookmarks bar
///   wallpaper:<file>   – New Tab backdrop from an image already in the themes folder
///   click:<x>,<y>[,cmd|shift] – real click at a window point (top-left origin, like snap's PNG at 1x)
///   clickhidden | hoverhidden | clickhiddenrow:<n> – real click / hover on the hidden-tabs button, click a list row
///   wait:<seconds>
///   appmenu | about:<name> – log the application menu's titles / open the About panel and save it as <name>.png
///   snap:<name>        – save <container tmp>/ng-automation/<name>.png (the current window)
///   use:<n> | profilewindow[:<id>] | themes – target window n / open a window in a new profile
///                      (or <id>) / log each window's theme
///   dump:<label>       – append tab state + a small DOM probe to automation.log
///   copy:<text> | clip – set / log the clipboard
///   fill | passwords   – Edit ▸ Fill Password / Passwords… (same as the menu items)
///   pw…                – the password manager: see DebugAutomation+Passwords.swift
///   login              – log whether the page shows a password field
///   pagejs:<code>      – run JS in the page's own world (like the site's scripts would)
///   draft:<text>       – focus the address bar and type text (logs suggestions)
///   pick:<n>[,cmd|,cmdshift] – real click on suggestion row n
///   transcript         – log the assistant column's items (role, tool, state, text)
///   split | splitwith:<n> | unsplit | unsplitpane | panefocus:<±1> | splitstate – Split View
///   drag:<x1>,<y1>,<x2>,<y2> – real press, drag and release between window points
///   allowtask – "Allow for this task" for the running turn
///   turn:<prompt> | turnend | agentopen:<url> | agentstate | agentshot:<name> | agentjs:<code> | agenttool:<name> <json>
///                      – an assistant turn without a model: the tabs it opens, works in, and closes
///   extload:<path> | extlist | extaction:<n> | extpopup | extoptions:<n> | extremove:<n> | extenable:<n>,<on|off> | extscan
///                      – web extensions (scripted runs keep their own extension list)
///   sitejs:<host>,<on|off> – per-site JavaScript (saved; turn it on again)
///   pdfmarkup | pdftool:<tool> | pdfmark:<tool>,<text> | pdfnote:<x>,<y>,<text> | pdfundo | pdfsave:<path> | pdfstate | pdfdone
///                      – Annotate on a PDF tab
///   importbrowser:<folder>[,<profile n>] | historycount – import from a Chromium folder the app can read
///   sheetbutton:<title> | sheettext:<text> – press a button / type into the field of the sheet on screen
///   sharestate         – log the tab's screen-sharing state
///   suspendtab:<n>     – suspend tab n's media the way parking a quiet background tab does
///   notes | notesopen:<relative path> | notesjs:<code> | notesmd | notestree | openmd:<path> | notesclip
///                      – Notes (scripted runs pass -NotesFolder <dir> to keep away from real notes)
///   record[:<title>] | recordstop | recordstate | recordformat:<mp3|m4a> | recordmic:<on|off>
///                      – meeting recording (scripted runs pass -RecordingFolder <dir>)
///   fsenter:<selector> | fsprobe | fsclick:<x>,<y> | appdeactivate | appactivate
///                      – element fullscreen: enter it, log windows and key state, click in its window
///   sitemap | settingspage:<general|privacy|security|…> | torstate | filterstate
///   pressure:<normal|warning|critical> | idle:<n>,<minutes> – Memory Saver's low-memory handling
///   sleepall | mem | mark:<label> | closeothers | muteall | closewindow | live
///                      – memory checks: sleep background tabs, log footprints, a sync line for
///                        scripts/memory_bench.py, close all but the selected tab, mute every tab,
///                        close this window, log how many tabs, web views and windows are still alive
///                      – open the Site Map column / a Settings page, log Tor's / the filter lists' state
///   shieldsstate | shieldset:<name>,<value> | minimize | deminimize | hideapp | unhideapp | fakevideo
///                      – Shields and window-hide picture in picture (DebugAutomation+Shields.swift)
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
            // `use:<n>` points the commands after it at window n of the app.
            var store = store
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
                case "choose":
                    let parts = arg.split(separator: "/", maxSplits: 1).map(String.init)
                    store.assistant.choose(backend: parts.first ?? "", model: parts.count > 1 ? parts[1] : "")
                case "send": store.sendPanelDraft()
                case "shortcut":
                    if let s = store.settings.startShortcuts.first(where: { $0.id == arg }) { store.navigateSelected(to: s.url) }
                case "appearance":
                    if let a = AppAppearance(rawValue: arg) { store.settings.appearance = a }
                case "theme":
                    let themes = store.settings.theme
                    if let t = themes.allThemes.first(where: { $0.id == arg }) { themes.apply(t) }
                case "radius":
                    if let r = Double(arg) { store.settings.theme.update { $0.cornerRadius = r } }
                case "corners": if let c = CornerStyle(rawValue: arg) { store.settings.theme.setCornerStyle(c) }
                case "titlefont": if let f = TitleFontPreset(rawValue: arg) { store.settings.theme.setTitleFont(f) }
                case "bodyfont": if let f = BodyFontPreset(rawValue: arg) { store.settings.theme.setBodyFont(f) }
                case "tabplacement": if let p = TabPlacement(rawValue: arg) { store.settings.tabPlacement = p }
                case "scrollpage":
                    // Scrolls the tallest SwiftUI/AppKit scroll view in the window (a settings page) to y.
                    func scrolls(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? [] + v.subviews.flatMap(scrolls) }
                    if let root = store.window?.contentView,
                       let sv = scrolls(root).max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }) {
                        sv.contentView.scroll(to: NSPoint(x: 0, y: Double(arg) ?? 0))
                        sv.reflectScrolledClipView(sv.contentView)
                    }
                case "winsize":
                    let wh = arg.split(separator: "x").compactMap { Double($0) }
                    if wh.count == 2, let w = store.window {
                        w.setFrame(NSRect(x: w.frame.minX, y: w.frame.maxY - wh[1], width: wh[0], height: wh[1]), display: true)
                    }
                case "grokbar": store.settings.showAssistantPrompt = arg != "off"
                case "panel": store.setAssistantPanelOpen(arg != "off")
                case "sidepanel":
                    switch arg {
                    case "hide": SidePanel.shared.hide()
                    case "toggle": SidePanel.shared.toggle(in: store)
                    default: SidePanel.shared.show(in: store)
                    }
                case "sidepanelsite":
                    log("  set: \(SidePanelPrefs.shared.setSite(arg))")
                case "sidepanelbutton": SidePanelPrefs.shared.showButton = arg != "off"
                case "sidepanelstate":
                    let prefs = SidePanelPrefs.shared, panel = SidePanel.shared
                    log("  site=\(prefs.siteURL.absoluteString) label=\(prefs.siteLabel) button=\(prefs.showButton) shown=\(panel.isShown(in: store)) page=\(panel.pageURL?.absoluteString ?? "-")")
                case "localpresets":
                    for preset in LocalModelPreset.allCases {
                        log("  \(preset.name) \(preset.endpoint): \(await LocalPresetProbe.answers(preset.endpoint) ? "answering" : "no answer")")
                    }
                case "mode": store.assistant.mode = AssistantMode(rawValue: arg) ?? .search
                case "newwindow": store.app?.openWindow(profile: arg == "private" ? .private : arg == "tor" ? .tor : store.profile)
                case "sitemap": store.showSiteMap()
                case "settingspage": store.showSettings(SettingsTab(rawValue: arg) ?? SettingsTab(slug: arg) ?? .general)
                case "torstate": log("  tor \(TorLauncher.shared.state)")
                case "pressure":
                    // `pressure:<normal|warning|critical>` acts as if macOS reported it.
                    let level: MemorySaver.Pressure = arg == "critical" ? .critical : arg == "warning" ? .warning : .normal
                    store.app?.memoryPressureChanged(level)
                    log("  pressure \(level) asleep=\((store.app?.stores ?? [store]).flatMap(\.tabs).filter(\.isAsleep).map(\.displayTitle))")
                case "idle":
                    // `idle:<n>,<minutes>` pretends tab n was last used that many minutes ago.
                    let parts = arg.split(separator: ",").compactMap { Double($0) }
                    if parts.count == 2, store.tabs.indices.contains(Int(parts[0])) {
                        store.tabs[Int(parts[0])].lastActiveAt = Date().addingTimeInterval(-parts[1] * 60)
                    }
                case "filterstate":
                    let lists = FilterListStore.shared
                    log("  status=\(lists.status) downloading=\(lists.downloading.sorted()) now=\(Date())")
                    for (id, s) in lists.states.sorted(by: { $0.key < $1.key }) {
                        log("  \(id) updated=\(s.updated.map { "\($0)" } ?? "nil") error=\(s.error ?? "-")")
                    }
                case "windows":
                    for (i, s) in (store.app?.stores ?? [store]).enumerated() {
                        log("window \(i) \(s.profile.rawValue) panel=\(s.assistantPanelOpen ? "open" : "closed") draft=\(s.assistant.draft.debugDescription)")
                    }
                case "menu":
                    store.assistant.openMenu = switch arg {
                    case "plus": .plus
                    case "models": .models
                    case "sessions": .sessions
                    case "usage": .usage
                    default: nil
                    }
                case "attach":
                    store.assistant.attach(urls: [URL(fileURLWithPath: arg)])
                    if !store.assistant.attachmentNotice.isEmpty { log("  notice: \(store.assistant.attachmentNotice)") }
                case "addshortcut": store.settings.addShortcut(title: "", address: arg)
                case "rmshortcut": store.settings.removeShortcut(id: arg)
                case "addnamedshortcut":
                    // `addnamedshortcut:<name>,<address>`
                    let parts = arg.split(separator: ",", maxSplits: 1).map(String.init)
                    if parts.count == 2 { store.settings.addShortcut(title: parts[0], address: parts[1]) }
                case "startsearch": store.settings.showStartSearch = arg != "off"
                case "startshortcuts": store.settings.showStartShortcuts = arg != "off"
                case "startrecents": store.settings.showStartRecents = arg != "off"
                case "startclock": store.settings.showStartClock = arg != "off"
                case "shortcutsize": store.settings.shortcutSize = ShortcutSize(rawValue: arg) ?? .medium
                case "siteart": store.settings.showSiteArt = arg != "off"
                case "engine": store.settings.searchEngine = SearchEngine(rawValue: arg) ?? .default
                case "enginemenu": NotificationCenter.default.post(name: .debugStartSearch, object: "menu")
                case "startask": NotificationCenter.default.post(name: .debugStartSearch, object: "ask:" + (arg == "off" ? "off" : "on"))
                case "starttype": NotificationCenter.default.post(name: .debugStartSearch, object: arg)
                case "ntlook":
                    // `ntlook:<sharp|medium|round>,<serif|tech|system>[,<system|geist|mono>]` sets the look presets.
                    let parts = arg.split(separator: ",").map(String.init)
                    if let c = parts.first.flatMap(CornerStyle.init(rawValue:)) { store.settings.theme.setCornerStyle(c) }
                    if parts.count > 1, let t = TitleFontPreset(rawValue: parts[1]) { store.settings.theme.setTitleFont(t) }
                    if parts.count > 2, let b = BodyFontPreset(rawValue: parts[2]) { store.settings.theme.setBodyFont(b) }
                case "seedhistory":
                    // A few visits at different times, so the new tab's Recent rows have something to show.
                    let seeds: [(String, String, Double)] = [
                        ("https://github.com/WebKit/WebKit", "WebKit/WebKit: Home of the WebKit project", 12),
                        ("https://x.com/home", "Home / X", 50),
                        ("https://www.youtube.com/watch?v=dQw4w9WgXcQ", "Building a browser engine from scratch", 190),
                        ("https://news.ycombinator.com/", "Hacker News", 60 * 26),
                        ("https://www.perplexity.ai/search?q=gpc", "How does Global Privacy Control work?", 60 * 24 * 3),
                    ]
                    for (u, t, m) in seeds { if let url = URL(string: u) { store.history?.record(url: url, title: t, at: Date().addingTimeInterval(-m * 60)) } }
                case "newtab": store.newTab()
                case "firstrun": // show | skip | state – the first-run questions (FirstRunView.swift)
                    if arg == "show" { store.settings.finishedFirstRun = false }
                    if arg == "skip" { FirstRunFlow.skip(store.settings) }
                    log("  firstrun finished=\(store.settings.finishedFirstRun) step=\(FirstRunSession.of(store.settings).flow.step.rawValue)")
                case "firstrunstep": if let step = FirstRunFlow.Step(rawValue: arg) { FirstRunSession.of(store.settings).flow.go(to: step) }
                case "firstrunkey": // left | right | up | down | return | esc, through the screen's own key handling
                    let codes: [String: UInt16] = ["left": 123, "right": 124, "down": 125, "up": 126, "return": 36, "esc": 53]
                    if let code = codes[arg] { _ = FirstRunView.handleKey(code, session: .of(store.settings), settings: store.settings, store: store) }
                case "firstrunpick": // tabs,side | corners,sharp | title,tech | body,geist | size,large | search,brave
                    let kv = arg.split(separator: ",").map(String.init)
                    let s = store.settings, v = kv.count > 1 ? kv[1] : ""
                    switch kv.first {
                    case "tabs": if let p = TabPlacement(rawValue: v) { s.tabPlacement = p }
                    case "corners": if let c = CornerStyle(rawValue: v) { s.theme.setCornerStyle(c) }
                    case "title": if let f = TitleFontPreset(rawValue: v) { s.theme.setTitleFont(f) }
                    case "body": if let f = BodyFontPreset(rawValue: v) { s.theme.setBodyFont(f) }
                    case "size": if let z = ShortcutSize(rawValue: v) { s.shortcutSize = z }
                    case "search": if let e = SearchEngine(rawValue: v) { s.searchEngine = e }
                    case "clock": s.showStartClock = v != "off"
                    default: break
                    }
                case "close": store.closeSelected()
                case "reopen": store.reopenLastClosed()
                case "select": store.select(index: Int(arg) ?? 0)
                case "focus": store.requestAddressFocus()
                case "find":
                    store.showFindBar(); store.findQuery = arg
                    try? await Task.sleep(for: .milliseconds(300))
                    store.findInPage(backwards: false)
                case "wait": try? await Task.sleep(for: .seconds(Double(arg) ?? 1))
                case "snap": await snapshot(name: arg, window: store.window,
                                              covered: Set(store.tabs.filter { $0.loadError != nil }.map { ObjectIdentifier($0.webView) }))
                case "use":
                    if let stores = store.app?.stores, let n = Int(arg), stores.indices.contains(n) { store = stores[n] }
                case "profilewindow":
                    // Opens a window in the Work profile (or the profile named by id).
                    if arg.isEmpty { _ = store.app?.createProfile(name: "Automation") }
                    else { store.app?.openWindow(profile: BrowserProfile(rawValue: arg) ?? .work) }
                case "themes":
                    for (i, s) in (store.app?.stores ?? [store]).enumerated() {
                        log("window \(i) \(s.profile.rawValue) theme=\(s.settings.theme.spec.id) mode=\(s.settings.appearance.rawValue) windowAppearance=\(s.window?.appearance?.name.rawValue ?? "nil") bg=\(s.window.map { ThemeManager.forWindow($0).spec.id } ?? "-")")
                    }
                case "dump": await dump(label: arg, store: store)
                case "menus": dumpMenus()
                case "appmenu":
                    // The application menu's items by title (About, Hide and Quit carry the app's name).
                    let items = NSApp.mainMenu?.items.first?.submenu?.items.filter { !$0.isSeparatorItem } ?? []
                    log("  app menu \(NSApp.mainMenu?.items.first?.title ?? "-"): " + items.map(\.title).joined(separator: " | "))
                case "about":
                    // The standard About panel, saved as <arg>.png.
                    let before = Set(NSApp.windows.map(ObjectIdentifier.init))
                    NSApp.orderFrontStandardAboutPanel(nil)
                    try? await Task.sleep(for: .milliseconds(600))
                    let panel = NSApp.windows.first { !before.contains(ObjectIdentifier($0)) && $0.isVisible }
                    log("  about panel \(panel?.title ?? "none")")
                    if let panel { await snapshot(name: arg, window: panel); panel.close() }
                case "sleepall": store.sleepIdleTabs(force: true)
                case "mark":
                    // A sync point for scripts/memory_bench.py, which samples memory when it sees this line.
                    log("MARK \(arg) \(Date().timeIntervalSince1970)")
                case "closeothers":
                    for t in store.tabs where t.id != store.selectedID { store.closeTab(t) }
                case "muteall":
                    for t in (store.app?.stores ?? [store]).flatMap(\.tabs) { t.setMuted(true) }
                case "closewindow": store.window?.close()
                case "live":
                    // Objects still alive, after a short wait for autorelease pools to drain.
                    try? await Task.sleep(for: .milliseconds(500))
                    log("  live tabs=\(LiveObjects.tabs.allObjects.count) webviews=\(LiveObjects.webViews.allObjects.count) stores=\(LiveObjects.stores.allObjects.count) windows=\(store.app?.stores.count ?? 1)")
                case "mem":
                    log("  app \(TabMemory.appFootprint.map(TabMemory.format) ?? "nil")")
                    for (i, t) in store.tabs.enumerated() {
                        log("  tab \(i) asleep=\(t.isAsleep) canSleep=\(t.canSleep) mayAutoSleep=\(store.mayAutoSleep(t)) loading=\(t.isLoading)/\(t.webView.isLoading) audible=\(t.isAudible) muted=\(t.isAudioMuted) formEdits=\(t.hasFormEdits) state=\(await t.webView.requestMediaPlaybackState().rawValue) sound=\(t.isPlayingAudio.map(String.init) ?? "nil") pip=\(t.isPictureInPicture) error=\(t.loadError != nil) pid=\(TabMemory.processID(of: t.webView).map(String.init) ?? "nil") mem=\(TabMemory.footprint(of: t).map(TabMemory.format) ?? "nil") url=\(t.displayURL?.absoluteString ?? "-") back=\(t.canGoBack) title=\(t.displayTitle)")
                    }
                case "js":
                    let r = try? await store.selectedTab?.webView.evaluateJavaScript(arg)
                    log("  js -> \(String(describing: r))")
                case "pip": store.togglePictureInPicture()
                case "livechat": store.toggleLiveChat()
                case "chatsnap": await snapshot(name: arg, window: LiveChatPopout.shared.debugPanel)
                case "chatjs":
                    let r = try? await LiveChatPopout.shared.debugWebView?.evaluateJavaScript(arg)
                    log("  chatjs -> \(String(describing: r))")
                case "chatstate": log("  chat open=\(LiveChatPopout.shared.isOpen) source=\(String(describing: LiveChatPopout.shared.source)) withFloat=\(LiveChatPopout.shared.openedWithFloat != nil)")
                case "pipstate":
                    for (i, t) in store.tabs.enumerated() { log("  tab \(i) pip=\(t.isPictureInPicture) auto=\(t.floatedAutomatically) playing=\(t.isPlayingVideo) muted=\(t.isAudioMuted) asleep=\(t.isAsleep) setting=\(store.settings.autoPictureInPicture)") }
                case "assistantpage": store.openAssistantPage()
                case "usage":
                    // Usage per turn, the thread's context, plan limits, and the activity list.
                    for turn in store.assistant.transcript.turns() {
                        log("  turn \(turn.id.prefix(8)): \(store.assistant.transcript.usageLine(turn: turn.id) ?? "no usage")")
                    }
                    if let u = store.assistant.transcript.latestUsage { log("  context=\(u.context) window=\(u.window) model=\(u.model)") }
                    for (backend, plan) in AssistantPlanUsage.shared.limits.sorted(by: { $0.key < $1.key }) {
                        log("  limits \(backend): \(plan.windows.map { "\($0.label) \(Int($0.used * 100))%" }) note=\(plan.note)")
                    }
                    log("  signedIn=\(store.assistant.status.signedIn ?? [:])")
                    for item in store.assistant.activity {
                        log("  activity \(item.kind) \(item.state) \(item.title.prefix(80)) out=\(item.output.count)")
                    }
                case "limits": store.assistant.refreshPlanLimits(arg.isEmpty ? store.settings.assistantBackend : arg)
                case "transcript":
                    for item in store.assistant.transcript.items {
                        let tool = item.role == .tool ? " \(item.line) [\(item.toolState)]" : ""
                        log("  \(item.role)\(tool): \(item.role == .tool ? "" : item.text.prefix(1500))")
                    }
                case "sheets":
                    log("  sheets=\(NSApp.windows.compactMap { $0.attachedSheet }.map { ($0 as? NSPanel)?.title ?? String(describing: type(of: $0)) })")
                    for w in NSApp.windows { if let a = w.attachedSheet { log("  sheet text: \(a.contentView?.subviews.compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: " | ") ?? "")") } }
                case "showdownloads": store.isDownloadsVisible = true
                case "blockdownloads": store.settings.security.blockDownloads = arg != "off"
                case "browsermenu":
                    NotificationCenter.default.post(name: BrowserMenuPage.debugOpen, object: store,
                                                    userInfo: ["page": BrowserMenuPage.debugPage(arg)])
                case "bookmarkbubble": store.toggleBookmark()
                case "shortcuteditor": NotificationCenter.default.post(name: .debugOpenShortcutEditor, object: nil)
                case "esc":
                    if let key = NSApp.windows.first(where: { $0.isVisible && $0.parent != nil }) ?? NSApp.keyWindow, let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                        timestamp: 0, windowNumber: key.windowNumber, context: nil, characters: "\u{1b}",
                        charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) { NSApp.postEvent(e, atStart: false) }
                case "popups":
                    for w in NSApp.windows where w.isVisible {
                        for c in w.childWindows ?? [] where c.isVisible {
                            log("  popup \(NSStringFromRect(c.frame)) in window \(NSStringFromRect(w.frame)) inside=\(w.frame.contains(c.frame))")
                        }
                    }
                case "autosave": store.downloads.debugAutoSaveDirectory = outputDir
                case "downloads":
                    for d in store.downloads.items { log("  download \(d.filename) state=\(d.state) dest=\(d.destination?.path ?? "-")") }
                    log("  sheets=\(NSApp.windows.compactMap { $0.attachedSheet }.map { String(describing: type(of: $0)) })")
                case "copy":
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(arg, forType: .string)
                case "clip": log("  clipboard=\(NSPasteboard.general.string(forType: .string)?.debugDescription ?? "nil")")
                case "fill": store.fillPasswordCommand()
                case "passwords": store.showPasswordSettings()
                case "login":
                    store.selectedTab?.refreshLoginFormState()
                    try? await Task.sleep(for: .milliseconds(300))
                    log("  hasLoginForm=\(store.selectedTab?.hasLoginForm ?? false)")
                case "notice": log("  notice=\(store.notice?.text.debugDescription ?? "nil")")
                case "suspendtab":
                    // What parking a quiet background tab does (TabStore.park → suspendBecauseHidden).
                    if let i = Int(arg), store.tabs.indices.contains(i) {
                        store.tabs[i].suspendBecauseHidden()
                        log("  suspended tab \(i)")
                    }
                case "pagejs":
                    let r = try? await store.selectedTab?.webView.evaluateJavaScript(arg, in: nil, contentWorld: .page)
                    log("  pagejs -> \(String(describing: r))")
                case "rightclick": await rightClick(selector: arg, store: store)
                case "hovertab", "hoverclose":
                    // Fakes the pointer entering tab N's title (hovertab) or its close button (hoverclose).
                    func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
                    let views = store.window?.contentView.map(all) ?? []
                    let handles = views.compactMap { $0 as? TabDragHandle.HandleView }
                    let i = Int(arg) ?? 0
                    if store.tabs.indices.contains(i), let handle = handles.first(where: { $0.tabID == store.tabs[i].id }) {
                        if cmd == "hovertab" {
                            handle.onHover?(true)
                        } else if let pill = handle.superview,
                                  let close = views.compactMap({ $0 as? TitlebarButton.ButtonView })
                                    .filter({ $0.toolTip == "Close Tab (⌘W)" })
                                    .min(by: { abs($0.convert(NSPoint.zero, to: nil).x - handle.convert(NSPoint(x: handle.bounds.maxX, y: 0), to: nil).x)
                                             < abs($1.convert(NSPoint.zero, to: nil).x - handle.convert(NSPoint(x: handle.bounds.maxX, y: 0), to: nil).x) }) {
                            _ = pill
                            close.onHover?(true)
                        }
                    }
                case "hovered": log("  hoveredLink=\(store.selectedTab?.hoveredLink?.debugDescription ?? "nil")")
                case "history":
                    let back = store.selectedTab?.historyMenu(forward: false).map { "\($0.delta):\($0.title)" } ?? []
                    let fwd = store.selectedTab?.historyMenu(forward: true).map { "\($0.delta):\($0.title)" } ?? []
                    log("  back=\(back) forward=\(fwd)")
                case "gohistory": store.selectedTab?.goHistory(delta: Int(arg) ?? 0)
                case "viewsource": store.viewSource()
                case "inspect": store.showDeveloperTools(console: arg == "console")
                case "draft": await typeInAddressField(arg, store: store)
                case "keys":
                    // Types one character at a time at the caret, as a person would.
                    guard let editor = store.window?.firstResponder as? NSTextView else { log("  not editing"); break }
                    for ch in arg {
                        editor.insertText(String(ch), replacementRange: editor.selectedRange())
                        try? await Task.sleep(for: .milliseconds(150))
                    }
                    log("  field=\(editor.string) selection=\(NSStringFromRange(editor.selectedRange())) suggestions=\(store.historySuggestions().map(\.url.absoluteString))")
                case "enter":
                    (store.window?.firstResponder as? NSTextView)?.insertNewline(nil)
                case "fieldmenu":
                    guard let editor = store.window?.firstResponder as? NSTextView,
                          let event = NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                         windowNumber: store.window?.windowNumber ?? 0, context: nil,
                                                         eventNumber: 0, clickCount: 1, pressure: 1) else { log("  not editing"); break }
                    log("  menu=\(editor.menu(for: event)?.items.map(\.title) ?? [])")
                case "findstate": log("  find=\(store.findQuery) \(store.findMatchIndex) of \(store.findMatchCount) matched=\(store.lastFindMatched)")
                case "findnext": store.findInPage(backwards: false)
                case "findprev": store.findInPage(backwards: true)
                case "itp": log("  itp=\(PrivacyControls.trackingPreventionIsOn(store.dataStore).map(String.init) ?? "unknown")")
                case "openfile": store.openFiles([URL(fileURLWithPath: arg)])
                case "group":
                    let parts = arg.split(separator: ",").map(String.init)
                    if let i = Int(parts[0]), store.tabs.indices.contains(i) {
                        if let g = store.groups.last, parts.count > 1, parts[1] == "join" { store.addTab(store.tabs[i], to: g.id) }
                        else if let g = store.addToNewGroup(store.tabs[i]) {
                            store.editingGroupID = nil
                            if parts.count > 1 { store.updateGroup(g.id) { $0.title = parts[1] } }
                        }
                    }
                case "hidetab": if store.tabs.indices.contains(Int(arg) ?? -1) { store.hideTab(store.tabs[Int(arg)!]) }
                case "unhidetab": if store.tabs.indices.contains(Int(arg) ?? -1) { store.unhideTab(store.tabs[Int(arg)!]) }
                case "click": await click(arg, store: store)
                case "back": store.selectedTab?.goBack()
                case "wallpaper":
                    // `wallpaper:<file>` shows an image already in the themes folder behind the New Tab page.
                    store.settings.theme.update { $0.background.kind = .image; $0.background.imageFile = arg }
                case "activate":
                    NSApp.activate(ignoringOtherApps: true)
                    store.window?.makeKeyAndOrderFront(nil)
                    try? await Task.sleep(for: .seconds(0.5))
                    log("  key=\(store.window?.isKeyWindow ?? false) responder=\(store.window?.firstResponder.map { String(describing: type(of: $0)) } ?? "nil") addressFocused=\(store.addressFocused)")
                case "frame": log("  frame=\(store.window?.frame ?? .zero) screen=\(store.window?.screen?.frame ?? .zero)")
                case "addbookmark":
                    // `addbookmark:<title>,<url>` puts a bookmark on the bar (in-memory profiles only matter here).
                    let parts = arg.split(separator: ",", maxSplits: 1).map(String.init)
                    if parts.count == 2 { _ = store.bookmarks?.add(url: URL(string: parts[1]), title: parts[0]) }
                case "clickhidden": await clickHiddenTabsButton(store: store)
                case "hoverhidden": await clickHiddenTabsButton(store: store, hover: true)
                case "clickhiddenrow": await clickHiddenRow(Int(arg) ?? 0, store: store)
                case "hiddentabs":
                    store.isHiddenTabsVisible = true
                    log("  hidden=\(store.hiddenTabs.map(\.displayTitle)) button=\(store.hideButtonFrame)")
                case "collapse": if let g = store.groups.first { store.toggleCollapsed(g.id) }
                case "tabplacement": if let p = TabPlacement(rawValue: arg) { store.settings.tabPlacement = p }
                case "railcollapsed": store.settings.tabRailCollapsed = arg == "on"
                case "titlefont": if let f = TitleFontPreset(rawValue: arg) { store.settings.theme.setTitleFont(f) }
                case "bodyfont": if let f = BodyFontPreset(rawValue: arg) { store.settings.theme.setBodyFont(f) }
                case "hovercard": log("  hoverCard=\(store.hoverCard.map { "\($0.id) \($0.frame)" } ?? "nil")")
                case "pintab": if store.tabs.indices.contains(Int(arg) ?? -1) { store.togglePin(store.tabs[Int(arg)!]) }
                case "mutetab": if store.tabs.indices.contains(Int(arg) ?? -1) { store.toggleMute(store.tabs[Int(arg)!]) }
                case "sleeptab": if store.tabs.indices.contains(Int(arg) ?? -1) { log("  slept=\(store.tabs[Int(arg)!].sleep())") }
                case "lights": log("  close=\(store.window?.standardWindowButton(.closeButton)?.convert(NSRect(x: 0, y: 0, width: 14, height: 14), to: nil) ?? .zero) zoom=\(store.window?.standardWindowButton(.zoomButton)?.convert(NSRect(x: 0, y: 0, width: 14, height: 14), to: nil) ?? .zero) win=\(store.window?.frame.size ?? .zero)")
                case "editgroup": store.editingGroupID = store.groups.first?.id
                case "share": log("  services=\(store.shareServices.map(\.menuItemTitle)) url=\(store.shareableURL?.absoluteString ?? "nil")")
                case "reader": store.toggleReader()
                case "sitejs", "pdfmarkup", "pdftool", "pdfmark", "pdfnote", "pdfundo", "pdfsave", "pdfstate", "pdfdone",
                     "importbrowser", "historycount", "sheetbutton", "sheettext", "sharestate", "hit", "pdfwhere":
                    await runGaps(cmd, arg, store: store)
                case "fsenter", "fsprobe", "appactivate", "appdeactivate", "fsclick":
                    await runFullscreen(cmd, arg, store: store)
                case _ where cmd.hasPrefix("pw"):
                    await runPasswords(cmd, arg, store: store)
                case "readerstate": log("  available=\(store.selectedTab?.readerAvailable ?? false) article=\(store.selectedTab?.readerArticle.map { "\($0.title) words=\($0.wordCount)" } ?? "nil")")
                case "snapwebs":
                    func webs(_ v: NSView) -> [WKWebView] { (v as? WKWebView).map { [$0] } ?? v.subviews.flatMap(webs) }
                    for (i, web) in webs(store.window?.contentView ?? NSView()).enumerated() {
                        if let image = try? await web.takeSnapshot(configuration: nil), let tiff = image.tiffRepresentation,
                           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                            try? png.write(to: outputDir.appendingPathComponent("\(arg)-\(i).png"))
                            log("  web \(i) \(String(describing: type(of: web))) frame=\(web.frame)")
                        }
                    }
                case "fillat":
                    let sample = AutofillAddress(givenName: "Ada", familyName: "Lovelace", email: "ada@example.com", phone: "555-0100",
                                                 street1: "1 Main St", street2: "Apt 2", city: "Springfield", region: "IL", postalCode: "62701", country: "United States")
                    store.fillAddress(sample)
                case "tabs":
                    log("  selected=\(store.selectedIndex ?? -1) " + store.tabs.map { $0.displayURL?.absoluteString ?? "-" }.joined(separator: " , "))
                case "pick": await clickSuggestion(arg, store: store)
                case "split": store.addSplitPane()
                case "splitwith": if store.tabs.indices.contains(Int(arg) ?? -1) { store.openInSplit(store.tabs[Int(arg)!]) }
                case "unsplit": store.separateSplit()
                case "unsplitpane": store.selectedTab.map { store.removeFromSplit($0) }
                case "panefocus": store.focusAdjacentPane(Int(arg) ?? 1)
                case "splitstate":
                    let panes = store.visiblePanes
                    log("  splits=\(store.splits.map { s in s.tabIDs.compactMap { id in store.tabs.firstIndex { $0.id == id } } })"
                        + " selected=\(store.selectedIndex ?? -1)"
                        + " panes=\(panes.map { p in store.tabs.firstIndex { $0.id == p.id } ?? -1 })"
                        + " frames=\(panes.map { store.paneFrames[$0.id].map { "\(Int($0.minX))+\(Int($0.width))" } ?? "?" })"
                        + " webFrames=\(panes.map { "\(Int($0.webView.frame.width))x\(Int($0.webView.frame.height)) inWindow=\($0.webView.window != nil)" })")
                case "drag": await drag(arg, store: store)
                // Assistant turn without a model: what the window does with the tabs a turn opens.
                case "turn": store.assistant.setActiveTurnForTesting(UUID().uuidString, prompt: arg)
                case "turnend": store.assistant.setActiveTurnForTesting(nil)
                // What "Allow for this task" on the first sheet does, for unattended test turns. DEBUG builds only.
                case "allowtask": store.assistant.grantTaskControl()
                // Column tasks (TabStore+Tasks.swift): New thread, list, show the n-th background task (1-based).
                case "newtask": store.newAssistantThread()
                case "showtask":
                    if let n = Int(arg), store.backgroundTasks.indices.contains(n - 1) { store.showTask(store.backgroundTasks[n - 1]) }
                case "tasks":
                    for (i, task) in store.allTasks.enumerated() {
                        let tab = store.tabs.firstIndex { $0.id == task.agentTabID } ?? -1
                        log("  task \(i)\(i == 0 ? " (column)" : "") busy=\(task.busy) done=\(task.finishedUnseen) tab=\(tab) title=\(task.taskTitle.debugDescription)"
                            + " last=\(String(task.transcript.text.suffix(160)).debugDescription)")
                    }
                case "agenttool":
                    // agenttool:<name> <json args>, run as the column would run it (sheets still ask).
                    let parts = arg.split(separator: " ", maxSplits: 1).map(String.init)
                    let json = parts.count > 1 ? (try? JSONSerialization.jsonObject(with: Data(parts[1].utf8))) as? [String: Any] : nil
                    let result = await AgentActions.perform(parts.first ?? "", json ?? [:], store: store, caller: .panel)
                    log("  result=\(result.filter { $0.key != "image_png_base64" && $0.key != "tree" })")
                case "watches":
                    // Every tab watch and its latest check (TabWatch.swift).
                    for watch in TabWatches.shared.watches {
                        log("  watch \(watch.title.debugDescription) state=\(watch.state) checks=\(watch.checks) asks=\(watch.modelCalls)"
                            + " model=\(watch.judge?.label ?? "none") detail=\(watch.detail.debugDescription)")
                    }
                case "localmodel":
                    // localmodel:<name>: the local model watches use (automation settings start empty).
                    store.settings.assistantLocalModel = arg
                case "watchstart":
                    // Presses Start watching on every suggested watch in this window.
                    for watch in TabWatches.shared.proposals(in: store) {
                        log("  starting \(watch.title.debugDescription) condition=\(watch.condition.debugDescription) every=\(watch.minutes)")
                        TabWatches.shared.confirm(watch)
                    }
                case "watchnow":
                    for watch in TabWatches.shared.active { TabWatches.shared.checkNow(watch) }
                case "agentopen":
                    let follow = store.personFollowsAgent
                    let tab = store.newTab(url: URL(string: arg), select: false, focusAddressBar: false)
                    store.noteAgentOpened(tab)
                    if follow { store.agentSelect(tab) }
                case "agentstate":
                    let agent = store.agentTab
                    log("  agentTab=\(store.tabs.firstIndex { $0.id == agent?.id } ?? -1) selected=\(store.selectedIndex ?? -1)"
                        + " follows=\(store.personFollowsAgent) backstage=\(store.agentBackstageTab.flatMap { b in store.tabs.firstIndex { $0.id == b.id } } ?? -1)"
                        + " inWindow=\(agent?.webView.window != nil) painted=\(agent?.mainFramePainted ?? false)"
                        + " url=\(agent?.displayURL?.absoluteString ?? "-") notice=\(store.notice?.text ?? "nil")"
                        + " backend=\(store.settings.assistantBackend) busy=\(store.assistant.busy) canSend=\(store.assistant.canSendDraft) status=\(store.assistant.status)")
                case "agentshot":
                    if let agent = store.agentTab {
                        let config = WKSnapshotConfiguration()
                        config.afterScreenUpdates = true
                        let image = try? await agent.webView.takeSnapshot(configuration: config)
                        if let image, let tiff = image.tiffRepresentation,
                           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                            try? png.write(to: outputDir.appendingPathComponent("\(arg).png"))
                            log("  agent snapshot \(image.size)")
                        } else {
                            log("  agent snapshot failed")
                        }
                    }
                case "agentjs":
                    let r = try? await store.agentTab?.webView.evaluateJavaScript(arg)
                    log("  agentjs -> \(String(describing: r))")
                case "quit": NSApp.terminate(nil)
                case "extload", "extlist", "extaction", "extpopup", "extoptions", "extremove", "extenable", "extscan":
                    if #available(macOS 15.4, *) { await extensionCommand(cmd, arg, store: store) }
                case "record", "recordstop", "recordstate", "recordformat", "recordmic":
                    await recordCommand(cmd, arg, store: store)
                case "notes", "notesjs", "notesmd", "notesopen", "openmd", "notesclip", "notestree", "notestype", "notesexport", "notesexportdialog":
                    await notesCommand(cmd, arg, store: store)
                case _ where shieldsCommands.contains(cmd):
                    await shieldsCommand(cmd, arg, store: store)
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

    /// Right-clicks the centre of the first element matching `selector` (or the page's bottom-left
    /// corner when empty), logs the menu Groyp Surfer built, and closes it.
    private static func rightClick(selector: String, store: TabStore) async {
        guard let web = store.selectedTab?.webView, let window = web.window else { log("  no web view"); return }
        var point = CGPoint(x: 8, y: web.bounds.height - 8)
        if !selector.isEmpty {
            let js = "(() => { const r = document.querySelector(\(String(reflecting: selector))).getBoundingClientRect(); return [r.left + r.width / 2, r.top + r.height / 2]; })()"
            guard let xy = try? await web.evaluateJavaScript(js) as? [Double], xy.count == 2 else { log("  no element"); return }
            point = CGPoint(x: xy[0], y: xy[1])
        }
        // WKWebView is flipped: page coordinates map straight onto its bounds.
        let inWindow = web.convert(point, to: nil)
        GroypWebView.debugMenuObserver = { menu, rewritten in
            let titles = menu.items.map { $0.isSeparatorItem ? "—" : $0.title }
            log("  menu(rewritten=\(rewritten)): \(titles)")
            RunLoop.main.perform(inModes: [.eventTracking, .default, .modalPanel]) { menu.cancelTracking() }
        }
        for type in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
            if let event = NSEvent.mouseEvent(with: type, location: inWindow, modifierFlags: [],
                                              timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil,
                                              eventNumber: 0, clickCount: 1, pressure: 1) {
                window.sendEvent(event)
            }
        }
        try? await Task.sleep(for: .seconds(1.5))
        GroypWebView.debugMenuObserver = nil
    }

    /// Focuses the address field and types `text` into its field editor, as a person would.
    private static func typeInAddressField(_ text: String, store: TabStore) async {
        store.requestAddressFocus()
        try? await Task.sleep(for: .seconds(0.5))
        guard let editor = store.window?.firstResponder as? NSTextView else { log("  address field not focused"); return }
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
        try? await Task.sleep(for: .seconds(0.5))
        log("  suggestions=\(store.historySuggestions().map(\.url.absoluteString))")
    }

    /// `click:<x>,<y>[,cmd|shift|cmdshift]`: a real mouse down/up at a point in the window, measured
    /// from its top-left corner like a screenshot, sent through the window as a click would arrive.
    private static func click(_ arg: String, store: TabStore) async {
        let parts = arg.split(separator: ",").map(String.init)
        guard parts.count >= 2, let x = Double(parts[0]), let y = Double(parts[1]),
              let window = store.window, let frameView = window.contentView?.superview else { log("  bad click"); return }
        var flags: NSEvent.ModifierFlags = []
        if parts.count > 2, parts[2].contains("cmd") { flags.insert(.command) }
        if parts.count > 2, parts[2].contains("shift") { flags.insert(.shift) }
        let point = CGPoint(x: x, y: frameView.bounds.height - y)
        let hit = frameView.hitTest(frameView.convert(point, from: nil))
        log("  hit=\(hit.map { String(describing: type(of: $0)) } ?? "nil") tabs=\(store.tabs.count) key=\(window.isKeyWindow) responder=\(window.firstResponder.map { String(describing: type(of: $0)) } ?? "nil")")
        // Through the application's event queue, so local event monitors see it like a real click.
        for type in [NSEvent.EventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags,
                                              timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil,
                                              eventNumber: 0, clickCount: type == .mouseMoved ? 0 : 1, pressure: type == .leftMouseDown ? 1 : 0) {
                NSApp.postEvent(event, atStart: false)
            }
            try? await Task.sleep(for: .milliseconds(120))
        }
        try? await Task.sleep(for: .seconds(0.8))
        log("  after: tabs=\(store.tabs.count) selected=\(store.selectedTab?.displayURL?.absoluteString ?? "start page") urls=\(store.tabs.map { $0.displayURL?.host() ?? "new" })")
    }

    /// A real press-drag-release from one window point to another (top-left origin), in steps.
    private static func drag(_ arg: String, store: TabStore) async {
        let n = arg.split(separator: ",").compactMap { Double($0) }
        guard n.count == 4, let window = store.window, let frameView = window.contentView?.superview else { log("  bad drag"); return }
        func post(_ type: NSEvent.EventType, _ x: Double, _ y: Double) {
            let point = CGPoint(x: x, y: frameView.bounds.height - y)
            if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                              timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil,
                                              eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
                NSApp.postEvent(event, atStart: false)
            }
        }
        post(.mouseMoved, n[0], n[1]); try? await Task.sleep(for: .milliseconds(100))
        post(.leftMouseDown, n[0], n[1]); try? await Task.sleep(for: .milliseconds(100))
        for step in 1...10 {
            let t = Double(step) / 10
            post(.leftMouseDragged, n[0] + (n[2] - n[0]) * t, n[1] + (n[3] - n[1]) * t)
            try? await Task.sleep(for: .milliseconds(40))
        }
        post(.leftMouseUp, n[2], n[3])
        try? await Task.sleep(for: .milliseconds(300))
    }

    /// A real mouse down/up on the hidden-tabs button, through the window as a click would arrive.
    /// `hover` instead tells the view under that point the pointer entered it, as its tracking area would.
    private static func clickHiddenTabsButton(store: TabStore, hover: Bool = false) async {
        guard let window = store.window, let content = window.contentView, let frameView = content.superview else {
            log("  no window"); return
        }
        let f = store.hideButtonFrame
        let point = CGPoint(x: f.midX, y: content.bounds.height - f.midY)
        let hit = frameView.hitTest(frameView.convert(point, from: nil))
        log("  button=\(f) hit=\(hit.map { String(describing: type(of: $0)) } ?? "nil")")
        if hover {
            if let event = NSEvent.enterExitEvent(with: .mouseEntered, location: point, modifierFlags: [],
                                                  timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil,
                                                  eventNumber: 0, trackingNumber: 0, userData: nil) {
                hit?.mouseEntered(with: event)
            }
            try? await Task.sleep(for: .seconds(0.6))
            log("  peek=\(store.hiddenTabsPeek)")
            return
        }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                              timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil,
                                              eventNumber: 0, clickCount: 1, pressure: 1) {
                window.sendEvent(event)
            }
        }
        try? await Task.sleep(for: .seconds(0.8))
        log("  visible=\(store.isHiddenTabsVisible) peek=\(store.hiddenTabsPeek) popupWindows=\(NSApp.windows.filter { $0.parent === window && $0.isVisible }.count)")
    }

    /// A real click on hidden-tab row `n` in the open hidden-tabs list.
    private static func clickHiddenRow(_ n: Int, store: TabStore) async {
        guard let panel = NSApp.windows.first(where: { $0.parent === store.window && $0.isVisible }),
              let content = panel.contentView else { log("  no list"); return }
        // Header ~32pt, rows 30pt each, from the top.
        let point = CGPoint(x: 60, y: content.bounds.height - (32 + 15 + CGFloat(n) * 30))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                              timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: panel.windowNumber, context: nil,
                                              eventNumber: 0, clickCount: 1, pressure: 1) {
                panel.sendEvent(event)
            }
        }
        try? await Task.sleep(for: .seconds(0.8))
        log("  visible=\(store.isHiddenTabsVisible) hidden=\(store.hiddenTabs.count) selected=\(store.selectedTab?.displayURL?.absoluteString ?? "nil")")
    }

    /// Sends a real mouse down/up to suggestion row `n` (from the top). `n,cmd` or `n,cmdshift` adds modifiers.
    private static func clickSuggestion(_ arg: String, store: TabStore) async {
        let parts = arg.split(separator: ",")
        let n = Int(parts.first ?? "0") ?? 0
        var flags: NSEvent.ModifierFlags = []
        if parts.count > 1, parts[1].contains("cmd") { flags.insert(.command) }
        if parts.count > 1, parts[1].contains("shift") { flags.insert(.shift) }
        guard let window = store.window, let root = window.contentView else { log("  no window"); return }
        func rows(in view: NSView) -> [NSView] {
            (String(describing: type(of: view)).contains("PressView") ? [view] : []) + view.subviews.flatMap(rows)
        }
        let found = rows(in: root).sorted {
            $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY
        }
        guard found.indices.contains(n) else { log("  only \(found.count) rows"); return }
        let frame = found[n].convert(found[n].bounds, to: nil)
        let point = CGPoint(x: frame.midX, y: frame.midY)
        log("  hit=\(root.hitTest(root.superview?.convert(point, from: nil) ?? point).map { String(describing: type(of: $0)) } ?? "nil")")
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags,
                                              timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil,
                                              eventNumber: 0, clickCount: 1, pressure: 1) {
                window.sendEvent(event)
            }
        }
        try? await Task.sleep(for: .seconds(1.5))
        log("  tabs=\(store.tabs.count) selected=\(store.selectedTab?.displayURL?.absoluteString ?? "nil") focused=\(store.addressFocused)")
    }

    /// Web extensions: extload:<folder or zip> | extlist | extaction:<n> | extpopup | extoptions:<n>
    /// | extremove:<n> | extenable:<n>,<on|off> | extscan. Scripted runs keep their own extension list.
    @available(macOS 15.4, *)
    private static func extensionCommand(_ cmd: String, _ arg: String, store: TabStore) async {
        guard let manager = ExtensionHub.shared.manager(for: store.profile) else { return log("  no extension manager") }
        func record(_ text: String) -> ExtensionRecord? {
            let n = Int(text.split(separator: ",").first ?? "") ?? 0
            return manager.records.indices.contains(n) ? manager.records[n] : nil
        }
        switch cmd {
        case "extload": await manager.addUnpacked(at: URL(fileURLWithPath: arg))
        case "extscan":
            manager.refreshAvailable()
            try? await Task.sleep(for: .seconds(1))
            log("  available: \(manager.available.map(\.path))")
        case "extaction":
            guard let r = record(arg) else { return log("  no extension \(arg)") }
            manager.performAction(id: r.id, in: store)
        case "extoptions":
            guard let r = record(arg) else { return log("  no extension \(arg)") }
            manager.openOptions(id: r.id)
        case "extremove":
            guard let r = record(arg) else { return log("  no extension \(arg)") }
            manager.remove(id: r.id)
        case "extenable":
            guard let r = record(arg) else { return log("  no extension \(arg)") }
            manager.setEnabled(!arg.hasSuffix("off"), id: r.id)
        case "extpopup":
            log("  popup open=\(ExtensionPopup.shared.isOpen) frame=\(ExtensionPopup.shared.frameDescription)")
            if let web = ExtensionPopup.shared.webView {
                let text = try? await web.evaluateJavaScript("document.body ? document.body.innerText : 'no body'")
                log("  popup url=\(web.url?.absoluteString ?? "-") frame=\(web.frame) hidden=\(web.isHidden) window=\(web.window != nil) intrinsic=\(web.intrinsicContentSize) text=\(String(describing: text))")
            }
        default:
            for (i, r) in manager.records.enumerated() {
                let ext = manager.extensions[r.id], ctx = manager.contexts[r.id]
                let action = ctx?.action(for: store.selectedTab.map { ExtensionHub.shared.ref(for: $0) })
                log("  [\(i)] \(ext?.displayName ?? "?") v\(ext?.version ?? "?") loaded=\(ctx?.isLoaded ?? false) enabled=\(r.enabled) pinned=\(r.pinned) badge=\(action?.badgeText ?? "-") label=\(action?.label ?? "-") popup=\(action?.presentsPopup ?? false) problem=\(manager.problems[r.id] ?? "none") errors=\(ctx?.errors.map(\.localizedDescription) ?? [])")
                log("      granted=\(r.grantedPermissions) patterns=\(r.grantedPatterns) path=\(r.path)")
            }
        }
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

    private static func snapshot(name: String, window preferred: NSWindow? = nil, covered: Set<ObjectIdentifier> = []) async {
        guard let window = preferred ?? NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.parent == nil }),
              let content = window.contentView else { log("no window"); return }
        let bounds = content.bounds
        guard let rep = content.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        content.cacheDisplay(in: bounds, to: rep)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(rep)

        // WKWebView content is rendered out-of-process; composite its own snapshot on top.
        // Every visible one: the page, and side columns such as the Site Map. A page under an
        // error overlay is skipped so the overlay shows.
        if !hasMarkupView(content) {
            for web in visibleWebViews(in: content)
            where !isCovered(web) && !covered.contains(ObjectIdentifier(web)) {
                guard let snap = try? await web.takeSnapshot(configuration: nil) else { continue }
                let frame = web.convert(web.bounds, to: content)
                image.lockFocus()
                snap.draw(in: content.isFlipped ? NSRect(x: frame.minX, y: bounds.height - frame.maxY, width: frame.width, height: frame.height) : frame)
                image.unlockFocus()
            }
        }
        // Popups are child windows: draw each where it sits over the window.
        for child in window.childWindows ?? [] where child.isVisible {
            guard let view = child.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            let origin = NSPoint(x: child.frame.minX - window.frame.minX, y: child.frame.minY - window.frame.minY)
            image.lockFocus()
            rep.draw(in: NSRect(origin: origin, size: child.frame.size))
            image.unlockFocus()
            // A web view in the popup (an extension's popup) draws out of process too.
            if let web = findVisibleWebView(in: view), let snap = try? await web.takeSnapshot(configuration: nil) {
                let frame = web.convert(web.bounds, to: view)
                let rect = view.isFlipped ? NSRect(x: frame.minX, y: view.bounds.height - frame.maxY, width: frame.width, height: frame.height) : frame
                image.lockFocus()
                snap.draw(in: rect.offsetBy(dx: origin.x, dy: origin.y))
                image.unlockFocus()
            }
        }
        guard let tiff = image.tiffRepresentation, let bmp = NSBitmapImageRep(data: tiff),
              let png = bmp.representation(using: .png, properties: [:]) else { return }
        let url = outputDir.appendingPathComponent("\(name).png")
        try? png.write(to: url)
        log("  saved \(url.path)")
    }

    private static func visibleWebViews(in view: NSView) -> [WKWebView] {
        if let w = view as? WKWebView { return w.window != nil && !w.isHiddenOrHasHiddenAncestor ? [w] : [] }
        return view.subviews.flatMap { visibleWebViews(in: $0) }
    }

    private static func findVisibleWebView(in view: NSView) -> WKWebView? {
        if let w = view as? WKWebView, w.window != nil, !w.isHiddenOrHasHiddenAncestor { return w }
        for sub in view.subviews { if let w = findVisibleWebView(in: sub) { return w } }
        return nil
    }

    /// The start page / error page overlays cover the web view; don't paint over them.
    /// Annotate's PDFKit view sits over the page, so the page snapshot must not be drawn on top of it.
    private static func hasMarkupView(_ view: NSView) -> Bool {
        view is MarkupPDFView || view.subviews.contains { hasMarkupView($0) }
    }

    private static func isCovered(_ web: WKWebView) -> Bool {
        web.url == nil
    }
}

/// Tabs, web views and windows that are still alive, for the `live` command (leak checks).
@MainActor
enum LiveObjects {
    static let tabs = NSHashTable<AnyObject>.weakObjects()
    static let webViews = NSHashTable<AnyObject>.weakObjects()
    static let stores = NSHashTable<AnyObject>.weakObjects()
}
#endif
