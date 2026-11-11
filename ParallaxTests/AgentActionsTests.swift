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
        store.tabs[0].load(URL(string: "https://www.example.com/item")!)
        let denied = await AgentActions.perform("click", ["ref": "e1"], store: store, caller: .local)
        XCTAssertEqual(denied["ok"] as? Bool, false)
        XCTAssertEqual(denied["error"] as? String, "You denied this action")
        XCTAssertEqual(prompter.asked, ["Grok wants to click"])

        prompter.choice = 2
        let allowed = await AgentActions.perform("type_text", ["text": "hi", "ref": "e1"], store: store, caller: .panel)
        XCTAssertEqual(store.settings.agentAllowedHosts, ["example.com"])
        // The page has no document, so the action fails after the gate lets it through.
        XCTAssertEqual(allowed["ok"] as? Bool, false)
        XCTAssertNotEqual(allowed["error"] as? String, "You denied this action")

        let again = await AgentActions.perform("click", ["text": "Go"], store: store, caller: .local)
        XCTAssertNotEqual(again["error"] as? String, "You denied this action")
        XCTAssertEqual(prompter.asked, ["Grok wants to click", "Grok wants to type"])
    }

    func testEvalStaysOff() async {
        let store = store()
        let result = await AgentActions.perform("eval", ["script": "1"], store: store, caller: .panel)
        XCTAssertEqual(result["ok"] as? Bool, false)
        XCTAssertEqual(result["error"] as? String, "Scripts are off")
    }

    func testPauseBlocksListTabs() async {
        let store = store()
        store.settings.assistantPaused = true
        let result = await AgentActions.perform("list_tabs", [:], store: store, caller: .panel)
        XCTAssertEqual(result["error"] as? String, "The assistant is paused")
    }

    func testPanelToolCallRunsInTheApp() async {
        let prompter = ScriptedPrompter()
        let store = TabStore(session: nil, prompter: prompter, restore: false)
        store.tabs[0].load(URL(string: "https://www.example.com/item")!)
        let call: [String: Any] = ["type": "tool_call", "id": "c1", "name": "click", "arguments": ["ref": "e1"]]
        let parsed = PanelBridge.toolCall(in: call)
        let result = await AgentActions.perform(parsed?.name ?? "", parsed?.arguments ?? [:], store: store, caller: .panel)
        let message = PanelBridge.toolResult(id: parsed?.id ?? "", token: "t", result: result)
        XCTAssertEqual(message["type"] as? String, "tool_result")
        XCTAssertEqual((message["result"] as? [String: Any])?["error"] as? String, "You denied this action")
        XCTAssertEqual(prompter.asked, ["Grok wants to click"])
    }

    func testReadPageScriptSkipsPasswordValues() {
        let source = AgentActions.pageSnapshotSource
        XCTAssertTrue(source.contains("isSecret"))
        XCTAssertTrue(source.contains("type === \"password\""))
        XCTAssertTrue(source.contains("if (!isSecret(el)) bits.push(el.value)"))
    }
}
