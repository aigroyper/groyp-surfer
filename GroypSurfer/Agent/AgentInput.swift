import AppKit
import UniformTypeIdentifiers
import WebKit

/// Real mouse and keyboard input for the assistant, like Claude in Chrome's and Comet's agents.
///
/// Groyp Surfer builds macOS events (`NSEvent`) and hands them straight to the tab's web view, the way
/// AppKit would for a person's mouse. WebKit turns them into trusted page events (`isTrusted`),
/// with hover state, real double clicks, context-menu events, slider drags and text editing. This
/// works in the assistant's off-screen tab too, and the person's own pointer never moves.
///
/// Two things are kept from the person:
/// - Keyboard focus. A click into a field makes WebKit take first responder; the guard puts it
///   back where the person was typing (address bar, composer). The page keeps its focused field.
/// - Native menus. A right click lets the page open its own menu; the browser's context menu,
///   which would block the window, is closed before it shows.
@MainActor
enum AgentInput {
    private static let world = WKContentWorld.world(name: "groyp.agent")

    // MARK: Screenshot coordinates

    /// Points per screenshot pixel, per web view, from the last screenshot. Coordinates the model
    /// reads off a screenshot are in that image's pixels.
    private static var screenshotScale: [ObjectIdentifier: CGFloat] = [:]

    static func noteScreenshot(_ webView: WKWebView, imageWidth: Int) {
        guard imageWidth > 0, webView.bounds.width > 0 else { return }
        screenshotScale[ObjectIdentifier(webView)] = webView.bounds.width / CGFloat(imageWidth)
    }

    /// CSS pixels per screenshot pixel. Without a screenshot, coordinates are taken as CSS pixels.
    static func cssPerImagePixel(_ webView: WKWebView) -> CGFloat {
        guard let scale = screenshotScale[ObjectIdentifier(webView)] else { return 1 }
        return scale / zoom(webView)
    }

    private static func zoom(_ webView: WKWebView) -> CGFloat {
        max(0.1, webView.pageZoom * webView.magnification)
    }

    // MARK: Arguments

    nonisolated static func coordinate(_ value: Any?) -> CGPoint? {
        var nums: [Double] = []
        if let list = value as? [Any] {
            nums = list.compactMap { ($0 as? NSNumber)?.doubleValue ?? Double(String(describing: $0)) }
        } else if let text = value as? String {
            nums = text.split(whereSeparator: { ",[] ()".contains($0) }).compactMap { Double($0) }
        }
        guard nums.count == 2, nums.allSatisfy({ $0.isFinite }) else { return nil }
        return CGPoint(x: nums[0], y: nums[1])
    }

    /// "cmd+shift", "ctrl", "alt", "meta", ["cmd", "shift"]. Unknown names make it nil.
    nonisolated static func modifiers(_ value: Any?) -> NSEvent.ModifierFlags? {
        let parts: [String]
        if let list = value as? [String] { parts = list }
        else if let text = value as? String { parts = text.split(whereSeparator: { "+ ,-".contains($0) }).map(String.init) }
        else { return [] }
        var flags: NSEvent.ModifierFlags = []
        for raw in parts {
            switch raw.lowercased() {
            case "": continue
            case "cmd", "command", "meta", "super", "win", "windows": flags.insert(.command)
            case "ctrl", "control": flags.insert(.control)
            case "alt", "option", "opt": flags.insert(.option)
            case "shift": flags.insert(.shift)
            default: return nil
            }
        }
        return flags
    }

    /// The click asks for something the in-page click can't do: another button, several clicks,
    /// modifier keys, a screenshot point, or real events.
    nonisolated static func wantsRealClick(_ args: [String: Any]) -> Bool {
        let button = ((args["button"] as? String) ?? "left").lowercased()
        let clicks = (args["clicks"] as? Int) ?? Int(String(describing: args["clicks"] ?? "1")) ?? 1
        let mods = (args["modifiers"] as? String).map { !$0.isEmpty } ?? (args["modifiers"] != nil)
        let real = (args["real"] as? Bool) ?? false
        return button != "left" || clicks > 1 || mods || args["coordinate"] != nil || real
    }

    // MARK: Page scripts

