import AppKit
import WebKit
import XCTest
@testable import Parallax

/// Real mouse and key input, page pop-ups, uploads and downloads for the assistant.
@MainActor
final class AgentInputTests: XCTestCase {
    // MARK: Parsing (no page)

    func testKeyCombosParse() {
        XCTAssertEqual(AgentInput.parseKey("cmd+a"), AgentInput.KeyPress(key: "a", flags: .command))
        XCTAssertEqual(AgentInput.parseKey("Shift+Tab"), AgentInput.KeyPress(key: "Tab", flags: .shift))
        XCTAssertEqual(AgentInput.parseKey("cmd+shift+z"), AgentInput.KeyPress(key: "z", flags: [.command, .shift]))
        XCTAssertEqual(AgentInput.parseKey("enter"), AgentInput.KeyPress(key: "Enter", flags: []))
        XCTAssertEqual(AgentInput.parseKey("page down"), AgentInput.KeyPress(key: "PageDown", flags: []))
        XCTAssertEqual(AgentInput.parseKey("+"), AgentInput.KeyPress(key: "+", flags: []))
        XCTAssertEqual(AgentInput.parseKey("cmd++"), AgentInput.KeyPress(key: "+", flags: .command))
        XCTAssertNil(AgentInput.parseKey("hyper+a"))
    }

    func testComboUses() {
        XCTAssertEqual(AgentInput.use(of: .init(key: "a", flags: .command)), .edit("selectAll:"))
        XCTAssertEqual(AgentInput.use(of: .init(key: "z", flags: [.command, .shift])), .edit("redo:"))
        XCTAssertEqual(AgentInput.use(of: .init(key: "w", flags: .command)), .pageOnly, "browser shortcuts stay in the page")
        XCTAssertEqual(AgentInput.use(of: .init(key: "Enter", flags: [])), .native)
        for key in ["c", "x", "v"] {
            guard case .refused = AgentInput.use(of: .init(key: key, flags: .command)) else { return XCTFail("cmd+\(key) must be refused") }
        }
        guard case .refused = AgentInput.use(of: .init(key: "v", flags: .control)) else { return XCTFail("ctrl+v must be refused") }
    }

    func testArguments() {
        XCTAssertEqual(AgentInput.coordinate([10, 20.5]), CGPoint(x: 10, y: 20.5))
        XCTAssertEqual(AgentInput.coordinate("[10, 20]"), CGPoint(x: 10, y: 20))
        XCTAssertNil(AgentInput.coordinate([1]))
        XCTAssertEqual(AgentInput.modifiers("cmd+shift"), [.command, .shift])
        XCTAssertEqual(AgentInput.modifiers(["ctrl", "alt"]), [.control, .option])
        XCTAssertNil(AgentInput.modifiers("cmd+banana"))
        XCTAssertFalse(AgentInput.wantsRealClick(["ref": "ref_1"]))
        XCTAssertTrue(AgentInput.wantsRealClick(["ref": "ref_1", "clicks": 2]))
        XCTAssertTrue(AgentInput.wantsRealClick(["ref": "ref_1", "button": "right"]))
        XCTAssertTrue(AgentInput.wantsRealClick(["coordinate": [4, 4]]))
        XCTAssertTrue(AgentInput.wantsRealClick(["ref": "ref_1", "modifiers": "cmd"]))
    }

    func testBatchNamesForClickKinds() {
        let steps = AgentBatch.steps(["actions": [["action": "double_click", "ref": "ref_2"], ["action": "right_click", "ref": "ref_3"],
                                                  ["action": "hover", "ref": "ref_4"], ["action": "drag", "from_ref": "ref_5", "to_ref": "ref_6"]]])
        XCTAssertEqual(steps.map(AgentBatch.kind), ["click", "click", "hover", "drag"])
        XCTAssertEqual(steps[0]["clicks"] as? Int, 2)
        XCTAssertEqual(steps[1]["button"] as? String, "right")
        XCTAssertEqual(steps.map(AgentBatch.summary), ["double-click ref_2", "right-click ref_3", "point at ref_4", "drag ref_5 to ref_6"])
    }

    func testPopUpPausesPageToolsOnly() {
        XCTAssertTrue(AgentActions.pausedByDialog("click"))
        XCTAssertTrue(AgentActions.pausedByDialog("read_page"))
        XCTAssertTrue(AgentActions.pausedByDialog("navigate"))
        XCTAssertFalse(AgentActions.pausedByDialog("handle_dialog"))
        XCTAssertFalse(AgentActions.pausedByDialog("new_tab"))
        XCTAssertFalse(AgentActions.pausedByDialog("list_tabs"))
        XCTAssertFalse(AgentActions.pausedByDialog("downloads"))
    }

