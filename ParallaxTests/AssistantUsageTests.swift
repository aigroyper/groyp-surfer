import XCTest
@testable import Parallax

/// Usage, plan limits, sign-in filtering, per-model efforts, the activity list, and the assistant tab.
@MainActor
final class AssistantUsageTests: XCTestCase {
    private func makeStore() -> TabStore {
        TabStore(session: nil, prompter: ScriptedPrompter(), restore: false)
    }

    func testUsageEventParsesAndAddsUp() {
        let a = PanelUsage(["input": 2, "output": 7, "cache_read": 649, "cache_write": 3501, "cost": 0.0007,
                            "context": 4159, "window": 1_000_000, "model": "claude-haiku-5-5"])
        XCTAssertEqual(a.totalInput, 4152)
        XCTAssertEqual(a.window, 1_000_000)
        let b = PanelUsage(["input": 10, "output": 3, "context": 4200])
        let sum = a + b
        XCTAssertEqual(sum.output, 10)
        XCTAssertEqual(sum.context, 4200, "the latest request is the context in use")
        XCTAssertEqual(sum.window, 1_000_000, "a turn without a window keeps the known one")
        XCTAssertEqual(sum.cost ?? -1, 0.0007, accuracy: 1e-9)
    }

    func testFormatting() {
        XCTAssertEqual(PanelUsageFormat.tokens(950), "950")
        XCTAssertEqual(PanelUsageFormat.tokens(16_516), "16.5k")
        XCTAssertEqual(PanelUsageFormat.tokens(2000), "2k")
        XCTAssertEqual(PanelUsageFormat.tokens(1_000_000), "1M")
        XCTAssertEqual(PanelUsageFormat.cost(0.06184), "$0.06")
        XCTAssertEqual(PanelUsageFormat.cost(0.0007), "<$0.01")
        XCTAssertEqual(PanelUsageFormat.cost(0), "Free")
        XCTAssertNil(PanelUsageFormat.cost(nil))
        var u = PanelUsage()
        u.input = 14980; u.cacheRead = 1536; u.output = 90; u.cost = 0.06
        XCTAssertEqual(PanelUsageFormat.line(u, seconds: 2), "16.5k in · 90 out · 45 tok/s · $0.06")
        XCTAssertEqual(PanelUsageFormat.line(u, seconds: 0), "16.5k in · 90 out · $0.06", "too short to measure")
    }

    func testStreamClockSkipsLongGaps() {
        var clock = PanelStreamClock()
        let t = Date()
        clock.tick(t)
        clock.tick(t.addingTimeInterval(0.5))
        clock.tick(t.addingTimeInterval(1.0))
        clock.tick(t.addingTimeInterval(30)) // waiting on a page tool
        clock.tick(t.addingTimeInterval(30.5))
        XCTAssertEqual(clock.seconds, 1.5, accuracy: 0.001)
    }

    func testUsageEventsLandOnTheirTurnAndSpeedIsMeasured() {
        let store = makeStore()
        let panel = store.assistant
        panel.setActiveTurnForTesting("t1", prompt: "hi", busy: true)
        var t = PanelTranscript()
        t.appendUser("hi", turn: "t1")
        panel.transcript = t
        panel.receiveForTesting(["type": "usage", "id": "t1", "input": 100, "output": 40, "context": 140, "window": 1000])
        panel.receiveForTesting(["type": "usage", "id": "other", "input": 999, "output": 999])
        XCTAssertEqual(panel.transcript.usage["t1"]?.output, 40)
        XCTAssertNil(panel.transcript.usage["other"], "another turn's usage is ignored")
        panel.transcript.streaming["t1"] = PanelStreamClock(last: nil, seconds: 2)
        XCTAssertEqual(panel.transcript.averageSpeed ?? 0, 20, accuracy: 0.01)
        XCTAssertEqual(panel.transcript.latestUsage?.context, 140)
    }

