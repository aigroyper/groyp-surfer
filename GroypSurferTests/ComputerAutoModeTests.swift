import XCTest
@testable import GroypSurfer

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

    /// Runs the approval the way the column would, pressing Skip on the card if one asks.
    private func approve(_ store: TabStore, _ command: AssistantCommand) async -> [String: Any] {
        let task = Task { await store.approveAssistantCommand(command) }
        for _ in 0..<100 {
            if let card = store.assistant.pendingCommand {
                store.assistant.resolveCommand(card.id, .skipped)
                break
            }
            await Task.yield()
        }
        return await task.value
    }

    /// Cards that waited for an answer, as opposed to ones that ran without asking.
    private func asked(_ store: TabStore) -> Int {
        store.assistant.commandCards.filter { $0.decision == .skipped }.count
    }

    func testAutoModeRunsCommandsWithoutAsking() async {
        let (store, prompter) = makeStore(auto: true)
        let result = await approve(store, AssistantCommand(command: "ollama pull qwen3", cwd: "~"))
        XCTAssertEqual(result["approved"] as? Bool, true)
        XCTAssertEqual(asked(store), 0, "no card asked")
        XCTAssertEqual(store.assistant.commandCards.last?.decision, .auto, "still shows a card for the output")
        XCTAssertTrue(prompter.asked.isEmpty, "no popup")
    }

    func testRiskyCommandsStillAskUnlessTurnedOff() async {
        let (store, prompter) = makeStore(auto: true)
        let risky = AssistantCommand(command: "rm -rf build", cwd: "~")
        let skipped = await approve(store, risky)
        XCTAssertNil(skipped["approved"], "skipped on the card")
        XCTAssertEqual(asked(store), 1)

        store.settings.assistantAutoAsksRisky = false
        let ran = await approve(store, risky)
        XCTAssertEqual(ran["approved"] as? Bool, true)
        XCTAssertEqual(asked(store), 1, "no second card asked")
        XCTAssertTrue(prompter.asked.isEmpty, "commands never use a sheet")
    }

    func testWithoutAutoModeCommandsAsk() async {
        let (store, _) = makeStore(auto: false)
        let result = await approve(store, AssistantCommand(command: "ollama pull qwen3", cwd: "~"))
        XCTAssertEqual(result["error"] as? String, "You denied this action")
        XCTAssertEqual(asked(store), 1)
    }

    func testRunAndAlwaysAllowFromTheCard() async {
        let (store, _) = makeStore(auto: false)
        let command = AssistantCommand(command: "ollama pull qwen3", cwd: "~")
        let task = Task { await store.approveAssistantCommand(command, note: "Gets the model") }
        while store.assistant.pendingCommand == nil { await Task.yield() }
        let card = store.assistant.pendingCommand!
        XCTAssertEqual(card.note, "Gets the model")
        XCTAssertEqual(card.summary, "Downloads the model qwen3 with Ollama")
        store.assistant.resolveCommand(card.id, .always("ollama pull"))
        let result = await task.value
        XCTAssertEqual(result["approved"] as? Bool, true)
        XCTAssertTrue(store.settings.allowedCommands.contains("ollama pull"))
        // The next one runs without asking and says why.
        let again = await approve(store, command)
        XCTAssertEqual(again["approved"] as? Bool, true)
        XCTAssertEqual(store.assistant.commandCards.last?.decision, .allowedBefore("ollama pull"))
    }

    func testStopSkipsAWaitingCard() async {
        let (store, _) = makeStore(auto: false)
        let task = Task { await store.approveAssistantCommand(AssistantCommand(command: "ls", cwd: "~")) }
        while store.assistant.pendingCommand == nil { await Task.yield() }
        store.assistant.stop()
        let result = await task.value
        XCTAssertEqual(result["error"] as? String, "You denied this action")
        XCTAssertNil(store.assistant.pendingCommand)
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
        _ = await approve(store, AssistantCommand(command: "ollama pull qwen3", cwd: "~"))
        XCTAssertEqual(asked(store), 1, "after a flagged page every command asks")
        XCTAssertTrue(store.assistant.commandCards.last?.flagged == true)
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
