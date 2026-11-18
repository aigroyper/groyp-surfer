import AppKit
import WebKit
import XCTest
@testable import Parallax

/// A feed that scrolls inside a column, with a composer that would swallow PageDown.
@MainActor
final class AgentScrollTests: XCTestCase {
    func testScrollScriptSetsScrollTop() {
        let source = AgentPageScript.scroll(direction: "down", amount: "page", pixels: 800, ref: "", to: "")
        XCTAssertTrue(source.contains("scrollTop"))
        let call = source.split(separator: "return JSON.stringify(doScroll", maxSplits: 1).last.map(String.init) ?? ""
        XCTAssertFalse(call.contains("PageDown"))
        XCTAssertFalse(call.contains("dispatchKey"))
        let views = AgentPageScript.pageViews
        XCTAssertTrue(views.contains("__pxAgent"), "PageSnapshot.js is not in the app bundle")
        XCTAssertTrue(views.contains("value=(hidden)"))
    }

    func testFeedScrollsWithoutOpeningALinkOrTypingInTheComposer() async throws {
        let suite = "parallax.tests.scroll.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let settings = BrowserSettings(defaults: defaults)
        settings.blockYouTubeAds = false
        settings.blockPrimeVideoAds = false
        settings.allowAgent(host: "example.test", kind: .act, profile: .personal)
        let prompter = ScriptedPrompter()
        prompter.choice = 1
        let store = TabStore(session: nil, prompter: prompter, restore: false, settings: settings)
        let webView = store.tabs[0].webView
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.alphaValue = 0
        window.contentView?.addSubview(webView)
        webView.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        webView.loadHTMLString(Self.feedHTML, baseURL: URL(string: "https://example.test/home"))
        let ready = await pageString(webView, "document.getElementById('timeline') && document.getElementById('timeline').clientHeight > 100 ? 'yes' : ''")
        XCTAssertEqual(ready, "yes")
        _ = await pageString(webView, "document.getElementById('composer').focus(); document.activeElement.id")

        let read = await AgentActions.perform("read_page", [:], store: store, caller: .local)
        XCTAssertEqual(read["ok"] as? Bool, true, "\(read)")
        let viewport = read["viewport"] as? [String: Any]
        XCTAssertEqual(viewport?["scrollY"] as? Int ?? int(viewport?["scrollY"]), 0)
        XCTAssertGreaterThan(int(viewport?["maxScrollY"]) ?? 0, 200)
        XCTAssertTrue((viewport?["scroller"] as? String ?? "").contains("timeline"))

        let view = read["view"] as? String ?? ""
        let post = line(view, "link \"AF Post\"")
        let save = line(view, "button \"Save\"")
        let composer = line(view, "What's happening")
        XCTAssertFalse(post.isEmpty, view)
        XCTAssertTrue(save.contains("disabled"), save)
        XCTAssertTrue(composer.hasPrefix("- textbox") || composer.contains("textbox"), composer)
        XCTAssertTrue(composer.contains("focused"), composer)
        XCTAssertTrue(line(view, "link \"Home\"").contains("-> /home"), view)
        XCTAssertTrue(view.contains("- navigation"), view)
        XCTAssertTrue(view.contains("scrollable [ref_"), view)
        // Refs are stable: a second read hands out the same ids.
        let again = await AgentActions.perform("read_page", [:], store: store, caller: .local)
        XCTAssertEqual(line(again["view"] as? String ?? "", "link \"AF Post\""), post)

        let pressed = await AgentActions.perform("press_key", ["key": "PageDown", "target": "page"], store: store, caller: .local)
        XCTAssertEqual(pressed["ok"] as? Bool, true, "\(pressed)")
        XCTAssertGreaterThan(int(pressed["after"]) ?? 0, int(pressed["before"]) ?? 0)
        XCTAssertTrue((pressed["scroller"] as? String ?? "").contains("timeline"))
        let focusedAfterKey = await pageString(webView, "document.activeElement ? document.activeElement.id : ''")
        XCTAssertNotEqual(focusedAfterKey, "composer")
        let windowScroll = await pageString(webView, "String(window.scrollY)")
        XCTAssertEqual(windowScroll, "0")

        let top = await AgentActions.perform("scroll", ["to": "top"], store: store, caller: .local)
        XCTAssertEqual(top["ok"] as? Bool, true, "\(top)")
        XCTAssertEqual(int(top["after"]) ?? -1, 0)
        let down = await AgentActions.perform("scroll", ["direction": "down", "amount": "page"], store: store, caller: .local)
        XCTAssertEqual(down["ok"] as? Bool, true, "\(down)")
        XCTAssertGreaterThan(int(down["after"]) ?? 0, int(down["before"]) ?? 0)
        XCTAssertEqual(down["atTop"] as? Bool, false)
        XCTAssertTrue((down["scroller"] as? String ?? "").contains("timeline"))
        let hrefBeforeClick = await pageString(webView, "location.href")
        XCTAssertFalse(hrefBeforeClick.contains("/user/"), hrefBeforeClick)

        let lowerRef = ref(line(view, "Card Six"))
        XCTAssertFalse(lowerRef.isEmpty)
        let moved = await AgentActions.perform(
            "click",
            ["ref": lowerRef, "mode": "scroll_into_view"],
            store: store,
            caller: .local
        )
        XCTAssertEqual(moved["ok"] as? Bool, true, "\(moved)")
        let hrefAfterMove = await pageString(webView, "location.href")
        XCTAssertFalse(hrefAfterMove.contains("/user/"), hrefAfterMove)

        let replyRef = ref(line(view, "button \"Reply\""))
        let focused = await AgentActions.perform("click", ["ref": replyRef, "mode": "focus"], store: store, caller: .local)
        XCTAssertEqual(focused["ok"] as? Bool, true, "\(focused)")
        XCTAssertEqual(focused["focused"] as? Bool, true)
        let hrefAfterFocus = await pageString(webView, "location.href")
        XCTAssertFalse(hrefAfterFocus.contains("/user/"), hrefAfterFocus)

        let named = await AgentActions.perform(
            "click",
            ["text": "Reply 15", "mode": "scroll_into_view"],
            store: store,
            caller: .local
        )
        XCTAssertEqual(named["ok"] as? Bool, true, "\(named)")

        let waited = await AgentActions.perform("wait", ["for": "ready", "timeoutMs": 2000], store: store, caller: .local)
        XCTAssertEqual(waited["ok"] as? Bool, true, "\(waited)")
        let found = await AgentActions.perform("wait", ["for": "text", "text": "Card Six", "timeoutMs": 2000], store: store, caller: .local)
        XCTAssertEqual(found["ok"] as? Bool, true, "\(found)")
    }

