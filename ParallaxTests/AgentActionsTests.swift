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
        let store = store()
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

    func testAskGrokBuildsPromptURL() async {
        let store = store()
        let result = await AgentActions.perform("ask_grok", ["prompt": "hello & world"], store: store)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertTrue(store.settings.grokPanelOpen)
        if (result["method"] as? String) == "url" {
            XCTAssertTrue((result["url"] as? String ?? "").contains("hello%20%26%20world"))
        } else {
            XCTAssertEqual(result["method"] as? String, "composer")
        }
    }

    func testTunnelClickIsDeniedUntilAllowed() async {
        let prompter = ScriptedPrompter()
        let store = TabStore(session: nil, prompter: prompter, restore: false)
        store.tabs[0].load(URL(string: "https://www.example.com/item")!)
        let denied = await AgentActions.perform("click", ["ref": "e1"], store: store, caller: .tunnel)
        XCTAssertEqual(denied["ok"] as? Bool, false)
        XCTAssertEqual(denied["error"] as? String, "You denied this action")
        XCTAssertEqual(prompter.asked, ["Grok wants to click"])

        prompter.choice = 2
        let allowed = await AgentActions.perform("type_text", ["text": "hi", "ref": "e1"], store: store, caller: .tunnel)
        XCTAssertEqual(store.settings.agentAllowedHosts, ["example.com"])
        // The page has no document, so the action fails after the gate lets it through.
        XCTAssertEqual(allowed["ok"] as? Bool, false)
        XCTAssertNotEqual(allowed["error"] as? String, "You denied this action")

        let again = await AgentActions.perform("click", ["text": "Go"], store: store, caller: .tunnel)
        XCTAssertNotEqual(again["error"] as? String, "You denied this action")
        XCTAssertEqual(prompter.asked, ["Grok wants to click", "Grok wants to type"])
    }

    func testTunnelEvalStaysOff() async {
        let store = store()
        let result = await AgentActions.perform("eval", ["script": "1"], store: store, caller: .tunnel)
        XCTAssertEqual(result["ok"] as? Bool, false)
        XCTAssertTrue((result["error"] as? String ?? "").contains("connector"))
    }
}
