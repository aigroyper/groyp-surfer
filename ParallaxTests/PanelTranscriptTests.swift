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

    func testDoneStoresTheSessionAndErrorIsItsOwnRole() {
        var transcript = PanelTranscript()
        transcript.apply(.done(id: "1", sessionID: "sess"))
        XCTAssertEqual(transcript.sessionID, "sess")
        transcript.apply(.error(id: "2", text: "not logged in"))
        XCTAssertEqual(transcript.items.last?.role, .error)
        XCTAssertEqual(transcript.turns().last?.errors.map(\.text), ["not logged in"])
        XCTAssertEqual(transcript.turns().last?.responseText, "", "an error is not the reply")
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
        XCTAssertEqual(settings.assistantGrokModel, GrokLaunch.defaultModel)
        XCTAssertEqual(settings.assistantGrokEffort, "")
        XCTAssertEqual(settings.assistantSessionID, "")
        XCTAssertEqual(settings.assistantLocalURL, BrowserSettings.defaultLocalEndpoint)
        XCTAssertEqual(settings.assistantLocalModel, "")
        XCTAssertEqual(settings.assistantLocalKey, "")
        settings.assistantBackend = "local"
        settings.assistantLocalURL = "http://127.0.0.1:1234/v1"
        settings.assistantLocalModel = "qwen"
        settings.assistantLocalKey = "secret"
        settings.assistantSessionID = "abc"
        defaults.set("abc", forKey: "settings.assistant.session")
        let reloaded = BrowserSettings(defaults: defaults)
        XCTAssertEqual(reloaded.assistantBackend, "local")
        XCTAssertEqual(reloaded.assistantLocalURL, "http://127.0.0.1:1234/v1")
        XCTAssertEqual(reloaded.assistantLocalModel, "qwen")
        XCTAssertEqual(reloaded.assistantLocalKey, "secret")
        XCTAssertEqual(reloaded.assistantSessionID, "")
        XCTAssertNil(defaults.string(forKey: "settings.assistant.session"))
    }

    @MainActor
    func testGrokModelChangeStartsANewChatAndKeepsTheDraft() {
        let defaults = UserDefaults(suiteName: "parallax.tests.grok-launch.\(UUID().uuidString)")!
        defaults.set("not-a-model", forKey: "settings.assistant.grokModel")
        defaults.set("ultra", forKey: "settings.assistant.grokEffort")
        let settings = BrowserSettings(defaults: defaults)
        XCTAssertEqual(settings.assistantGrokModel, "grok-4.7")
        XCTAssertEqual(settings.assistantGrokEffort, "")

        settings.assistantBackend = "grok"
        settings.assistantSessionID = "sess"
        let session = AssistantSession(settings: settings)
        session.transcript.appendUser("hi", turn: "1")
        session.stageTyped("keep me")
        session.setGrokModel("nope")
        XCTAssertEqual(settings.assistantGrokModel, "grok-4.7")
        XCTAssertEqual(settings.assistantSessionID, "sess")
        session.setGrokModel("grok-4.7")
        XCTAssertEqual(session.transcript.items.count, 1)
        session.setGrokModel("grok-4.6")
        XCTAssertEqual(settings.assistantGrokModel, "grok-4.6")
        XCTAssertEqual(settings.assistantSessionID, "")
        XCTAssertTrue(session.transcript.items.isEmpty)
        XCTAssertEqual(session.draft, "keep me")
        session.setGrokEffort("low")
        XCTAssertEqual(settings.assistantGrokEffort, "low")
        XCTAssertEqual(session.draft, "keep me")

        let reloaded = BrowserSettings(defaults: defaults)
        XCTAssertEqual(reloaded.assistantGrokModel, "grok-4.6")
        XCTAssertEqual(reloaded.assistantGrokEffort, "low")
    }

    @MainActor
    func testClaudeModelAndEffortKeepTheChatAndPersist() {
        let defaults = UserDefaults(suiteName: "parallax.tests.claude-launch.\(UUID().uuidString)")!
        defaults.set("gpt", forKey: "settings.assistant.claudeModel")
        defaults.set("ultra", forKey: "settings.assistant.claudeEffort")
        let settings = BrowserSettings(defaults: defaults)
        XCTAssertEqual(settings.assistantClaudeModel, "default")
        XCTAssertEqual(settings.assistantClaudeEffort, "")

        settings.assistantBackend = "claude"
        settings.assistantSessionID = "sess"
        let session = AssistantSession(settings: settings)
        session.transcript.appendUser("hi", turn: "1", model: "opus", effort: "high")
        XCTAssertEqual(session.transcript.turns()[0].launchLabel, "Opus · High")
        session.setModel("nope")
        XCTAssertEqual(settings.assistantClaudeModel, "default")
        session.setModel("opus")
        session.setEffort("high")
        XCTAssertEqual(settings.assistantClaudeModel, "opus")
        XCTAssertEqual(settings.assistantClaudeEffort, "high")
        XCTAssertEqual(settings.assistantGrokModel, GrokLaunch.defaultModel)
        XCTAssertEqual(settings.assistantSessionID, "sess")
        XCTAssertEqual(session.transcript.items.count, 1)

        let rerun = session.prepareRerun(turnID: "1", model: "sonnet", effort: "max")
        XCTAssertEqual(rerun?.text, "hi")
        XCTAssertEqual(settings.assistantClaudeModel, "sonnet")
        XCTAssertEqual(settings.assistantClaudeEffort, "max")
        XCTAssertEqual(settings.assistantSessionID, "sess")

        let reloaded = BrowserSettings(defaults: defaults)
        XCTAssertEqual(reloaded.assistantClaudeModel, "sonnet")
        XCTAssertEqual(reloaded.assistantClaudeEffort, "max")
    }

    @MainActor
    func testAFinishedChatCanBeReopenedAndRunAgainOnAnotherModel() {
        let defaults = UserDefaults(suiteName: "parallax.tests.recent-chat.\(UUID().uuidString)")!
        let settings = BrowserSettings(defaults: defaults)
        settings.assistantBackend = "grok"
        settings.assistantGrokModel = "grok-4.7"
        settings.assistantGrokEffort = "low"
        settings.assistantSessionID = "sess"
        let session = AssistantSession(settings: settings)
        session.transcript.appendUser("What is this?", turn: "1", model: "grok-4.7", effort: "low")
        session.transcript.apply(.text(id: "1", delta: "A page."))
        session.transcript.apply(.done(id: "1", sessionID: "sess"))
        session.transcript.sessionID = "sess"
        XCTAssertEqual(session.transcript.turns()[0].launchLabel, "4.7 · Low")

        session.newChat()
        XCTAssertTrue(session.transcript.items.isEmpty)
        XCTAssertEqual(settings.assistantSessionID, "")
        XCTAssertEqual(settings.assistantChats.count, 1)
        XCTAssertEqual(settings.assistantChats[0].title, "What is this?")

        session.openChat(settings.assistantChats[0].id)
        XCTAssertEqual(session.transcript.turns().first?.responseText, "A page.")
        XCTAssertEqual(settings.assistantSessionID, "sess")
        XCTAssertEqual(settings.assistantGrokModel, "grok-4.7")

        let same = session.prepareRerun(
            turnID: session.transcript.turns()[0].id, model: "grok-4.7", effort: "low")
        XCTAssertEqual(same?.text, "What is this?")
        XCTAssertEqual(settings.assistantSessionID, "sess")

        let other = session.prepareRerun(
            turnID: session.transcript.turns()[0].id, model: "grok-4.6", effort: "max")
        XCTAssertEqual(other?.text, "What is this?")
        XCTAssertEqual(other?.verbatim, false)
        XCTAssertEqual(settings.assistantGrokModel, "grok-4.6")
        XCTAssertEqual(settings.assistantGrokEffort, "max")
        XCTAssertEqual(settings.assistantSessionID, "")
        XCTAssertFalse(session.transcript.items.isEmpty)

        let again = BrowserSettings(defaults: defaults)
        XCTAssertEqual(again.assistantChats.first?.title, "What is this?")
    }

    func testActionsFoldOntoTheTurnAndTheReplyJoins() {
        var transcript = PanelTranscript()
        transcript.appendUser("toothpaste", turn: "1")
        transcript.apply(.text(id: "1", delta: "I'll open Amazon."))
        transcript.apply(.tool(id: "1", name: "Open", detail: "https://www.amazon.com/s?k=toothpaste", state: "done"))
        transcript.apply(.tool(id: "1", name: "Read page", detail: "", state: "done"))
        transcript.apply(.text(id: "1", delta: "Results are up."))
        let turn = transcript.turns()[0]
        XCTAssertEqual(turn.tools.map(\.line), [
            "Open https://www.amazon.com/s?k=toothpaste",
            "Read page",
        ])
        XCTAssertTrue(turn.hasActions)
        XCTAssertEqual(turn.responseText, "I'll open Amazon.\n\nResults are up.")
        XCTAssertNotNil(turn.started)
        XCTAssertNil(turn.ended)

        transcript.apply(.done(id: "1", sessionID: "sess"))
        let finished = transcript.turns()[0]
        XCTAssertNotNil(finished.ended)
        XCTAssertEqual(
            PanelWorkLabel.phrase(started: finished.started, ended: finished.ended, now: Date(), working: false)
                .hasPrefix("Worked for "),
            true
        )
    }

    func testAReplyWithoutActionsHasNoWorkRow() {
        var transcript = PanelTranscript()
        transcript.appendUser("hi", turn: "1")
        transcript.apply(.text(id: "1", delta: "Hello"))
        XCTAssertFalse(transcript.turns()[0].hasActions)
        XCTAssertEqual(transcript.turns()[0].responseText, "Hello")
    }

    func testWorkLabel() {
        let start = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(
            PanelWorkLabel.phrase(started: start, ended: Date(timeIntervalSince1970: 11.4), now: Date(), working: false),
            "Worked for 11s"
        )
        XCTAssertEqual(
            PanelWorkLabel.phrase(started: start, ended: nil, now: Date(timeIntervalSince1970: 0.2), working: true),
            "Working…"
        )
        XCTAssertEqual(
            PanelWorkLabel.phrase(started: start, ended: nil, now: Date(timeIntervalSince1970: 3.2), working: true),
            "Working for 3s"
        )
        XCTAssertEqual(PanelWorkLabel.clock(90), "1m 30s")
        XCTAssertEqual(PanelWorkLabel.clock(120), "2m")
        XCTAssertEqual(
            PanelWorkLabel.phrase(started: start, ended: start.addingTimeInterval(0.2), now: Date(), working: false),
            "Worked for 1s"
        )
    }

    func testBridgeEventParsesTheContract() {
        let text = PanelBridgeEvent.parse(["type": "text", "id": "t", "delta": "Hi"])
        XCTAssertEqual(text, .text(id: "t", delta: "Hi"))
        let thought = PanelBridgeEvent.parse(["type": "thought", "id": "t", "delta": "Looking"])
        XCTAssertEqual(thought, .thought(id: "t", delta: "Looking"))
        let done = PanelBridgeEvent.parse(["type": "done", "id": "t", "session": "sess"])
        XCTAssertEqual(done, .done(id: "t", sessionID: "sess"))
    }

    func testThoughtsStayOutOfTheCopiedReply() {
        var transcript = PanelTranscript()
        transcript.appendUser("hi", turn: "1")
        transcript.apply(.thought(id: "1", delta: "Looking at "))
        transcript.apply(.thought(id: "1", delta: "the tab"))
        transcript.apply(.text(id: "1", delta: "Hello"))
        let turn = transcript.turns()[0]
        XCTAssertEqual(turn.thoughtText, "Looking at the tab")
        XCTAssertTrue(turn.hasThoughts)
        XCTAssertEqual(turn.responseText, "Hello")
        XCTAssertTrue(transcript.text.contains("Looking at the tab"))
    }

    func testRichTextKeepsBoldBulletsAndCode() {
        let blocks = PanelMarkdown.blocks(from: """
        - Take a screenshot when you want to see the page.
        - Watch a page load and check that a flow works.

        **Outside the page**

        1. Answer the question.
        # Title
        ```
        let n = 1
        ```
        """)
        XCTAssertEqual(blocks, [
            .bullet("Take a screenshot when you want to see the page."),
            .bullet("Watch a page load and check that a flow works."),
            .paragraph("**Outside the page**"),
            .numbered(1, "Answer the question."),
            .heading(1, "Title"),
            .code("let n = 1"),
        ])
        let bold = PanelMarkdown.inline("See **Outside** the `page`", size: 14.5)
        XCTAssertEqual(String(bold.characters), "See Outside the page")
        var sawBold = false
        var sawCode = false
        for run in bold.runs {
            let piece = String(bold[run.range].characters)
            if piece == "Outside" {
                sawBold = run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
            }
            if piece == "page" {
                sawCode = run.inlinePresentationIntent?.contains(.code) == true
            }
        }
        XCTAssertTrue(sawBold)
        XCTAssertTrue(sawCode)
        XCTAssertFalse(String(PanelMarkdown.inline("A *word* here", size: 14).characters).contains("*"))
    }

    func testSelectableTextDropsMarksAndKeepsLiteralUserText() {
        let rich = PanelMarkdown.rendered(block: .paragraph("See **Outside** the `page`"), size: 14.5, color: .labelColor)
        XCTAssertEqual(rich.string, "See Outside the page")
        let bullet = PanelMarkdown.rendered(block: .bullet("Take a screenshot"), size: 14.5, color: .labelColor)
        XCTAssertEqual(bullet.string, "•\tTake a screenshot")
        let literal = PanelMarkdown.rendered("keep **stars**", size: 14.5, color: .labelColor, markdown: false)
        XCTAssertEqual(literal.string, "keep **stars**")
    }

    func testDoneClosesOnlyItsOwnTurn() {
        var transcript = PanelTranscript()
        transcript.appendUser("one", turn: "1")
        transcript.appendUser("two", turn: "2")
        transcript.apply(.text(id: "1", delta: "a"))
        transcript.apply(.text(id: "2", delta: "b"))
        transcript.apply(.done(id: "1", sessionID: ""))
        XCTAssertFalse(transcript.items.first { $0.turnID == "1" && $0.role == .assistant }?.open ?? true)
        XCTAssertTrue(transcript.items.first { $0.turnID == "2" && $0.role == .assistant }?.open ?? false)
    }

    func testGrokModelsFromTheBridge() {
        let choices = GrokLaunch.choices(fromIDs: ["grok-4.7", "grok-5", "evil; rm", "grok-5"])
        XCTAssertEqual(choices.map(\.id), ["grok-4.7", "grok-5"])
        XCTAssertEqual(choices.first?.label, "4.7")
        XCTAssertFalse(GrokLaunch.isWellFormed("evil; rm"))
    }
}
