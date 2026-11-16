import AppKit
import SwiftUI
import XCTest
@testable import Parallax

@MainActor
final class AgentActionsTests: XCTestCase {
    private func store() -> TabStore {
        TabStore(session: nil, prompter: ScriptedPrompter(), restore: false)
    }

    func testNavigateRejectsScriptURLs() async {
        let result = await AgentActions.perform("navigate", ["url": "javascript:alert(1)"], store: store())
        XCTAssertEqual(result["ok"] as? Bool, false)
    }

    func testListSelectAndClose() async {
        let prompter = ScriptedPrompter()
        prompter.choice = 1
        let store = TabStore(session: nil, prompter: prompter, restore: false)
        let listed = await AgentActions.perform("list_tabs", [:], store: store)
        let tabs = listed["tabs"] as? [[String: Any]]
        XCTAssertEqual(tabs?.count, 1)

        let opened = await AgentActions.perform("new_tab", [:], store: store)
        XCTAssertEqual(opened["ok"] as? Bool, true)
        XCTAssertEqual(store.tabs.count, 2)

        let selected = await AgentActions.perform("select_tab", ["index": 1], store: store)
        XCTAssertEqual(selected["ok"] as? Bool, true)
        XCTAssertEqual(store.selectedIndex, 0)

        _ = await AgentActions.perform("close_tab", ["index": 2], store: store)
        XCTAssertEqual(store.tabs.count, 1)
    }

    func testAssistantPanelToggle() async {
        let store = store()
        XCTAssertFalse(store.settings.assistantPanelOpen)
        let opened = await AgentActions.perform("grok_panel", ["state": "open"], store: store)
        XCTAssertEqual(opened["open"] as? Bool, true)
        XCTAssertTrue(store.settings.assistantPanelOpen)
        _ = await AgentActions.perform("grok_panel", ["state": "collapse"], store: store)
        XCTAssertFalse(store.settings.assistantPanelOpen)
    }

    func testClosingThePanelEndsTheConversation() async {
        let store = store()
        store.settings.assistantBackend = "grok"
        store.settings.assistantSessionID = "sess"
        store.assistant.transcript.appendUser("hi", turn: "1")
        store.assistant.draft = "unsent"
        _ = await AgentActions.perform("grok_panel", ["state": "open"], store: store)
        _ = await AgentActions.perform("grok_panel", ["state": "close"], store: store)
        XCTAssertFalse(store.settings.assistantPanelOpen)
        XCTAssertEqual(store.settings.assistantBackend, "grok")
        XCTAssertEqual(store.settings.assistantSessionID, "")
        XCTAssertTrue(store.assistant.transcript.items.isEmpty)
        XCTAssertEqual(store.assistant.draft, "")
    }

    func testAskGrokDraftsWithoutSending() async {
        let store = store()
        let result = await AgentActions.perform("ask_grok", ["prompt": "hello & world"], store: store, caller: .panel)
        XCTAssertTrue(store.settings.assistantPanelOpen)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(result["method"] as? String, "composer")
        XCTAssertEqual(result["sent"] as? Bool, false)
        XCTAssertEqual(store.assistant.draft, "hello & world")
        XCTAssertTrue(store.assistant.transcript.items.isEmpty)
    }

    func testGrokTargetIsNotAPage() async {
        let prompter = ScriptedPrompter()
        let store = TabStore(session: nil, prompter: prompter, restore: false)
        for name in ["click", "type_text", "screenshot"] {
            let result = await AgentActions.perform(name, ["target": "grok", "ref": "e1", "text": "a"], store: store, caller: .panel)
            XCTAssertEqual(result["ok"] as? Bool, false)
            XCTAssertEqual(result["error"] as? String, "The assistant column is not a web page.")
        }
        XCTAssertTrue(prompter.asked.isEmpty)
    }

    func testReadGrokReturnsTheTranscript() async {
        let store = store()
        store.assistant.transcript.appendUser("hi", turn: "1")
        store.assistant.transcript.apply(.text(id: "1", delta: "yo"))
        let result = await AgentActions.perform("read_grok", [:], store: store, caller: .panel)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertTrue((result["text"] as? String ?? "").contains("yo"))
        XCTAssertTrue(store.settings.assistantPanelOpen)
    }