    /// read_page is an accessibility tree: roles, names, states and refs; hidden parts and secrets stay out.
    /// The refs drive type_text, select_option and click.
    func testTreeShowsRolesAndStatesAndRefsDriveActions() async throws {
        let suite = "parallax.tests.tree.\(UUID().uuidString)"
        let settings = BrowserSettings(defaults: UserDefaults(suiteName: suite)!)
        settings.allowAgent(host: "shop.test", kind: .act, profile: .personal)
        let store = TabStore(session: nil, prompter: ScriptedPrompter(), restore: false, settings: settings)
        let webView = store.tabs[0].webView
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.alphaValue = 0
        window.contentView?.addSubview(webView)
        webView.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        webView.loadHTMLString("""
        <!doctype html><title>Shop</title>
        <header><nav aria-label="Main"><a href="/cart?id=7&amp;utm=x">Cart</a></nav></header>
        <main>
          <h1>Toothbrushes</h1>
          <form onsubmit="event.preventDefault(); document.title = 'searched ' + this.q.value">
            <label for="q">Search the shop</label><input id="q" name="q">
            <input id="pw" type="password" value="hunter2" aria-label="Password">
            <select id="sort" aria-label="Sort by"><option>Featured</option><option>Price: Low to High</option></select>
            <label><input type="checkbox" id="prime" checked> Prime only</label>
            <button type="submit">Go</button>
          </form>
          <div style="display:none"><button>Hidden button</button></div>
          <p aria-hidden="true">Decoration</p>
          <ul><li>Soft bristles <b>$4.99</b></li><li>Medium bristles $5.99</li></ul>
          <button aria-expanded="false" onclick="this.setAttribute('aria-expanded','true')"><svg width="16" height="16"></svg></button>
        </main>
        """, baseURL: URL(string: "https://shop.test/"))
        let ready = await pageString(webView, "document.getElementById('prime') ? 'yes' : ''")
        XCTAssertEqual(ready, "yes")

        let read = await AgentActions.perform("read_page", [:], store: store, caller: .panel)
        let view = read["view"] as? String ?? ""
        XCTAssertEqual(read["ok"] as? Bool, true, "\(read)")
        XCTAssertTrue(view.hasPrefix("Page: Shop\nURL: https://shop.test/"), view)
        XCTAssertTrue(view.contains("navigation \"Main\""), view)
        XCTAssertTrue(line(view, "link \"Cart\"").hasSuffix("-> /cart?id=7"), view)
        XCTAssertTrue(view.contains("heading \"Toothbrushes\" level=1"), view)
        let search = line(view, "textbox \"Search the shop\"")
        XCTAssertFalse(search.isEmpty, view)
        XCTAssertTrue(line(view, "textbox \"Password\"").contains("value=(hidden)"), view)
        XCTAssertFalse(view.contains("hunter2"))
        XCTAssertTrue(line(view, "combobox \"Sort by\"").contains("options=[Featured|Price: Low to High]"), view)
        XCTAssertTrue(line(view, "checkbox \"Prime only\"").contains("checked"), view)
        XCTAssertFalse(view.contains("Hidden button"))
        XCTAssertFalse(view.contains("Decoration"))
        XCTAssertTrue(view.contains("Soft bristles $4.99"), view)
        let icon = line(view, "no label")
        XCTAssertTrue(icon.contains("collapsed"), view)
        // The labels are names, not repeated as text.
        XCTAssertEqual(view.components(separatedBy: "Search the shop").count, 2, view)

        let interactive = await AgentActions.perform("read_page", ["filter": "interactive"], store: store, caller: .panel)
        let controls = interactive["view"] as? String ?? ""
        XCTAssertFalse(controls.contains("Soft bristles"), controls)
        XCTAssertTrue(controls.contains("button \"Go\""), controls)

        let chosen = await AgentActions.perform("select_option", ["ref": ref(line(view, "Sort by")), "value": "price: low"],
                                                store: store, caller: .panel)
        XCTAssertEqual(chosen["selected"] as? String, "Price: Low to High", "\(chosen)")
        let sort = await pageString(webView, "document.getElementById('sort').value")
        XCTAssertEqual(sort, "Price: Low to High")

        // Old e-style and bare numbers name the same ref.
        let bare = ref(search).replacingOccurrences(of: "ref_", with: "")
        let typed = await AgentActions.perform("type_text", ["ref": bare, "text": "soft", "submit": true], store: store, caller: .panel)
        XCTAssertEqual(typed["ok"] as? Bool, true, "\(typed)")
        let title = await pageString(webView, "document.title.startsWith('searched') ? document.title : ''")
        XCTAssertEqual(title, "searched soft")

        let opened = await AgentActions.perform("click", ["ref": ref(icon)], store: store, caller: .panel)
        XCTAssertEqual(opened["ok"] as? Bool, true, "\(opened)")
        let after = await AgentActions.perform("read_page", [:], store: store, caller: .panel)
        XCTAssertTrue(line(after["view"] as? String ?? "", ref(icon)).contains("expanded"))

        let found = await AgentActions.perform("find", ["query": "medium bristles"], store: store, caller: .panel)
        let hits = found["view"] as? String ?? ""
        XCTAssertEqual(int(found["matches"]), 1, hits)
        XCTAssertTrue(hits.contains("Medium bristles $5.99"), hits)
        XCTAssertTrue(hits.contains("Soft bristles"), "the line before a match comes along: \(hits)")

        let text = await AgentActions.perform("get_page_text", [:], store: store, caller: .panel)
        let markdown = text["view"] as? String ?? ""
        XCTAssertTrue(markdown.contains("# Toothbrushes"), markdown)
        XCTAssertTrue(markdown.contains("- Soft bristles **$4.99**"), markdown)

        _ = await pageString(webView, "document.querySelector('main').insertAdjacentHTML('beforeend', '<label><input type=checkbox id=human> I am human</label>'); 'ok'")
        let fresh = await AgentActions.perform("read_page", [:], store: store, caller: .panel)
        let human = ref(line(fresh["view"] as? String ?? "", "I am human"))
        let refused = await AgentActions.perform("click", ["ref": human], store: store, caller: .panel)
        XCTAssertTrue((refused["error"] as? String ?? "").contains("CAPTCHA"), "\(refused)")
        let unchecked = await pageString(webView, "String(document.getElementById('human').checked)")
        XCTAssertEqual(unchecked, "false")

        let gone = await AgentActions.perform("click", ["ref": "ref_9999"], store: store, caller: .panel)
        XCTAssertTrue((gone["error"] as? String ?? "").contains("read_page again"), "\(gone)")

        // A batch runs in order, names what it hit, and hands back the new tree.
        let batch = await AgentActions.perform("batch", ["actions": [
            ["action": "select", "ref": ref(line(view, "Sort by")), "value": "Featured"],
            ["action": "type", "ref": ref(search), "text": "medium"],
            ["action": "click", "ref": "ref_9999"],
            ["action": "click", "ref": ref(line(view, "button \"Go\""))],
        ]], store: store, caller: .panel)
        let report = batch["view"] as? String ?? ""
        XCTAssertEqual(batch["ok"] as? Bool, false)
        XCTAssertTrue(report.contains("1. choose \"Featured\" in"), report)
        XCTAssertTrue(report.contains("(textbox \"Search the shop\"): done"), report)
        XCTAssertTrue(report.contains("3. click ref_9999: failed"), report)
        XCTAssertTrue(report.contains("1 later actions did not run"), report)
        XCTAssertTrue(report.contains("The page now:\nPage: "), report)
        let typedAgain = await pageString(webView, "document.getElementById('q').value")
        XCTAssertEqual(typedAgain, "medium")

        let shot = await AgentActions.perform("screenshot", ["marks": true], store: store, caller: .panel)
        XCTAssertEqual(shot["ok"] as? Bool, true)
        XCTAssertGreaterThan(int(shot["marked"]) ?? 0, 3)
    }

