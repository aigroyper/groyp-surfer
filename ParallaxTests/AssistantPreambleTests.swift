import XCTest
@testable import Parallax

final class AssistantPreambleTests: XCTestCase {
    private let page = AssistantPreamble.Context(
        tabTitle: "Shop",
        tabURL: "https://shop.example/item",
        startPage: false
    )

    func testDefaultNamesTheBrowserTheToolsAndTheSharedTab() {
        let text = AssistantPreamble.defaultText
        XCTAssertTrue(text.contains("Parallax"))
        XCTAssertTrue(text.contains("read_page"))
        XCTAssertTrue(text.contains("{{tab_title}}"))
        XCTAssertTrue(text.contains("{{tab_url}}"))
        XCTAssertTrue(text.contains("{{start_page}}"))
        XCTAssertTrue(text.contains("target grok"))
    }

    func testFirstTurnFillsTheSharedTabAndStaysAheadOfTheMessage() {
        let text = AssistantPreamble.outbound(
            template: AssistantPreamble.defaultText,
            message: "Summarize this tab",
            first: true,
            context: page
        )
        XCTAssertTrue(text.hasPrefix("You are the assistant built into Parallax"))
        XCTAssertTrue(text.contains("Title: Shop"))
        XCTAssertTrue(text.contains("URL: https://shop.example/item"))
        XCTAssertTrue(text.contains("Start page: no"))
        XCTAssertTrue(text.hasSuffix("Summarize this tab"))
        XCTAssertFalse(text.contains("{{tab_title}}"))
    }

    func testLaterTurnsAndABlankNoteSendTheMessageAlone() {
        let later = AssistantPreamble.outbound(
            template: "SECRET",
            message: "Summarize this tab",
            first: false,
            context: page
        )
        XCTAssertEqual(later, "Summarize this tab")

        let blank = AssistantPreamble.outbound(
            template: "  \n",
            message: "Summarize this tab",
            first: true,
            context: page
        )
        XCTAssertEqual(blank, "Summarize this tab")
    }

    func testAStartPageFillsEmptyFields() {
        let text = AssistantPreamble.fill("{{tab_title}} {{tab_url}} {{start_page}}", AssistantPreamble.Context(
            tabTitle: "  ",
            tabURL: "",
            startPage: true
        ))
        XCTAssertEqual(text, "New Tab (none) yes")
    }

    func testACustomNoteIsWhatGetsSent() {
        let text = AssistantPreamble.outbound(
            template: "Call me Mike. Keep answers short.\nTitle: {{tab_title}}",
            message: "hi",
            first: true,
            context: page
        )
        XCTAssertEqual(text, "Call me Mike. Keep answers short.\nTitle: Shop\n\nhi")
    }

    @MainActor
    func testTheColumnShowsTheTypedWordsAndNotTheNote() {
        let defaults = UserDefaults(suiteName: "parallax.tests.preamble.hidden.\(UUID().uuidString)")!
        let settings = BrowserSettings(defaults: defaults)
        settings.assistantBackend = "grok"
        let session = AssistantSession(settings: settings)
        session.beginTurn(display: "Summarize this tab", outbound: "SECRET ABOUT PARALLAX\n\nSummarize this tab")
        XCTAssertEqual(session.transcript.items.first?.text, "Summarize this tab")
        XCTAssertFalse(session.transcript.text.contains("SECRET"))
    }

    @MainActor
    func testAnUnsetNoteUsesTheDefaultAndAnEditPersists() {
        let name = "parallax.tests.preamble.store.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        let settings = BrowserSettings(defaults: defaults)
        XCTAssertEqual(settings.assistantPreamble, AssistantPreamble.defaultText)
        XCTAssertNil(defaults.object(forKey: "settings.assistant.preamble"))

        settings.assistantPreamble = "Call me Mike."
        let reloaded = BrowserSettings(defaults: defaults)
        XCTAssertEqual(reloaded.assistantPreamble, "Call me Mike.")

        reloaded.assistantPreamble = ""
        let cleared = BrowserSettings(defaults: defaults)
        XCTAssertEqual(cleared.assistantPreamble, "")
    }

    @MainActor
    func testAnUneditedOldDefaultIsUpgradedAndAnEditedNoteIsKept() {
        let name = "parallax.tests.preamble.upgrade.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.set(AssistantPreamble.previousDefaults[0], forKey: "settings.assistant.preamble")
        let upgraded = BrowserSettings(defaults: defaults).assistantPreamble
        XCTAssertEqual(upgraded, AssistantPreamble.defaultText)

        defaults.set(AssistantPreamble.previousDefaults[0] + "\nCall me Mike.", forKey: "settings.assistant.preamble")
        let kept = BrowserSettings(defaults: defaults).assistantPreamble
        XCTAssertTrue(kept.hasSuffix("Call me Mike."))
    }

    func testTheDefaultTellsTheModelHowToSearch() {
        let text = AssistantPreamble.defaultText
        XCTAssertTrue(text.contains("https://www.google.com/search?q="))
        XCTAssertTrue(text.contains("Never make up a domain"))
        XCTAssertFalse(AssistantPreamble.previousDefaults.contains(text))
    }
}
