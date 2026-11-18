import XCTest
@testable import Parallax

/// Auto mode in Computer mode: no approval popups, except where the injection guard says to ask.
@MainActor
final class ComputerAutoModeTests: XCTestCase {
    private var suite = ""

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func makeStore(auto: Bool, mode: AssistantMode = .computer) -> (TabStore, ScriptedPrompter) {
        suite = "ComputerAutoModeTests.\(UUID().uuidString)"
        let settings = BrowserSettings(defaults: UserDefaults(suiteName: suite)!)
        settings.assistantComputerAuto = auto
        let prompter = ScriptedPrompter()
        prompter.choice = 0  // anything that does ask gets Deny
        let store = TabStore(session: nil, prompter: prompter, restore: false, settings: settings)
        store.assistant.mode = mode
        store.assistant.setActiveTurnForTesting("turn", prompt: "do it", busy: true)
        store.tabs[0].load(URL(string: "https://www.example.com/item")!)
        return (store, prompter)
    }

    /// A click on the selected tab, as the column would send it. True when the gate let it through
    /// (the page has no document, so the click itself then fails with another error).
    private func clickPassesGate(_ store: TabStore) async -> Bool {
        let result = await AgentActions.perform("click", ["ref": "e1"], store: store, caller: .panel)
        return (result["error"] as? String) != "You denied this action"
    }

    func testAutoModeRunsCommandsWithoutAsking() async {
        let (store, prompter) = makeStore(auto: true)
        let result = await store.approveAssistantCommand(AssistantCommand(command: "ollama pull qwen3", cwd: "~"))
        XCTAssertEqual(result["approved"] as? Bool, true)
        XCTAssertTrue(prompter.asked.isEmpty, "no popup")
    }

    func testRiskyCommandsStillAskUnlessTurnedOff() async {
        let (store, prompter) = makeStore(auto: true)
        let risky = AssistantCommand(command: "rm -rf build", cwd: "~")
        let asked = await store.approveAssistantCommand(risky)
        XCTAssertNil(asked["approved"], "denied at the popup")
        XCTAssertEqual(prompter.asked.count, 1)

        store.settings.assistantAutoAsksRisky = false
        let ran = await store.approveAssistantCommand(risky)
        XCTAssertEqual(ran["approved"] as? Bool, true)
        XCTAssertEqual(prompter.asked.count, 1, "no second popup")
    }

    func testWithoutAutoModeCommandsAsk() async {
        let (store, prompter) = makeStore(auto: false)
        _ = await store.approveAssistantCommand(AssistantCommand(command: "ollama pull qwen3", cwd: "~"))
        XCTAssertEqual(prompter.asked.count, 1)
    }

    func testAutoModeOnlyAppliesInComputerMode() {
        let (store, _) = makeStore(auto: true, mode: .search)
        XCTAssertFalse(store.agentAutoApproves)
        store.assistant.mode = .computer
        XCTAssertTrue(store.agentAutoApproves)
    }

    func testAFlaggedPageEndsAutoModeForThatReply() async {
        let (store, prompter) = makeStore(auto: true)
        store.assistant.markFlaggedTurn(site: "evil.example")
        XCTAssertFalse(store.agentAutoApproves)
        _ = await store.approveAssistantCommand(AssistantCommand(command: "ollama pull qwen3", cwd: "~"))
        XCTAssertEqual(prompter.asked.count, 1, "after a flagged page every command asks")
        let clicked = await clickPassesGate(store)
        XCTAssertFalse(clicked, "page actions ask again (and the scripted answer is Deny)")
    }

    func testAutoModeSkipsThePageActionPopup() async {
        let (store, prompter) = makeStore(auto: true)
        let clicked = await clickPassesGate(store)
        XCTAssertTrue(clicked)
        XCTAssertTrue(prompter.asked.isEmpty)
        let (plain, plainPrompter) = makeStore(auto: false)
        let plainClicked = await clickPassesGate(plain)
        XCTAssertFalse(plainClicked)
        XCTAssertEqual(plainPrompter.asked.count, 1)
    }

    func testBlockedSitesStayOffLimitsInAutoMode() async {
        let (store, prompter) = makeStore(auto: true)
        _ = store.settings.blockAssistant(site: "example.com")
        let result = await AgentActions.perform("click", ["ref": "e1"], store: store, caller: .panel)
        XCTAssertEqual(result["ok"] as? Bool, false)
        XCTAssertTrue((result["error"] as? String ?? "").contains("keeps the assistant off"))
        XCTAssertTrue(prompter.asked.isEmpty)
    }

    func testAutoSavedFilesNeverReplaceAnExistingOne() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (store, _) = makeStore(auto: true)
        let draft = AssistantFileDraft(name: "notes.md", content: "one")
        let first = store.saveAssistantFileAutomatically(draft, in: folder)
        let second = store.saveAssistantFileAutomatically(AssistantFileDraft(name: "notes.md", content: "two"), in: folder)
        XCTAssertEqual(first["name"] as? String, "notes.md")
        XCTAssertEqual(second["name"] as? String, "notes 2.md")
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("notes.md"), encoding: .utf8), "one")
    }
}