    /// The assistant may fill a search box but never a password, card or one-time-code field.
    func testTypeTextRefusesSecretFields() async throws {
        let suite = "parallax.tests.secret.\(UUID().uuidString)"
        let settings = BrowserSettings(defaults: UserDefaults(suiteName: suite)!)
        settings.allowAgent(host: "shop.test", kind: .act, profile: .personal)
        let store = TabStore(session: nil, prompter: ScriptedPrompter(), restore: false, settings: settings)
        let webView = store.tabs[0].webView
        webView.loadHTMLString("""
        <input id="q" type="search"><input id="pw" type="password">
        <input id="cc" autocomplete="cc-number"><input id="otp" autocomplete="one-time-code">
        <input id="np" type="text" autocomplete="new-password">
        """, baseURL: URL(string: "https://shop.test/"))
        let ready = await pageString(webView, "document.getElementById('np') ? 'yes' : ''")
        XCTAssertEqual(ready, "yes")

        let search = await AgentActions.perform("type_text", ["selector": "#q", "text": "toothbrush"], store: store, caller: .panel)
        XCTAssertEqual(search["ok"] as? Bool, true, "\(search)")
        let typed = await pageString(webView, "document.getElementById('q').value")
        XCTAssertEqual(typed, "toothbrush")
        for id in ["pw", "cc", "otp", "np"] {
            let result = await AgentActions.perform("type_text", ["selector": "#\(id)", "text": "secret"], store: store, caller: .panel)
            XCTAssertEqual(result["ok"] as? Bool, false, id)
            XCTAssertTrue((result["error"] as? String ?? "").contains("password"), id)
            let value = await pageString(webView, "document.getElementById('\(id)').value")
            XCTAssertEqual(value, "", id)
        }
    }