    func testUploadAcceptTypes() {
        let request = AgentInput.UploadRequest(site: "a", field: "", accept: ".pdf, image/*", multiple: false, why: "")
        XCTAssertEqual(request.contentTypes.count, 2)
        XCTAssertTrue(AgentInput.UploadRequest(site: "a", field: "", accept: "", multiple: false, why: "").contentTypes.isEmpty)
    }

    // MARK: Pages

    static let page = """
    <html><body style="margin:0;font:16px sans-serif">
    <main>
    <h1>Input lab</h1>
    <button id=hov style="width:120px;height:40px" onmouseenter="document.getElementById('tip').hidden=false">Hover me</button>
    <div id=tip hidden>Tooltip shown</div>
    <button id=dbl style="width:120px;height:40px" ondblclick="this.textContent='Double done'">Double me</button>
    <button id=ctx style="width:120px;height:40px" oncontextmenu="event.preventDefault();this.textContent='Menu open'">Right me</button>
    <input id=rng type=range aria-label="Volume" min=0 max=100 value=0 style="width:300px">
    <input id=txt aria-label="Note" value="hello world">
    <div id=card role=button aria-label="Card" draggable=true style="width:80px;height:30px;background:#9cf">Card</div>
    <div id=zone role=button aria-label="Done column" style="width:200px;height:60px;background:#fc9">Done</div>
    <button id=ask onclick="window.answer = confirm('Delete this item?')">Delete</button>
    <button id=later onclick="setTimeout(() => alert('Saved'), 50)">Save</button>
    <label>Resume <input id=file type=file accept=".txt"></label>
    </main>
    <script>
    window.log = [];
    for (const t of ["mouseover","dblclick","contextmenu","keydown"]) document.addEventListener(t, (e) => log.push(t + ":" + e.isTrusted), true);
    document.getElementById("zone").addEventListener("dragover", (e) => e.preventDefault());
    document.getElementById("zone").addEventListener("drop", (e) => { e.preventDefault(); e.currentTarget.textContent = "Dropped"; });
    document.getElementById("file").addEventListener("change", (e) => { window.files = Array.from(e.target.files).map((f) => f.name + ":" + f.size); });
    </script>
    </body></html>
    """

    private var windows: [NSWindow] = []

    override func tearDown() async throws {
        windows.forEach { $0.orderOut(nil) }
        windows = []
        TabStore.uploadChooserOverride = nil
    }

