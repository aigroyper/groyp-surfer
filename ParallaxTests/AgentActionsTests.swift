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

    func testGrokPanelToggle() async {
        let store = store()
        XCTAssertFalse(store.settings.grokPanelOpen)
        let opened = await AgentActions.perform("grok_panel", ["state": "open"], store: store)
        XCTAssertEqual(opened["open"] as? Bool, true)
        XCTAssertTrue(store.settings.grokPanelOpen)
        _ = await AgentActions.perform("grok_panel", ["state": "collapse"], store: store)
        XCTAssertFalse(store.settings.grokPanelOpen)
    }

    func testClosingThePanelEndsTheConversation() async {
        let store = store()
        store.settings.assistantBackend = "grok"
        store.settings.assistantSessionID = "sess"
        store.grokPanel.transcript.appendUser("hi", turn: "1")
        store.grokPanel.draft = "unsent"
        _ = await AgentActions.perform("grok_panel", ["state": "open"], store: store)
        _ = await AgentActions.perform("grok_panel", ["state": "close"], store: store)
        XCTAssertFalse(store.settings.grokPanelOpen)
        XCTAssertEqual(store.settings.assistantBackend, "grok")
        XCTAssertEqual(store.settings.assistantSessionID, "")
        XCTAssertTrue(store.grokPanel.transcript.items.isEmpty)
        XCTAssertEqual(store.grokPanel.draft, "")
    }

    func testAskGrokDraftsWithoutSending() async {
        let store = store()
        let result = await AgentActions.perform("ask_grok", ["prompt": "hello & world"], store: store)
        XCTAssertTrue(store.settings.grokPanelOpen)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(result["method"] as? String, "composer")
        XCTAssertEqual(result["sent"] as? Bool, false)
        XCTAssertEqual(store.grokPanel.draft, "hello & world")
        XCTAssertTrue(store.grokPanel.transcript.items.isEmpty)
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
        store.grokPanel.transcript.appendUser("hi", turn: "1")
        store.grokPanel.transcript.apply(.text(id: "1", delta: "yo"))
        let result = await AgentActions.perform("read_grok", [:], store: store)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertTrue((result["text"] as? String ?? "").contains("yo"))
        XCTAssertTrue(store.settings.grokPanelOpen)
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
        let left = brightness(2, midY)
        let innerLeft = brightness(min(w / 4, 200), midY)
        let right = brightness(w - 3, midY)
        let innerRight = brightness(w - min(w / 4, 200), midY)
        let top = brightness(midX, h - 3)
        let innerTop = brightness(midX, h - min(h / 4, 160))
        let bottom = brightness(midX, 2)
        let innerBottom = brightness(midX, min(h / 4, 160))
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

    func testReadPageScriptSkipsPasswordValues() {
        let source = AgentActions.pageSnapshotSource
        XCTAssertTrue(source.contains("isSecret"))
        XCTAssertTrue(source.contains("type === \"password\""))
        XCTAssertTrue(source.contains("if (!isSecret(el)) bits.push(el.value)"))
    }
}
