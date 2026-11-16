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
        let snapshot = AgentActions.pageSnapshotSource
        XCTAssertTrue(snapshot.contains("inView"))
        XCTAssertTrue(snapshot.contains("isSecret"))
        XCTAssertTrue(snapshot.contains("type === \"password\""))
        XCTAssertTrue(snapshot.contains("if (!isSecret(el)) bits.push(el.value)"))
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

        let elements = read["elements"] as? [[String: Any]] ?? []
        let home = elements.first { ($0["label"] as? String ?? "") == "Home" }
        let post = elements.first { ($0["label"] as? String ?? "").contains("AF Post") }
        let reply = elements.first { ($0["label"] as? String ?? "").contains("Reply") && ($0["label"] as? String ?? "").contains("15") }
        let save = elements.first { ($0["label"] as? String ?? "") == "Save" }
        let composer = elements.first { ($0["label"] as? String ?? "").contains("What's happening") }
        XCTAssertEqual(post?["inView"] as? Bool, true)
        XCTAssertEqual(home?["chrome"] as? Bool, true)
        XCTAssertEqual(composer?["chrome"] as? Bool, true)
        XCTAssertEqual(composer?["focused"] as? Bool, true)
        XCTAssertEqual(save?["disabled"] as? Bool, true)
        XCTAssertNotNil(post?["box"] as? [String: Any])
        if let homeID = home?["id"] as? String, let postID = post?["id"] as? String {
            XCTAssertLessThan(refNumber(postID), refNumber(homeID))
        } else {
            XCTFail("missing home or post ref \(elements.map { $0["label"] as? String ?? "" })")
        }
        let cards = read["cards"] as? [[String: Any]] ?? []
        XCTAssertTrue(cards.contains { ($0["label"] as? String ?? "").contains("AF Post") })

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

        let lower = elements.first { ($0["label"] as? String ?? "").contains("Card Six") }
        let lowerRef = lower?["id"] as? String ?? ""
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

        let replyRef = reply?["id"] as? String ?? ""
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

    private func refNumber(_ id: String) -> Int { Int(id.dropFirst()) ?? 0 }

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
