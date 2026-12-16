import XCTest
import WebKit
@testable import GroypSurfer

/// Several assistant tasks at once in one window (TabStore+Tasks.swift). Tabs are pending, so
/// nothing loads; turns are started without a bridge.
@MainActor
final class AssistantTasksTests: XCTestCase {
    private func makeStore() -> (TabStore, BrowserTab) {
        let store = TabStore(session: nil, prompter: ScriptedPrompter(), restore: false)
        let origin = BrowserTab(pendingURL: URL(string: "https://origin.example/")!, title: "Origin", host: store)
        store.adopt(origin, at: 1, select: true)
        if let start = store.tabs.first(where: { $0.id != origin.id }) { store.closeTab(start) }
        return (store, origin)
    }

    /// A page `task` opened, the way new_tab does.
    private func opens(_ host: String, task: AssistantSession, in store: TabStore) -> BrowserTab {
        AgentScope.$session.withValue(task) {
            let follow = store.personFollowsAgent
            let tab = BrowserTab(pendingURL: URL(string: "https://\(host)/")!, title: host, host: store)
            store.adopt(tab, at: store.tabs.count, select: false)
            store.noteAgentOpened(tab)
            if follow { store.agentSelect(tab) }
            return tab
        }
    }

    private func begin(_ task: AssistantSession, _ prompt: String) {
        task.setActiveTurnForTesting(UUID().uuidString, prompt: prompt, busy: true)
    }

    private func end(_ task: AssistantSession) { task.setActiveTurnForTesting(nil) }

    func testNewThreadWhileReplyingKeepsTheTaskRunningInTheBackground() {
        let (store, _) = makeStore()
        let first = store.assistant
        begin(first, "compare three laptops")
        store.newAssistantThread()
        XCTAssertFalse(store.assistant === first, "the column has a fresh task")
        XCTAssertEqual(store.backgroundTasks.count, 1)
        XCTAssertTrue(store.backgroundTasks[0] === first)
        XCTAssertTrue(first.busy, "the first task keeps running")
        XCTAssertEqual(first.taskTitle, "compare three laptops")
    }

    func testNewThreadWhenIdleJustStartsOver() {
        let (store, _) = makeStore()
        let first = store.assistant
        store.newAssistantThread()
        XCTAssertTrue(store.assistant === first)
        XCTAssertTrue(store.backgroundTasks.isEmpty)
    }

    func testClosingTheColumnKeepsARunningTask() {
        let (store, _) = makeStore()
        store.openAssistantPanel()
        let first = store.assistant
        begin(first, "find a flight")
        store.setAssistantPanelOpen(false)
        XCTAssertTrue(first.busy)
        XCTAssertTrue(store.backgroundTasks.contains { $0 === first })
    }

    func testTwoTasksWorkInTheirOwnTabsAndCloseOnlyTheirOwn() {
        let (store, origin) = makeStore()
        let first = store.assistant
        begin(first, "compare laptops")
        let laptop = opens("laptops.example", task: first, in: store)
        XCTAssertEqual(store.selectedID, laptop.id, "the person watched the first task")

        store.newAssistantThread()
        let second = store.assistant
        begin(second, "look up the weather")
        let secondTab = AgentScope.$session.withValue(second) { store.agentTabID }
        XCTAssertNotNil(secondTab)
        XCTAssertNotEqual(secondTab, laptop.id, "the second task doesn't take over the first one's page")
        XCTAssertEqual(AgentScope.$session.withValue(first) { store.agentTabID }, laptop.id)
        let weather = opens("weather.example", task: second, in: store)

        end(second)
        XCTAssertNil(store.tab(withID: weather.id), "the second task's research tab closed")
        XCTAssertNil(store.tab(withID: secondTab), "and the tab it was given")
        XCTAssertNotNil(store.tab(withID: laptop.id), "the first task's tab is still open")
        XCTAssertTrue(first.busy)

        end(first)
        XCTAssertNil(store.tab(withID: laptop.id))
        XCTAssertNotNil(store.tab(withID: origin.id))
        XCTAssertTrue(first.finishedUnseen)
        XCTAssertEqual(store.notice?.text, "“compare laptops” is done")
        XCTAssertEqual(store.notice?.actionTitle, "Show")
    }

    func testATaskStartedOnAnUnclaimedTabWorksThere() {
        let (store, origin) = makeStore()
        let first = store.assistant
        begin(first, "compare laptops")
        _ = opens("laptops.example", task: first, in: store)
        store.select(origin)
        store.newAssistantThread()
        let second = store.assistant
        begin(second, "summarize this page")
        XCTAssertEqual(AgentScope.$session.withValue(second) { store.agentTabID }, origin.id)
    }

    func testShowingATaskSwapsItIntoTheColumn() {
        let (store, _) = makeStore()
        let first = store.assistant
        begin(first, "task one")
        store.newAssistantThread()
        let second = store.assistant
        begin(second, "task two")

        store.showTask(first)
        XCTAssertTrue(store.assistant === first)
        XCTAssertEqual(store.backgroundTasks.count, 1)
        XCTAssertTrue(store.backgroundTasks[0] === second, "the running one went to the background")

        end(second)
        XCTAssertTrue(second.finishedUnseen)
        store.showTask(second)
        XCTAssertFalse(second.finishedUnseen, "opening it marks it seen")
        XCTAssertTrue(store.backgroundTasks.contains { $0 === first }, "the first one is still running")
    }

    func testDismissStopsAndRemovesATask() {
        let (store, _) = makeStore()
        let first = store.assistant
        begin(first, "task one")
        store.newAssistantThread()
        store.dismissTask(first)
        XCTAssertTrue(store.backgroundTasks.isEmpty)
        XCTAssertFalse(first.busy)
    }

    func testEachTaskHasItsOwnTaskControl() {
        let (store, _) = makeStore()
        let first = store.assistant
        begin(first, "task one")
        first.grantTaskControl()
        store.newAssistantThread()
        let second = store.assistant
        begin(second, "task two")
        XCTAssertTrue(AgentScope.$session.withValue(first) { store.agentSession.hasTaskControl })
        XCTAssertFalse(AgentScope.$session.withValue(second) { store.agentSession.hasTaskControl })
        XCTAssertFalse(store.agentSession.hasTaskControl, "outside a call, the column's task")
    }

    func testABackgroundTasksApprovalSaysWhichTaskAsks() async {
        let prompter = ScriptedPrompter()
        prompter.choice = 0
        let store = TabStore(session: nil, prompter: prompter, restore: false)
        let first = store.assistant
        begin(first, "book a table")
        store.newAssistantThread()
        _ = await AgentScope.$session.withValue(first) {
            await store.askAgent(tool: "click", detail: "Click Reserve", host: "", caller: .panel)
        }
        XCTAssertTrue(prompter.lastMessage?.hasPrefix("Background task “book a table”") == true, prompter.lastMessage ?? "")
    }
}