    func testTunnelClickIsDeniedUntilAllowed() async {
        let prompter = ScriptedPrompter()
        let store = TabStore(session: nil, prompter: prompter, restore: false)
        store.settings.assistantBackend = "claude"
        store.tabs[0].load(URL(string: "https://www.example.com/item")!)
        let denied = await AgentActions.perform("click", ["ref": "e1"], store: store, caller: .local)
        XCTAssertEqual(denied["ok"] as? Bool, false)
        XCTAssertEqual(denied["error"] as? String, "You denied this action")
        XCTAssertFalse(store.agentAttention)
        // A loopback MCP client is not the column, so the prompt does not name the column's backend.
        XCTAssertEqual(prompter.asked, ["A terminal assistant wants to click"])

        prompter.choice = 2
        let allowed = await AgentActions.perform("type_text", ["text": "hi", "ref": "e1"], store: store, caller: .panel)
        XCTAssertEqual(store.settings.agentAllowedHosts, ["example.com"])
        // The page has no document, so the action fails after the gate lets it through.
        XCTAssertEqual(allowed["ok"] as? Bool, false)
        XCTAssertNotEqual(allowed["error"] as? String, "You denied this action")

        let again = await AgentActions.perform("click", ["text": "Go"], store: store, caller: .local)
        XCTAssertNotEqual(again["error"] as? String, "You denied this action")
        XCTAssertEqual(prompter.asked, ["A terminal assistant wants to click", "Claude Code wants to type"])
    }

    func testEvalStaysOff() async {
        let store = store()
        let result = await AgentActions.perform("eval", ["script": "1"], store: store, caller: .panel)
        XCTAssertEqual(result["ok"] as? Bool, false)
        XCTAssertEqual(result["error"] as? String, "Scripts are off")
    }

    func testPanelToolCallRunsInTheApp() async {
        let prompter = ScriptedPrompter()
        let store = TabStore(session: nil, prompter: prompter, restore: false)
        store.settings.assistantBackend = "grok"
        store.tabs[0].load(URL(string: "https://www.example.com/item")!)
        let call: [String: Any] = ["type": "tool_call", "id": "c1", "name": "click", "arguments": ["ref": "e1"]]
        let parsed = PanelBridge.toolCall(in: call)
        let result = await AgentActions.perform(parsed?.name ?? "", parsed?.arguments ?? [:], store: store, caller: .panel)
        let message = PanelBridge.toolResult(id: parsed?.id ?? "", token: "t", result: result)
        XCTAssertEqual(message["type"] as? String, "tool_result")
        XCTAssertEqual((message["result"] as? [String: Any])?["error"] as? String, "You denied this action")
        XCTAssertEqual(prompter.asked, ["Grok Build wants to click"])
    }