    func testPlanLimitsAreKeptPerBackend() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "AssistantUsageTests-\(UUID().uuidString)"))
        let plan = AssistantPlanUsage(defaults: defaults)
        plan.record(["type": "limits", "backend": "claude", "windows": [
            ["label": "5-hour", "used": 0.66, "resets": 1_794_992_400, "reset_text": ""],
            ["label": "Week", "used": 1.4, "resets": 0, "reset_text": "Nov 19 at 12am"],
        ], "note": ""])
        let claude = try XCTUnwrap(plan.limits["claude"])
        XCTAssertEqual(claude.windows.map(\.label), ["5-hour", "Week"])
        XCTAssertEqual(claude.windows[1].used, 1, "clamped")
        XCTAssertNotNil(claude.windows[0].resetDate)
        // A later reply with no numbers keeps what is shown.
        plan.record(["type": "limits", "backend": "claude", "windows": [], "note": "Claude Code didn't answer."])
        XCTAssertEqual(plan.limits["claude"]?.windows.count, 2)
        // Saved for the next launch.
        XCTAssertEqual(AssistantPlanUsage(defaults: defaults).limits["claude"]?.windows.count, 2)
    }

    func testPickerListsOnlySignedInCLIs() {
        let store = makeStore()
        let panel = store.assistant
        store.settings.assistantBackend = "claude"
        panel.setStatusForTesting {
            $0.grokPath = "/grok"; $0.claudePath = "/claude"; $0.codexPath = "/codex"; $0.cursorPath = "/cursor"
            $0.signedIn = nil
        }
        var backends = Set(PanelModelList.entries(panel: panel, settings: store.settings).map(\.backend))
        XCTAssertEqual(backends, ["claude", "local"], "before the first check only the one in use shows")
        panel.setStatusForTesting { $0.signedIn = ["grok": true, "claude": true, "codex": false, "cursor": false] }
        backends = Set(PanelModelList.entries(panel: panel, settings: store.settings).map(\.backend))
        XCTAssertEqual(backends, ["grok", "claude", "local"])
        XCTAssertTrue(panel.needsSignIn("codex"))
        XCTAssertFalse(panel.canUse("cursor"))
        panel.receiveForTesting(["type": "signin", "signed_in": ["grok": true, "claude": true, "codex": true, "cursor": false]])
        XCTAssertTrue(panel.canUse("codex"), "signing in shows it the next time the menu opens")
    }

    func testGrokEffortsFollowTheModel() {
        let saved = GrokLaunch.discoveredEfforts
        defer { GrokLaunch.discoveredEfforts = saved }
        GrokLaunch.discoveredEfforts = GrokLaunch.parseEfforts([
            "grok-4.7": [["id": "xhigh"], ["id": "high"], ["id": "medium"], ["id": "low"]],
            "grok-4.5": [["id": "high"], ["id": "medium"], ["id": "low"], ["id": "bogus"]],
        ])
        XCTAssertEqual(GrokLaunch.efforts(model: "grok-4.7").map(\.id), ["", "low", "medium", "high", "xhigh"])
        XCTAssertEqual(GrokLaunch.efforts(model: "grok-4.5").map(\.id), ["", "low", "medium", "high"])
        XCTAssertTrue(GrokLaunch.efforts(model: "grok-4.6").contains { $0.id == "high" }, "built-in list has High")
        let store = makeStore()
        store.settings.assistantGrokModel = "grok-4.7"
        store.settings.assistantGrokEffort = "max"
        XCTAssertEqual(store.assistant.grokEffort, "", "an effort the model doesn't take falls back to its default")
        store.settings.assistantGrokEffort = "xhigh"
        store.assistant.setGrokModel("grok-4.5")
        XCTAssertEqual(store.settings.assistantGrokEffort, "", "switching to a model without it resets it")
    }

    func testEachCLIKeepsItsOwnEffort() {
        let store = makeStore()
        store.settings.assistantBackend = "grok"
        store.assistant.setEffort("high", backend: "claude")
        XCTAssertEqual(store.settings.assistantClaudeEffort, "high")
        XCTAssertEqual(store.settings.assistantBackend, "grok", "picking another CLI's effort doesn't switch")
    }

    func testCommandsStreamIntoTheActivityList() {
        let panel = makeStore().assistant
        panel.receiveForTesting(["type": "command", "id": "t", "run": "r1", "command": "ollama pull qwen3.5:2b",
                                 "cwd": "/tmp", "state": "running"])
        panel.receiveForTesting(["type": "command_output", "id": "t", "run": "r1", "delta": "pulling 10%\n"])
        panel.receiveForTesting(["type": "command_output", "id": "t", "run": "r1", "delta": "pulling 100%\n"])
        XCTAssertEqual(panel.runningCommands, 1)
        panel.receiveForTesting(["type": "command", "id": "t", "run": "r1", "command": "ollama pull qwen3.5:2b",
                                 "state": "done", "exit_code": 0, "seconds": 3.2])
        let item = panel.activity[0]
        XCTAssertEqual(item.output, "pulling 10%\npulling 100%\n")
        XCTAssertEqual(item.state, .done)
        XCTAssertFalse(item.canUndo, "commands can't be undone")
        panel.receiveForTesting(["type": "command", "id": "t", "run": "r2", "command": "false", "state": "done", "exit_code": 1])
        XCTAssertEqual(panel.activity[1].state, .failed)
    }

    func testUndoTrashesANewFileAndRestoresAReplacedOne() throws {
        let panel = makeStore().assistant
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("undo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let fresh = folder.appendingPathComponent("notes.md")
        try "new".write(to: fresh, atomically: true, encoding: .utf8)
        panel.recordFile(fresh, bytes: 3, previous: nil)
        panel.undoActivity(panel.activity[0].id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fresh.path), "a new file goes to the Trash")
        XCTAssertEqual(panel.activity[0].state, .undone)

        let replaced = folder.appendingPathComponent("plan.txt")
        try "assistant".write(to: replaced, atomically: true, encoding: .utf8)
        panel.recordFile(replaced, bytes: 9, previous: Data("mine".utf8), replaced: true)
        panel.undoActivity(panel.activity[1].id)
        XCTAssertEqual(try String(contentsOf: replaced, encoding: .utf8), "mine")

        panel.recordFile(replaced, bytes: 9, previous: nil, replaced: true)
        XCTAssertFalse(panel.activity[2].canUndo, "a replaced file with no copy can't be undone")
    }

    func testAssistantPageAddressAndColumn() {
        XCTAssertEqual(InternalPage(url: URL(string: "parallax://assistant")!), .assistant)
        XCTAssertEqual(InternalPage.assistant.url.absoluteString, "parallax://assistant")
        let store = makeStore()
        store.openAssistantPage()
        XCTAssertTrue(store.isAssistantPageVisible)
        store.openAssistantPage()
        XCTAssertEqual(store.tabs.filter { $0.internalPage == .assistant }.count, 1, "one assistant tab per window")
    }

    func testATurnStartedOnTheAssistantTabWorksInAnotherTab() {
        let store = makeStore()
        store.openAssistantPage()
        let page = store.selectedID
        store.assistant.setActiveTurnForTesting("t", prompt: "find a recipe", busy: true)
        XCTAssertNotNil(store.agentTabID)
        XCTAssertNotEqual(store.agentTabID, page, "the assistant never drives its own tab")
        store.assistant.setActiveTurnForTesting(nil)
    }
}
