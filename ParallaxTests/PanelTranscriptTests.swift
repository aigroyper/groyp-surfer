import XCTest
@testable import Parallax

final class PanelTranscriptTests: XCTestCase {
    func testDeltasAppendAndAToolUpdatesInPlace() {
        var transcript = PanelTranscript()
        transcript.appendUser("hi", turn: "1")
        transcript.apply(.text(id: "1", delta: "Hel"))
        transcript.apply(.text(id: "1", delta: "lo"))
        XCTAssertEqual(transcript.items[1].text, "Hello")
        XCTAssertEqual(transcript.items.filter { $0.role == .assistant }.count, 1)

        transcript.apply(.tool(id: "1", name: "Click", detail: "e3", state: "running"))
        transcript.apply(.tool(id: "1", name: "Click", detail: "e3", state: "done"))
        let tools = transcript.items.filter { $0.role == .tool }
        XCTAssertEqual(tools.count, 1)
        XCTAssertEqual(tools[0].line, "Click e3")
        XCTAssertEqual(tools[0].toolState, "done")

        transcript.apply(.text(id: "1", delta: "Done"))
        XCTAssertEqual(transcript.items.filter { $0.role == .assistant }.count, 2)
        XCTAssertEqual(transcript.items.last?.text, "Done")
    }

    func testDoneStoresTheSessionAndErrorBecomesAMessage() {
        var transcript = PanelTranscript()
        transcript.apply(.done(id: "1", sessionID: "sess"))
        XCTAssertEqual(transcript.sessionID, "sess")
        transcript.apply(.error(id: "2", text: "not logged in"))
        XCTAssertEqual(transcript.items.last?.role, .assistant)
        XCTAssertEqual(transcript.items.last?.text, "not logged in")
        XCTAssertEqual(transcript.text.contains("not logged in"), true)
    }

    func testDeniedToolLine() {
        var transcript = PanelTranscript()
        transcript.apply(.tool(id: "1", name: "Click", detail: "e3", state: "running"))
        transcript.apply(.tool(id: "1", name: "Click", detail: "e3", state: "denied"))
        XCTAssertEqual(transcript.items.count, 1)
        XCTAssertEqual(transcript.text, "Denied")
    }

    @MainActor
    func testAssistantChoicePersists() {
        let defaults = UserDefaults(suiteName: "parallax.tests.assistant.\(UUID().uuidString)")!
        let settings = BrowserSettings(defaults: defaults)
        XCTAssertEqual(settings.assistantBackend, "")
        XCTAssertEqual(settings.assistantSessionID, "")
        settings.assistantBackend = "claude"
        settings.assistantSessionID = "abc"
        let reloaded = BrowserSettings(defaults: defaults)
        XCTAssertEqual(reloaded.assistantBackend, "claude")
        XCTAssertEqual(reloaded.assistantSessionID, "abc")
    }

    func testBridgeEventParsesTheContract() {
        let text = PanelBridgeEvent.parse(["type": "text", "id": "t", "delta": "Hi"])
        XCTAssertEqual(text, .text(id: "t", delta: "Hi"))
        let done = PanelBridgeEvent.parse(["type": "done", "id": "t", "session": "sess"])
        XCTAssertEqual(done, .done(id: "t", sessionID: "sess"))
    }
}
