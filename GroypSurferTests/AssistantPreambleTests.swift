import XCTest
@testable import GroypSurfer

final class AssistantPreambleTests: XCTestCase {
    private let page = AssistantPreamble.Context(
        tabTitle: "Shop",
        tabURL: "https://shop.example/item",
        startPage: false
    )

    func testDefaultNamesTheBrowserTheToolsAndTheSharedTab() {
        let text = AssistantPreamble.defaultText
        XCTAssertTrue(text.contains("Groyp Surfer"))
        XCTAssertTrue(text.contains("read_page"))
        XCTAssertTrue(text.contains("{{tab_title}}"))
        XCTAssertTrue(text.contains("{{tab_url}}"))
        XCTAssertTrue(text.contains("{{start_page}}"))
        XCTAssertTrue(text.contains("{{details}}"))
        XCTAssertFalse(text.contains("grok"), "the note is the same for every model")
    }

    func testCloudModelsGetTheDetailsAndLocalModelsTheCore() {
        var cloud = page
        cloud.details = AssistantPreamble.details
        let full = AssistantPreamble.fill(AssistantPreamble.defaultText, cloud)
        let core = AssistantPreamble.fill(AssistantPreamble.defaultText, page)
        XCTAssertTrue(full.contains("More guidance:"))
        XCTAssertFalse(core.contains("More guidance:"))
        XCTAssertFalse(core.contains("{{details}}"))
        // The core stays small enough for a 4k-context local model next to the tools and a page view.
        XCTAssertLessThan(core.count, 3_600, "core is \(core.count) characters")
    }

    func testFirstTurnFillsTheSharedTabAndStaysAheadOfTheMessage() {
        let text = AssistantPreamble.outbound(
            template: AssistantPreamble.defaultText,
            message: "Summarize this tab",
            first: true,
            context: page
        )
        XCTAssertTrue(text.hasPrefix("You are the assistant inside Groyp Surfer"))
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
        let defaults = UserDefaults(suiteName: "groyp.tests.preamble.hidden.\(UUID().uuidString)")!
        let settings = BrowserSettings(defaults: defaults)
        settings.assistantBackend = "grok"
        let session = AssistantSession(settings: settings)
        session.beginTurn(display: "Summarize this tab", outbound: "SECRET ABOUT GROYP\n\nSummarize this tab")
        XCTAssertEqual(session.transcript.items.first?.text, "Summarize this tab")
        XCTAssertFalse(session.transcript.text.contains("SECRET"))
    }

    @MainActor
    func testAnUnsetNoteUsesTheDefaultAndAnEditPersists() {
        let name = "groyp.tests.preamble.store.\(UUID().uuidString)"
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
        let name = "groyp.tests.preamble.upgrade.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.set(AssistantPreamble.previousDefaults[0], forKey: "settings.assistant.preamble")
        let upgraded = BrowserSettings(defaults: defaults).assistantPreamble
        XCTAssertEqual(upgraded, AssistantPreamble.defaultText)

        defaults.set(AssistantPreamble.previousDefaults[0] + "\nCall me Mike.", forKey: "settings.assistant.preamble")
        let kept = BrowserSettings(defaults: defaults).assistantPreamble
        XCTAssertTrue(kept.hasSuffix("Call me Mike."))
    }

    /// Builds from before the rename saved the note with "Parallax" in it. Unedited, it becomes today's default.
    @MainActor
    func testANoteSavedBeforeTheRenameIsUpgraded() {
        let name = "groyp.tests.preamble.rename.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let oldCurrent = AssistantPreamble.defaultText.replacingOccurrences(of: "Groyp Surfer", with: "Parallax")
        XCTAssertNotEqual(oldCurrent, AssistantPreamble.defaultText)
        defaults.set(oldCurrent, forKey: "settings.assistant.preamble")
        XCTAssertEqual(BrowserSettings(defaults: defaults).assistantPreamble, AssistantPreamble.defaultText)

        let oldPrevious = AssistantPreamble.previousDefaults[0].replacingOccurrences(of: "Groyp Surfer", with: "Parallax")
        defaults.set(oldPrevious, forKey: "settings.assistant.preamble")
        XCTAssertEqual(BrowserSettings(defaults: defaults).assistantPreamble, AssistantPreamble.defaultText)

        defaults.set(oldCurrent + "\nCall me Mike.", forKey: "settings.assistant.preamble")
        XCTAssertTrue(BrowserSettings(defaults: defaults).assistantPreamble.hasSuffix("Call me Mike."), "an edited note is kept")
        XCTAssertFalse(AssistantPreamble.defaultText.contains("Parallax"))
    }

    func testTheDefaultTellsTheModelHowToSearch() {
        let text = AssistantPreamble.defaultText
        XCTAssertTrue(text.contains("https://www.google.com/search?q="))
        XCTAssertTrue(text.contains("never make up a domain"))
        XCTAssertFalse(AssistantPreamble.previousDefaults.contains(text))
    }
}