    private func loaded(prompter given: ScriptedPrompter? = nil) async -> TabStore {
        let prompter = given ?? ScriptedPrompter()
        let settings = BrowserSettings(defaults: UserDefaults(suiteName: "parallax.tests.input.\(UUID().uuidString)")!)
        settings.blockYouTubeAds = false
        settings.blockPrimeVideoAds = false
        settings.allowAgent(host: "lab.test", kind: .act, profile: .personal)
        let store = TabStore(session: nil, prompter: prompter, restore: false, settings: settings)
        let webView = store.tabs[0].webView
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.contentView?.addSubview(webView)
        webView.frame = NSRect(x: 0, y: 0, width: 900, height: 900)
        window.orderBack(nil)
        // WebKit passes pointer moves on to the page only in the key window, as for a person's mouse.
        window.makeKey()
        windows.append(window)
        webView.loadHTMLString(Self.page, baseURL: URL(string: "https://lab.test/input"))
        for _ in 0..<80 {
            if let ready = try? await webView.evaluateJavaScript("document.readyState === 'complete' && document.getElementById('hov') ? 'yes' : ''") as? String, ready == "yes" { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return store
    }

    private func refs(_ store: TabStore) async -> [String: String] {
        let read = await AgentActions.perform("read_page", [:], store: store)
        let view = read["view"] as? String ?? ""
        var found: [String: String] = [:]
        for line in view.split(separator: "\n") {
            guard let open = line.firstIndex(of: "\""), let close = line[line.index(after: open)...].firstIndex(of: "\""),
                  let ref = line.range(of: "ref_[0-9]+", options: .regularExpression) else { continue }
            found[String(line[line.index(after: open)..<close])] = String(line[ref])
        }
        return found
    }

    private func js(_ store: TabStore, _ script: String) async -> String {
        let value = try? await store.tabs[0].webView.evaluateJavaScript(script)
        return value.map { "\($0)" } ?? ""
    }

    private func eventually(_ store: TabStore, _ script: String, equals expected: String) async -> String {
        var last = ""
        for _ in 0..<40 {
            last = await js(store, script)
            if last == expected { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return last
    }

    func testHoverDoubleAndRightClickSendTrustedEvents() async {
        let store = await loaded()
        let r = await refs(store)
        let hover = await AgentActions.perform("hover", ["ref": r["Hover me"] ?? "", "dwell_ms": 100], store: store)
        XCTAssertEqual(hover["ok"] as? Bool, true, "\(hover)")
        let shown = await eventually(store, "String(document.getElementById('tip').hidden)", equals: "false")
        let early = await js(store, "log.join(',')")
        XCTAssertEqual(shown, "false", early)

        let double = await AgentActions.perform("click", ["ref": r["Double me"] ?? "", "clicks": 2], store: store)
        XCTAssertEqual(double["real"] as? Bool, true, "\(double)")
        let doubled = await eventually(store, "document.getElementById('dbl').textContent", equals: "Double done")
        XCTAssertEqual(doubled, "Double done")

        let right = await AgentActions.perform("click", ["ref": r["Right me"] ?? "", "button": "right"], store: store)
        XCTAssertEqual(right["ok"] as? Bool, true, "\(right)")
        let menu = await eventually(store, "document.getElementById('ctx').textContent", equals: "Menu open")
        XCTAssertEqual(menu, "Menu open")

        let log = await js(store, "log.join(',')")
        XCTAssertTrue(log.contains("mouseover:true"), log)
        XCTAssertTrue(log.contains("dblclick:true"), log)
        XCTAssertTrue(log.contains("contextmenu:true"), log)
        XCTAssertTrue(log.contains("dblclick:true") && log.contains("contextmenu:true"), "clicks are trusted: \(log)")
    }

    func testDragMovesASliderAndDropsACard() async {
        let store = await loaded()
        let r = await refs(store)
        let slide = await AgentActions.perform("drag", ["from_ref": r["Volume"] ?? "", "dx": 200], store: store)
        XCTAssertEqual(slide["method"] as? String, "mouse", "\(slide)")
        let value = Int(await js(store, "document.getElementById('rng').value")) ?? 0
        XCTAssertGreaterThan(value, 50, "slider moved right")

        let card = r["Card"] ?? ""
        let zone = r["Done column"] ?? ""
        XCTAssertFalse(card.isEmpty || zone.isEmpty, "\(r)")
        let drop = await AgentActions.perform("drag", ["from_ref": card, "to_ref": zone], store: store)
        XCTAssertEqual(drop["method"] as? String, "html5", "\(drop)")
        XCTAssertEqual(drop["dropped"] as? Bool, true)
        let text = await js(store, "document.getElementById('zone').textContent")
        XCTAssertEqual(text, "Dropped")
    }

    func testRealKeysEditAndCombosSelectAll() async {
        let store = await loaded()
        let r = await refs(store)
        let note = r["Note"] ?? ""
        let first = await AgentActions.perform("press_key", ["key": "cmd+a", "ref": note], store: store)
        XCTAssertEqual(first["ok"] as? Bool, true, "\(first)")
        let typed = await AgentActions.perform("press_key", ["key": "x", "ref": note], store: store)
        XCTAssertEqual(typed["real"] as? Bool, true, "\(typed)")
        _ = await AgentActions.perform("press_key", ["key": "Backspace", "ref": note], store: store)
        _ = await AgentActions.perform("press_key", ["key": "y", "ref": note], store: store)
        let value = await eventually(store, "document.getElementById('txt').value", equals: "y")
        XCTAssertEqual(value, "y")
        _ = await AgentActions.perform("press_key", ["key": "Home", "ref": note], store: store)
        _ = await AgentActions.perform("press_key", ["key": "a", "ref": note], store: store)
        _ = await AgentActions.perform("press_key", ["key": "End", "ref": note], store: store)
        _ = await AgentActions.perform("press_key", ["key": "!", "ref": note], store: store)
        let edited = await eventually(store, "document.getElementById('txt').value", equals: "ay!")
        XCTAssertEqual(edited, "ay!", "Home and End move the caret in a field")
        let paste = await AgentActions.perform("press_key", ["key": "cmd+v", "ref": note], store: store)
        XCTAssertEqual(paste["ok"] as? Bool, false)
        XCTAssertTrue((paste["error"] as? String ?? "").contains("clipboard"))
    }

    func testConfirmIsHeldForTheAssistantAndAnswered() async {
        let prompter = ScriptedPrompter(answer: false)
        let store = await loaded(prompter: prompter)
        let r = await refs(store)
        let click = await AgentActions.perform("click", ["ref": r["Delete"] ?? ""], store: store)
        XCTAssertEqual(click["ok"] as? Bool, true, "\(click)")
        let dialog = click["dialog"] as? [String: Any]
        XCTAssertEqual(dialog?["type"] as? String, "confirm", "\(click)")
        XCTAssertEqual(dialog?["message"] as? String, "Delete this item?")
        XCTAssertTrue(prompter.asked.isEmpty, "no sheet for the person while the assistant holds it")

        let read = await AgentActions.perform("read_page", [:], store: store)
        XCTAssertEqual(read["ok"] as? Bool, false)
        XCTAssertTrue((read["error"] as? String ?? "").contains("pop-up"), "\(read)")

        let answered = await AgentActions.perform("handle_dialog", ["accept": true], store: store)
        XCTAssertEqual(answered["answered"] as? String, "OK", "\(answered)")
        let result = await js(store, "String(window.answer)")
        XCTAssertEqual(result, "true")
        let none = await AgentActions.perform("handle_dialog", ["accept": true], store: store)
        XCTAssertEqual(none["ok"] as? Bool, false)
    }

    func testBatchStopsAtAPopUpAndKeepsItsSteps() async {
        let store = await loaded()
        let r = await refs(store)
        let batch = await AgentActions.perform("batch", ["actions": [["action": "click", "ref": r["Delete"] ?? ""],
                                                                     ["action": "double_click", "ref": r["Double me"] ?? ""]]], store: store)
        let steps = batch["steps"] as? [String] ?? []
        XCTAssertEqual(steps.count, 2, "\(batch)")
        XCTAssertTrue(steps.first?.hasSuffix(": done") == true, "\(steps)")
        XCTAssertTrue(steps.dropFirst().first?.contains("pop-up") == true, "\(steps)")
        XCTAssertEqual((batch["dialog"] as? [String: Any])?["type"] as? String, "confirm")
        _ = await AgentActions.perform("handle_dialog", ["accept": false], store: store)
    }

    func testLateAlertAfterAClickIsHeldAndHandedToThePersonWhenUnanswered() async {
        let prompter = ScriptedPrompter()
        let store = await loaded(prompter: prompter)
        let r = await refs(store)
        _ = await AgentActions.perform("click", ["ref": r["Save"] ?? ""], store: store)
        var held: AgentDialogs.Pending?
        for _ in 0..<40 {
            held = AgentDialogs.pending(for: store.tabs[0].webView)
            if held != nil { break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(held?.kind, .alert)
        XCTAssertEqual(held?.message, "Saved")
        // No task owns this tab, so finishing hands it to the person.
        store.handOverAgentDialogs()
        XCTAssertNil(AgentDialogs.pending(for: store.tabs[0].webView))
        XCTAssertEqual(prompter.asked.last, "lab.test says")
    }

    func testUploadUsesOnlyTheFileThePersonPicks() async throws {
        let store = await loaded()
        let r = await refs(store)
        let file = r.first { $0.key.lowercased().contains("resume") }?.value ?? ""
        XCTAssertFalse(file.isEmpty, "\(r)")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("resume-\(UUID().uuidString.prefix(4)).txt")
        try "Ada Lovelace".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        var asked: AgentInput.UploadRequest?
        TabStore.uploadChooserOverride = { request in asked = request; return [url] }
        let upload = await AgentActions.perform("upload_file", ["ref": file, "reason": "your resume"], store: store)
        XCTAssertEqual(upload["ok"] as? Bool, true, "\(upload)")
        XCTAssertEqual(asked?.site, "lab.test")
        XCTAssertEqual(asked?.accept, ".txt")
        XCTAssertEqual(asked?.why, "your resume")
        let names = await js(store, "window.files.join(',')")
        XCTAssertEqual(names, url.lastPathComponent + ":12")

        TabStore.uploadChooserOverride = { _ in nil }
        let cancelled = await AgentActions.perform("upload_file", ["ref": file], store: store)
        XCTAssertEqual(cancelled["ok"] as? Bool, false)
        XCTAssertTrue((cancelled["error"] as? String ?? "").contains("didn't choose"))
    }

    func testClickingAFileFieldPointsToUpload() async {
        let store = await loaded()
        let r = await refs(store)
        let file = r.first { $0.key.lowercased().contains("resume") }?.value ?? ""
        let click = await AgentActions.perform("click", ["ref": file, "clicks": 2], store: store)
        XCTAssertEqual(click["ok"] as? Bool, false)
        XCTAssertTrue((click["error"] as? String ?? "").contains("upload_file"), "\(click)")
    }

    func testDownloadsListIsEmptyAtFirst() async {
        let store = await loaded()
        let list = await AgentActions.perform("downloads", [:], store: store, caller: .panel)
        XCTAssertEqual(list["ok"] as? Bool, true)
        XCTAssertEqual(list["view"] as? String, "No downloads in this window yet.")
    }
}
