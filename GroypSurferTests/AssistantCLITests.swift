import XCTest
@testable import GroypSurfer

/// Codex and Cursor in the column: model lists from panel.json, picker rows, and what a turn sends.
@MainActor
final class AssistantCLITests: XCTestCase {
    override func tearDown() {
        CodexLaunch.discovered = []
        CursorLaunch.discovered = []
        super.tearDown()
    }

    private func freshSettings() -> BrowserSettings {
        let defaults = UserDefaults(suiteName: "groyp.tests.cli.\(UUID().uuidString)")!
        return BrowserSettings(defaults: defaults)
    }

    func testCodexModelsAndEffortsComeFromTheBridge() {
        let models = CodexLaunch.parse([
            ["id": "gpt-6-astra", "label": "GPT-6-Astra", "efforts": ["low", "high", "warp"], "default": "low"],
            ["id": "evil; rm", "label": "x"],
            ["id": "default", "label": "nope"],
        ])
        XCTAssertEqual(models.map(\.id), ["gpt-6-astra"])
        XCTAssertEqual(models.first?.efforts, ["low", "high"])
        CodexLaunch.discovered = models
        XCTAssertEqual(CodexLaunch.models.map(\.id), ["default", "gpt-6-astra"])
        XCTAssertEqual(CodexLaunch.efforts(model: "gpt-6-astra").map(\.id), ["", "low", "high"])
        XCTAssertEqual(PanelLaunch.label(backend: "codex", model: "gpt-6-astra", effort: "high"), "GPT-6-Astra · High")
        XCTAssertNil(CodexLaunch.model("bad model"))
    }

    func testCursorHasModelsButNoReasoningRow() {
        CursorLaunch.discovered = CursorLaunch.parse([["id": "gpt-5", "label": "GPT-5"], ["id": "auto", "label": "Auto"]])
        XCTAssertEqual(PanelLaunch.models("cursor").map(\.id), ["default", "gpt-5", "auto"])
        XCTAssertTrue(PanelLaunch.hasMenus("cursor"))
        XCTAssertFalse(PanelLaunch.hasEffort("cursor"))
        XCTAssertTrue(PanelLaunch.efforts("cursor").isEmpty)
        XCTAssertEqual(PanelLaunch.label(backend: "cursor", model: "gpt-5", effort: ""), "GPT-5")
    }

    func testPickingACodexModelDropsAnEffortItDoesNotOffer() {
        CodexLaunch.discovered = [.init(id: "small", label: "Small", efforts: ["low", "medium"], defaultEffort: "low"),
                                  .init(id: "big", label: "Big", efforts: ["low", "ultra"], defaultEffort: "low")]
        let settings = freshSettings()
        let session = AssistantSession(settings: settings)
        settings.assistantBackend = "codex"
        session.setModel("big")
        session.setEffort("ultra")
        XCTAssertEqual(session.launchEffort, "ultra")
        session.setModel("small")
        XCTAssertEqual(settings.assistantCodexModel, "small")
        XCTAssertEqual(session.launchEffort, "")
        XCTAssertEqual(session.connectedName, "Codex")
        XCTAssertEqual(session.destination?.label, "Cloud: OpenAI")
    }

    func testConnectNeedsTheCLIOnThisMac() {
        let settings = freshSettings()
        let session = AssistantSession(settings: settings)
        session.connect("cursor")
        XCTAssertEqual(settings.assistantBackend, "", "Cursor isn't found until panel.json lists its path")
    }

    func testSavedChatsRememberCodexAndCursor() {
        var transcript = PanelTranscript()
        transcript.appendUser("open example.com", turn: "t1", model: "gpt-5", effort: "")
        transcript.apply(.text(id: "t1", delta: "Opened it."))
        let chat = AssistantChat.capture(backend: "cursor", sessionID: "chat-1", model: "gpt-5", effort: "",
                                         transcript: transcript)
        XCTAssertEqual(chat?.backend, "cursor")
        XCTAssertNil(AssistantChat.capture(backend: "other", sessionID: "x", model: "", effort: "", transcript: transcript))
    }
}
