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
        let url = result["url"] as? String ?? ""
        XCTAssertTrue(url.contains("grok.com/?q=hello%20%26%20world"))
    }
}