    /// The first tree line containing `text`, trimmed.
    private func line(_ view: String, _ text: String) -> String {
        view.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.first { $0.contains(text) } ?? ""
    }

    private func ref(_ line: String) -> String {
        guard let open = line.range(of: "[ref_"), let close = line[open.upperBound...].firstIndex(of: "]") else { return "" }
        return String(line[line.index(after: open.lowerBound)..<close])
    }

    private func int(_ value: Any?) -> Int? {
        if let n = value as? Int { return n }
        if let n = value as? NSNumber { return n.intValue }
        if let n = value as? Double { return Int(n) }
        return nil
    }

    private func pageString(_ webView: WKWebView, _ js: String) async -> String {
        for _ in 0..<40 {
            if let value = try? await webView.evaluateJavaScript(js) as? String, !value.isEmpty { return value }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return ""
    }

    private static let feedHTML = """
    <!doctype html>
    <html><head><meta charset="utf-8"><title>Feed</title>
    <style>
      html, body { margin: 0; }
      nav { height: 40px; display: flex; gap: 12px; align-items: center; }
      #timeline { height: 320px; overflow-y: auto; }
      article { height: 280px; }
      #composer { position: fixed; left: 0; right: 0; bottom: 0; height: 48px; }
    </style></head>
    <body>
      <nav>
        <a href="https://example.test/home">Home</a>
        <a href="https://example.test/search">Search</a>
      </nav>
      <div id="timeline">
        <article>
          <a href="https://example.test/user/one">AF Post</a>
          <button aria-label="Reply">15</button>
          <button disabled>Save</button>
        </article>
        <article><a href="https://example.test/user/two">Card Two</a></article>
        <article><a href="https://example.test/user/three">Card Three</a></article>
        <article><a href="https://example.test/user/four">Card Four</a></article>
        <article><a href="https://example.test/user/five">Card Five</a></article>
        <article><a href="https://example.test/user/six">Card Six</a></article>
      </div>
      <div id="composer" contenteditable="true">What's happening?</div>
    </body></html>
    """
}