    static func json(_ js: String, in webView: WKWebView) async -> [String: Any] {
        let raw = await AgentDialogs.evaluate(webView) { done in
            webView.evaluateJavaScript(js, in: nil, in: world) { result in
                if case .success(let value) = result { done(value as? String) } else { done(nil) }
            }
        }
        guard let raw, let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            if AgentDialogs.pending(for: webView) != nil { return ["ok": true, "interrupted": true] }
            return ["ok": false, "error": "Script returned nothing"]
        }
        return obj
    }

    private static func rawEval(_ js: String, in webView: WKWebView) async -> String? {
        await AgentDialogs.evaluate(webView) { done in
            webView.evaluateJavaScript(js, in: nil, in: world) { result in
                if case .success(let value) = result { done(value as? String) } else { done(nil) }
            }
        }
    }

    /// Where `ref` (or a screenshot point) is, in CSS pixels of the top document.
    private static func locate(_ args: [String: Any], refKey: String = "ref", pointKey: String = "coordinate",
                               in webView: WKWebView) async -> [String: Any] {
        let ref = args[refKey] as? String ?? ""
        var x: Double?, y: Double?
        if ref.isEmpty, let point = coordinate(args[pointKey]) {
            let scale = cssPerImagePixel(webView)
            x = Double(point.x * scale)
            y = Double(point.y * scale)
        }
        if let (key, _) = frameRef(ref) {
            return ["ok": false, "error": "ref_f\(key)_… is inside an embedded frame; hover, drag and real clicks take a coordinate there. Take a screenshot and pass coordinate."]
        }
        return await json(AgentInputScript.locate(ref: ref, x: x, y: y), in: webView)
    }

    nonisolated private static func frameRef(_ ref: String) -> (Int, String)? {
        guard let match = ref.range(of: "^(?:ref_?)?f(\\d+)_", options: [.regularExpression, .caseInsensitive]) else { return nil }
        let key = Int(ref[match].filter(\.isNumber)) ?? 0
        return key > 0 ? (key, ref) : nil
    }

    // MARK: Events

    private static func windowPoint(_ css: CGPoint, in webView: WKWebView) -> NSPoint {
        let z = zoom(webView)
        return webView.convert(NSPoint(x: css.x * z, y: css.y * z), to: nil)
    }

    private static func mouse(_ type: NSEvent.EventType, at point: NSPoint, in webView: WKWebView,
                              clicks: Int = 1, flags: NSEvent.ModifierFlags = []) -> NSEvent? {
        guard let window = webView.window else { return nil }
        let pressure: Float = (type == .leftMouseUp || type == .rightMouseUp || type == .mouseMoved) ? 0 : 1
        return NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags,
                                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                  context: nil, eventNumber: 0, clickCount: clicks, pressure: pressure)
    }

    private static func pause(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }

    /// Keeps keyboard focus where the person had it while the assistant's events land in a page.
    private static func guardFocus<T>(_ webView: WKWebView, _ body: () async -> T) async -> T {
        let window = webView.window
        let before = window?.firstResponder
        let result = await body()
        guard let window, let before, before !== webView else { return result }
        let restore = {
            guard let now = window.firstResponder as? NSView, now === webView || now.isDescendant(of: webView) else { return }
            // The person's field may be gone (a tab switched); then there is nothing to restore.
            if let view = before as? NSView, view.window !== window { return }
            window.makeFirstResponder(before)
        }
        restore()
        // WebKit moves first responder a moment after the page focuses a field.
        Task { @MainActor in
            for delay in [120, 350] as [UInt64] {
                await pause(delay)
                restore()
            }
        }
        return result
    }

    // MARK: Tools

    /// Moves the pointer onto a control or point: hover menus open, tooltips and hover cards show.
    static func hover(_ args: [String: Any], tab: BrowserTab) async -> [String: Any] {
        let webView = tab.webView
        var found = await locate(args, in: webView)
        guard found["ok"] as? Bool == true, let x = double(found["x"]), let y = double(found["y"]) else { return found }
        guard webView.window != nil else { return offWindow }
        AgentDialogs.beginAction(webView)
        defer { AgentDialogs.endAction(webView) }
        let point = windowPoint(CGPoint(x: x, y: y), in: webView)
        _ = await json(AgentInputScript.watchHover, in: webView)
        // Two moves: WebKit sends mouseover/mouseenter on the first and mousemove on both.
        for dx in [-2.0, 0.0] {
            if let event = mouse(.mouseMoved, at: NSPoint(x: point.x + dx, y: point.y), in: webView) { webView.mouseMoved(with: event) }
            await pause(30)
        }
        // WebKit can hold pointer moves for a window that isn't key or drawing; then the page gets page events.
        var real = false
        for _ in 0..<5 {
            if await rawEval(AgentInputScript.hoverSeen, in: webView) == "true" { real = true; break }
            await pause(40)
        }
        if !real { _ = await json(AgentInputScript.syntheticHover(x: x, y: y), in: webView) }
        await pause(UInt64(min(max(int(args["dwell_ms"]) ?? 400, 0), 3_000)))
        found = trimmed(found)
        found["hovering"] = true
        found["real"] = real
        found["note"] = "Pointer is over it. read_page or screenshot to see what opened; it stays until the next pointer action."
        return found
    }

    /// Real clicks: right, double, triple, with modifier keys, or at a screenshot point.
    static func click(_ args: [String: Any], tab: BrowserTab, store: TabStore) async -> [String: Any] {
        let webView = tab.webView
        let button = ((args["button"] as? String) ?? "left").lowercased()
        guard ["left", "right"].contains(button) else { return error("button must be left or right. To open a link in a new tab, use new_tab with its address.") }
        let clicks = min(max(int(args["clicks"]) ?? 1, 1), 3)
        guard let flags = modifiers(args["modifiers"]) else { return error("modifiers takes cmd, ctrl, alt, shift, joined with +") }
        // A cmd-click opens a link in a new tab; that tab counts as one the assistant opened.
        var found = await locate(args, in: webView)
        guard found["ok"] as? Bool == true, let x = double(found["x"]), let y = double(found["y"]) else { return found }
        if found["fileInput"] as? Bool == true {
            return error("That is a file field. Use upload_file with its ref; the person picks the file.")
        }
        guard webView.window != nil else { return offWindow }
        let downloadsBefore = store.downloads.items.count
        AgentDialogs.beginAction(webView)
        let point = windowPoint(CGPoint(x: x, y: y), in: webView)
        await guardFocus(webView) {
            if let move = mouse(.mouseMoved, at: point, in: webView) { webView.mouseMoved(with: move) }
            await pause(20)
            switch button {
            case "right":
                (webView as? GroypWebView)?.suppressMenus(for: 1.5)
                if let down = mouse(.rightMouseDown, at: point, in: webView, flags: flags) { webView.rightMouseDown(with: down) }
                await pause(30)
                if let up = mouse(.rightMouseUp, at: point, in: webView, flags: flags) { webView.rightMouseUp(with: up) }
            default:
                for n in 1...clicks {
                    if let down = mouse(.leftMouseDown, at: point, in: webView, clicks: n, flags: flags) { webView.mouseDown(with: down) }
                    await pause(25)
                    if let up = mouse(.leftMouseUp, at: point, in: webView, clicks: n, flags: flags) { webView.mouseUp(with: up) }
                    if n < clicks { await pause(60) }
                }
            }
        }
        AgentDialogs.endAction(webView)
        await settle(tab)
        found = trimmed(found)
        found["button"] = button
        found["clicks"] = clicks
        if !flags.isEmpty { found["modifiers"] = args["modifiers"] }
        found["real"] = true
        if button == "right", (webView as? GroypWebView)?.closedMenu == true {
            found["note"] = "The page has no menu of its own here; Groyp Surfer's right-click menu is the person's, so nothing opened."
        }
        if store.downloads.items.count > downloadsBefore { found["download"] = downloadNote(store) }
        return found
    }

    /// Drags from one control or point to another: sliders, sortable lists, maps, canvas, kanban cards.
    static func drag(_ args: [String: Any], tab: BrowserTab) async -> [String: Any] {
        let webView = tab.webView
        let fromArgs: [String: Any] = ["ref": args["from_ref"] ?? args["ref"] ?? "", "coordinate": args["start_coordinate"] ?? args["from"] ?? NSNull()]
        let toArgs: [String: Any] = ["ref": args["to_ref"] ?? "", "coordinate": args["coordinate"] ?? args["to"] ?? NSNull()]
        let start = await locate(fromArgs.filter { !($0.value is NSNull) }, in: webView)
        guard start["ok"] as? Bool == true, let sx = double(start["x"]), let sy = double(start["y"]) else {
            return error("Start: " + (start["error"] as? String ?? "not found"))
        }
        // The end may be a point beside the start (a slider handle moved 80px right).
        var end = await locate(toArgs.filter { !($0.value is NSNull) }, in: webView)
        if end["ok"] as? Bool != true, let dx = double(args["dx"]) ?? (double(args["dy"]) != nil ? 0 : nil) {
            end = ["ok": true, "x": sx + dx * cssPerImagePixel(webView), "y": sy + (double(args["dy"]) ?? 0) * cssPerImagePixel(webView), "target": "a point"]
        }
        guard end["ok"] as? Bool == true, let ex = double(end["x"]), let ey = double(end["y"]) else {
            return error("End: " + (end["error"] as? String ?? "not found. Pass to_ref, coordinate, or dx/dy."))
        }
        // HTML drag-and-drop runs as page drag events: WebKit hands real drags of those to an AppKit session.
        if start["drag"] as? Bool == true {
            AgentDialogs.beginAction(webView)
            defer { AgentDialogs.endAction(webView) }
            let js = AgentInputScript.html5Drag(fromRef: fromArgs["ref"] as? String ?? "", fromX: sx, fromY: sy,
                                                toRef: toArgs["ref"] as? String ?? "", toX: ex, toY: ey)
            return await json(js, in: webView)
        }
        guard webView.window != nil else { return offWindow }
        AgentDialogs.beginAction(webView)
        let steps = min(max(int(args["steps"]) ?? 12, 2), 40)
        let from = windowPoint(CGPoint(x: sx, y: sy), in: webView)
        let to = windowPoint(CGPoint(x: ex, y: ey), in: webView)
        await guardFocus(webView) {
            if let move = mouse(.mouseMoved, at: from, in: webView) { webView.mouseMoved(with: move) }
            await pause(20)
            if let down = mouse(.leftMouseDown, at: from, in: webView) { webView.mouseDown(with: down) }
            await pause(60)
            for i in 1...steps {
                let t = CGFloat(i) / CGFloat(steps)
                let p = NSPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
                if let drag = mouse(.leftMouseDragged, at: p, in: webView) { webView.mouseDragged(with: drag) }
                await pause(16)
            }
            await pause(40)
            if let up = mouse(.leftMouseUp, at: to, in: webView) { webView.mouseUp(with: up) }
        }
        AgentDialogs.endAction(webView)
        await settle(tab)
        var body: [String: Any] = ["ok": true, "method": "mouse", "from": start["target"] ?? "", "to": end["target"] ?? "",
                                   "target": "\(start["target"] as? String ?? "") → \(end["target"] as? String ?? "")", "real": true]
        // A slider whose value didn't move (WebKit held the pointer moves): set it where the drag ended.
        if let range = start["range"] as? [String: Any], let ref = fromArgs["ref"] as? String, !ref.isEmpty {
            let before = double(range["value"])
            let now = await json(AgentInputScript.rangeValue(ref: ref), in: webView)
            if let before, double(now["value"]) == before, abs(ex - sx) > 2 {
                let set = await json(AgentInputScript.setRange(ref: ref, endX: ex), in: webView)
                body["value"] = set["value"]
                body["real"] = false
            } else {
                body["value"] = now["value"]
            }
        }
        return body
    }

    // MARK: Keys

    /// One key and its modifiers: "Enter", "cmd+a", "shift+Tab", "ArrowDown".
    struct KeyPress: Equatable {
        var key: String
        var flags: NSEvent.ModifierFlags

        static func == (a: KeyPress, b: KeyPress) -> Bool { a.key == b.key && a.flags == b.flags }
    }

    nonisolated static func parseKey(_ raw: String) -> KeyPress? {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        // "+" alone, or ending a combo ("cmd++"), is the plus key.
        var parts = text.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        if text.hasSuffix("+") && parts.count >= 2 { parts.removeLast(2); parts.append("+") }
        if text == "+" { parts = ["+"] }
        guard let key = parts.last, !key.isEmpty else { return nil }
        guard let flags = modifiers(parts.dropLast().joined(separator: "+")) else { return nil }
        return KeyPress(key: normalKey(key), flags: flags)
    }

    nonisolated static func normalKey(_ raw: String) -> String {
        let table: [String: String] = [
            "enter": "Enter", "return": "Enter", "tab": "Tab", "esc": "Escape", "escape": "Escape",
            "backspace": "Backspace", "delete": "Delete", "del": "Delete", "space": " ", "spacebar": " ",
            "up": "ArrowUp", "down": "ArrowDown", "left": "ArrowLeft", "right": "ArrowRight",
            "arrowup": "ArrowUp", "arrowdown": "ArrowDown", "arrowleft": "ArrowLeft", "arrowright": "ArrowRight",
            "home": "Home", "end": "End", "pageup": "PageUp", "page up": "PageUp", "pagedown": "PageDown", "page down": "PageDown",
        ]
        if let hit = table[raw.lowercased()] { return hit }
        return raw.count == 1 ? raw : raw
    }

    /// What a combo means. Clipboard keys are refused: the person's clipboard is theirs.
    enum ComboUse: Equatable {
        case native
        case edit(String)
        case pageOnly
        case refused(String)
    }

    nonisolated static func use(of press: KeyPress) -> ComboUse {
        let letter = press.key.lowercased()
        if press.flags.contains(.command) || (press.flags.contains(.control) && ["c", "v", "x"].contains(letter)) {
            if ["c", "x", "v"].contains(letter) {
                return .refused("Groyp Surfer keeps the person's clipboard out of the assistant's reach. Use type_text to enter text.")
            }
            let shift = press.flags.contains(.shift)
            switch (letter, shift) {
            case ("a", false): return .edit("selectAll:")
            case ("z", false): return .edit("undo:")
            case ("z", true): return .edit("redo:")
            default:
                // Browser shortcuts (cmd+w, cmd+t, cmd+l, cmd+q…) reach only the page, never the browser.
                return .pageOnly
            }
        }
        return .native
    }

    /// Real key presses into the page's focused field, after focusing `ref` if given.
    /// Nil when real keys can't be sent (no window, unknown key): the caller uses page events.
    static func press(_ args: [String: Any], tab: BrowserTab) async -> [String: Any]? {
        guard let raw = args["key"] as? String, let press = parseKey(raw) else { return nil }
        let webView = tab.webView
        let target = ((args["target"] as? String) ?? "").lowercased()
        if target == "page" { return nil }
        let times = min(max(int(args["repeat"]) ?? 1, 1), 20)
        switch use(of: press) {
        case .refused(let why):
            return error(why)
        case .pageOnly, .edit:
            let focus = await json(AgentInputScript.focus(ref: args["ref"] as? String ?? ""), in: webView)
            guard focus["ok"] as? Bool == true else { return focus }
            var cancelled = false
            for _ in 0..<times {
                let js = AgentInputScript.comboEvent(key: press.key.count == 1 ? press.key.lowercased() : press.key,
                                                     code: code(press.key), meta: press.flags.contains(.command),
                                                     ctrl: press.flags.contains(.control), alt: press.flags.contains(.option),
                                                     shift: press.flags.contains(.shift))
                let sent = await json(js, in: webView)
                cancelled = sent["cancelled"] as? Bool ?? false
                if !cancelled, case .edit(let selector) = use(of: press) {
                    webView.perform(NSSelectorFromString(selector), with: nil)
                }
            }
            return ["ok": true, "key": raw, "focused": focus["focused"] ?? "", "repeat": times,
                    "note": cancelled ? "The page handled it." : (use(of: press) == .pageOnly ? "Sent to the page only; browser shortcuts don't run." : "")]
        case .native:
            guard let window = webView.window, let spec = keySpec(press.key) else { return nil }
            let focus = await json(AgentInputScript.focus(ref: args["ref"] as? String ?? ""), in: webView)
            guard focus["ok"] as? Bool == true else { return focus }
            if focus["secret"] as? Bool == true, spec.chars.count == 1, spec.chars.first?.isLetter == true || spec.chars.first?.isNumber == true {
                return error("The focused field takes a password, card detail or one-time code. Ask the person to type it.")
            }
            // In a text field, Home and End move to the line's start or end, as the model means;
            // on a Mac those keys only scroll.
            if focus["editable"] as? Bool == true, ["Home", "End"].contains(press.key), press.flags.subtracting(.shift).isEmpty {
                let base = press.key == "Home" ? "moveToBeginningOfLine" : "moveToEndOfLine"
                let selector = NSSelectorFromString(base + (press.flags.contains(.shift) ? "AndModifySelection:" : ":"))
                if webView.responds(to: selector) {
                    for _ in 0..<times { webView.perform(selector, with: nil) }
                    return ["ok": true, "key": raw, "focused": focus["focused"] ?? "", "repeat": times, "real": true]
                }
            }
            AgentDialogs.beginAction(webView)
            await guardFocus(webView) {
                for _ in 0..<times {
                    for type in [NSEvent.EventType.keyDown, .keyUp] {
                        guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: press.flags,
                                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                                           windowNumber: window.windowNumber, context: nil,
                                                           characters: spec.chars, charactersIgnoringModifiers: spec.chars,
                                                           isARepeat: false, keyCode: spec.code) else { continue }
                        if type == .keyDown { webView.keyDown(with: event) } else { webView.keyUp(with: event) }
                    }
                    await pause(40)
                }
            }
            AgentDialogs.endAction(webView)
            if press.key == "Enter" { await settle(tab) }
            return ["ok": true, "key": raw, "focused": focus["focused"] ?? "", "repeat": times, "real": true]
        }
    }

    nonisolated static func code(_ key: String) -> String {
        if key == " " { return "Space" }
        if key.count == 1, let c = key.first {
            if c.isLetter { return "Key" + key.uppercased() }
            if c.isNumber { return "Digit" + key }
        }
        return key
    }

    /// macOS key code and characters for a key, as the keyboard would send them.
    nonisolated static func keySpec(_ key: String) -> (code: UInt16, chars: String)? {
        let special: [String: (UInt16, String)] = [
            "Enter": (36, "\r"), "Tab": (48, "\t"), " ": (49, " "), "Backspace": (51, "\u{7f}"), "Escape": (53, "\u{1b}"),
            "Delete": (117, "\u{F728}"), "Home": (115, "\u{F729}"), "End": (119, "\u{F72B}"),
            "PageUp": (116, "\u{F72C}"), "PageDown": (121, "\u{F72D}"),
            "ArrowLeft": (123, "\u{F702}"), "ArrowRight": (124, "\u{F703}"), "ArrowDown": (125, "\u{F701}"), "ArrowUp": (126, "\u{F700}"),
        ]
        if let hit = special[key] { return hit }
        guard key.count == 1 else { return nil }
        let codes: [Character: UInt16] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
            "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25,
            "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38,
            "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50,
        ]
        let lower = Character(key.lowercased())
        return (codes[lower] ?? 0, key)
    }

    // MARK: Uploads

    /// Puts files in an upload field. The person picks them in a Mac file panel every time; the
    /// assistant never names files on the disk, so it can only upload what the person chose for this.
    static func upload(_ args: [String: Any], tab: BrowserTab, store: TabStore) async -> [String: Any] {
        let webView = tab.webView
        guard let ref = args["ref"] as? String, !ref.isEmpty else { return error("Need ref: the upload button or file field from read_page") }
        if frameRef(ref) != nil { return error("Uploads into embedded frames aren't supported yet. Ask the person to choose the file on the page.") }
        let field = await json(AgentInputScript.fileInput(ref: ref), in: webView)
        guard field["ok"] as? Bool == true else { return field }
        let site = AgentPermission.displayName(AgentPermission.grantHost(of: tab.displayURL))
        let request = UploadRequest(site: site.isEmpty ? "this page" : site, field: field["target"] as? String ?? "",
                                    accept: field["accept"] as? String ?? "", multiple: field["multiple"] as? Bool ?? false,
                                    why: (args["reason"] as? String).map { String($0.prefix(200)) } ?? "")
        guard let urls = await store.chooseUploadFiles(request, window: webView.window), !urls.isEmpty else {
            return ["ok": false, "error": "The person didn't choose a file, so nothing was uploaded. Don't try another way to upload."]
        }
        var files: [[String: Any]] = []
        var total = 0
        for url in urls.prefix(request.multiple ? 20 : 1) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { return error("Couldn't read \(url.lastPathComponent).") }
            total += data.count
            guard total <= uploadLimit else { return error("Those files are over \(uploadLimit / 1_000_000) MB; ask the person to upload them on the page.") }
            let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            files.append(["name": url.lastPathComponent, "type": type, "data": data.base64EncodedString()])
        }
        AgentDialogs.beginAction(webView)
        defer { AgentDialogs.endAction(webView) }
        let result: [String: Any] = await withCheckedContinuation { cont in
            webView.callAsyncJavaScript(AgentInputScript.setFiles, arguments: ["ref": ref, "files": files], in: nil, in: world) { outcome in
                guard case .success(let value) = outcome, let raw = value as? String, let data = raw.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    cont.resume(returning: ["ok": false, "error": "The page didn't take the files."])
                    return
                }
                cont.resume(returning: obj)
            }
        }
        store.noteAgentEdited(tab)
        return result
    }

    static let uploadLimit = 25_000_000

    struct UploadRequest {
        var site: String
        var field: String
        var accept: String
        var multiple: Bool
        var why: String

        /// File types from an `accept` list (".pdf", "image/*"). Empty means any file.
        var contentTypes: [UTType] {
            accept.split(separator: ",").compactMap { part in
                let item = part.trimmingCharacters(in: .whitespaces).lowercased()
                if item.hasPrefix(".") { return UTType(filenameExtension: String(item.dropFirst())) }
                if item == "image/*" { return .image }
                if item == "video/*" { return .movie }
                if item == "audio/*" { return .audio }
                return UTType(mimeType: item)
            }
        }
    }

    // MARK: Downloads

    static func downloads(_ args: [String: Any], store: TabStore) -> [String: Any] {
        let limit = min(max(int(args["limit"]) ?? 8, 1), 30)
        let stamp = DateFormatter()
        stamp.dateFormat = "HH:mm"
        let lines = store.downloads.items.prefix(limit).map { item -> String in
            let state: String
            switch item.state {
            case .choosingDestination: state = "waiting for the person to choose where to save"
            case .downloading: state = item.bytesExpected > 0 ? "downloading \(Int(item.fraction * 100))%" : "downloading"
            case .paused: state = "paused"
            case .finished: state = "done"
            case .failed(let why): state = "failed (\(why))"
            case .cancelled: state = "cancelled"
            }
            let size = item.bytesExpected > 0 ? ", " + ByteCountFormatter.string(fromByteCount: item.bytesExpected, countStyle: .file) : ""
            let folder = item.destination.map { " in " + $0.deletingLastPathComponent().lastPathComponent } ?? ""
            let site = item.sourceURL?.host().map { " from \($0)" } ?? ""
            return "- \(item.filename)\(site): \(state)\(size)\(folder) (started \(stamp.string(from: item.started)))"
        }
        let view = lines.isEmpty ? "No downloads in this window yet." : "Downloads, newest first:\n" + lines.joined(separator: "\n")
        return ["ok": true, "view": view, "count": lines.count]
    }

    static func downloadNote(_ store: TabStore) -> String {
        guard let item = store.downloads.items.first else { return "" }
        return "This started a download of \(item.filename). The person chooses where to save it; check with downloads."
    }

    // MARK: Helpers

    private static let offWindow: [String: Any] = ["ok": false, "error": "That tab isn't in a window right now, so real mouse input can't reach it. Use click with a ref instead."]

    /// Waits briefly for what an event started (a page load, a menu) to show.
    static func settle(_ tab: BrowserTab) async {
        await pause(150)
        let start = Date()
        while tab.webView.isLoading, Date().timeIntervalSince(start) < 8, AgentDialogs.pending(for: tab.webView) == nil {
            await pause(150)
        }
    }

    private static func trimmed(_ found: [String: Any]) -> [String: Any] {
        var out = found
        for key in ["x", "y", "vw", "vh", "drag", "fileInput", "w", "h", "range"] { out[key] = nil }
        if (out["covered"] as? String)?.isEmpty == true { out["covered"] = nil }
        if let covered = out["covered"] as? String { out["note"] = "\(covered) was on top of it, so the pointer reached that first." }
        return out
    }

    private static func error(_ message: String) -> [String: Any] { ["ok": false, "error": message] }

    nonisolated static func int(_ value: Any?) -> Int? {
        if let n = value as? Int { return n }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }

    nonisolated static func double(_ value: Any?) -> Double? {
        if let n = value as? Double { return n }
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String { return Double(s) }
        return nil
    }
}