    func testAgentAttentionDrawsWhiteEdges() async throws {
        let store = store()
        let host = NSHostingView(rootView: BrowserWindowView(store: store))
        host.frame = NSRect(x: 0, y: 0, width: 800, height: 500)
        host.appearance = NSAppearance(named: .darkAqua)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.alphaValue = 0
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        store.beginAgentAttention()
        try await Task.sleep(for: .milliseconds(400))
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            XCTFail("Window did not produce a bitmap")
            return
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        func brightness(_ x: Int, _ y: Int) -> CGFloat {
            guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return 0 }
            return color.redComponent + color.greenComponent + color.blueComponent
        }
        let w = rep.pixelsWide
        let h = rep.pixelsHigh
        let midY = h / 2
        let midX = w / 2
        // The page sits in a frame inset from the window edge; sample just inside it.
        let edge = Int(Theme.frameInset * (CGFloat(w) / host.bounds.width)) + 3
        let left = brightness(edge, midY)
        let innerLeft = brightness(min(w / 4, 200), midY)
        let right = brightness(w - 1 - edge, midY)
        let innerRight = brightness(w - min(w / 4, 200), midY)
        let top = brightness(midX, h - 1 - edge)
        let innerTop = brightness(midX, h - min(h / 4, 160))
        // Bitmap rows count from the top. The glow rims the page, which starts below the tab bar and
        // toolbar, so look for the bright edge in the upper band rather than at the window's first row.
        let bottom = (2..<(h / 3)).map { brightness(midX, $0) }.max() ?? 0
        let innerBottom = brightness(midX, min(h / 2, 240))
        XCTAssertGreaterThan(left, innerLeft + 0.25, "left \(left) vs \(innerLeft) (\(w)x\(h))")
        XCTAssertGreaterThan(right, innerRight + 0.25, "right \(right) vs \(innerRight)")
        XCTAssertGreaterThan(top, innerTop + 0.25, "top \(top) vs \(innerTop)")
        XCTAssertGreaterThan(bottom, innerBottom + 0.25, "bottom \(bottom) vs \(innerBottom)")
    }

    func testPageLookLightsTheWindow() async {
        let store = store()
        XCTAssertFalse(store.agentAttention)
        _ = await AgentActions.perform("list_tabs", [:], store: store)
        XCTAssertFalse(store.agentAttention)
        _ = await AgentActions.perform("select_tab", ["index": 1], store: store)
        XCTAssertTrue(store.agentAttention)
        try? await Task.sleep(for: .milliseconds(800))
        XCTAssertFalse(store.agentAttention)
    }

    /// A loopback client must ask before it sees tab addresses or the chat. The column does not.
    func testTerminalAsksBeforeListingTabsOrReadingTheChat() async {
        let prompter = ScriptedPrompter()
        let store = TabStore(session: nil, prompter: prompter, restore: false)
        store.assistant.transcript.appendUser("secret question", turn: "1")
        for name in ["list_tabs", "read_grok"] {
            let denied = await AgentActions.perform(name, [:], store: store, caller: .local)
            XCTAssertEqual(denied["error"] as? String, "You denied this action", name)
        }
        let seeded = await AgentActions.perform("ask_grok", ["prompt": "hi"], store: store, caller: .local)
        XCTAssertEqual(seeded["ok"] as? Bool, false)
        XCTAssertEqual(store.assistant.draft, "")
        XCTAssertEqual(prompter.asked.count, 3)
        XCTAssertTrue(store.settings.agentAllowedHosts.isEmpty, "nothing site-shaped to always-allow")

        let listed = await AgentActions.perform("list_tabs", [:], store: store, caller: .panel)
        XCTAssertEqual(listed["ok"] as? Bool, true)
        XCTAssertEqual(prompter.asked.count, 3)
    }

    /// "Always allow" from a read grants reads only; a click on that site still asks.
    func testAReadGrantDoesNotAllowClicks() async {
        let prompter = ScriptedPrompter()
        let store = TabStore(session: nil, prompter: prompter, restore: false)
        store.tabs[0].load(URL(string: "https://www.example.com/item")!)
        prompter.choice = 2
        _ = await AgentActions.perform("read_page", [:], store: store, caller: .panel)
        XCTAssertEqual(store.settings.agentGrants(for: .personal).reads, ["example.com"])
        XCTAssertTrue(store.settings.agentGrants(for: .personal).acts.isEmpty)
        XCTAssertTrue(store.settings.agentGrants(for: .work).isEmpty, "grants stay in their profile")

        prompter.choice = 0
        let click = await AgentActions.perform("click", ["ref": "e1"], store: store, caller: .panel)
        XCTAssertEqual(click["error"] as? String, "You denied this action")
        XCTAssertEqual(prompter.asked.count, 2)
    }

    func testAmbiguousTabPrefixIsAnError() {
        let ids = ["AB12-0000", "AB34-0000", "CD56-0000"]
        XCTAssertEqual(AgentActions.matchingIDs("ab", in: ids), ["AB12-0000", "AB34-0000"])
        XCTAssertEqual(AgentActions.matchingIDs("ab1", in: ids), ["AB12-0000"])
        XCTAssertEqual(AgentActions.matchingIDs("cd56-0000", in: ids), ["CD56-0000"])
        XCTAssertEqual(AgentActions.matchingIDs("", in: ids), [])
    }

    func testAmbiguousTabPrefixIsRefusedByPerform() async {
        let store = store()
        _ = store.newTab(url: nil, focusAddressBar: false)
        let first = store.tabs[0].id.uuidString, second = store.tabs[1].id.uuidString
        let shared = String(zip(first, second).prefix { $0 == $1 }.map(\.0))
        guard !shared.isEmpty else { return } // random ids with no common prefix: nothing ambiguous to try
        let result = await AgentActions.perform("select_tab", ["tab": shared], store: store, caller: .panel)
        XCTAssertTrue((result["error"] as? String ?? "").contains("more than one tab"))
    }

    func testReadPageScriptSkipsPasswordValues() {
        let source = AgentActions.pageSnapshotSource
        XCTAssertTrue(source.contains("isSecret"))
        XCTAssertTrue(source.contains("type === \"password\""))
        XCTAssertTrue(source.contains("if (!isSecret(el)) bits.push(el.value)"))
    }
}
