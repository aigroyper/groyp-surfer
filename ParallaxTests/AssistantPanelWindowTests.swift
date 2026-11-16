import XCTest
import WebKit
@testable import Parallax

/// The assistant column, its composer, and its CLI session belong to one window.
/// Saved recent chats belong to the profile, so any of its windows can reopen them.
@MainActor
final class AssistantPanelWindowTests: XCTestCase {
    private func app(shared: UserDefaults? = nil) -> AppModel {
        let defaults = shared ?? UserDefaults(suiteName: "parallax.tests.panel-window.\(UUID().uuidString)")!
        return AppModel(settings: BrowserSettings(defaults: defaults),
                        personalHistory: HistoryStore(), workHistory: HistoryStore(),
                        personalSites: SiteSettingsStore(), workSites: SiteSettingsStore(),
                        document: nil, restore: false, persistsWindows: false)
    }

    func testOpeningThePanelInOneWindowLeavesTheOtherClosed() {
        let app = app()
        let a = app.claim(requested: .personal)
        let b = app.claim(requested: .personal)
        XCTAssertTrue(a.settings === b.settings, "windows of one profile share settings")
        XCTAssertFalse(a.assistant === b.assistant)

        a.toggleAssistantPanel()
        XCTAssertTrue(a.assistantPanelOpen)
        XCTAssertFalse(b.assistantPanelOpen)

        b.openAssistantPanel()
        a.setAssistantPanelOpen(false)
        XCTAssertFalse(a.assistantPanelOpen)
        XCTAssertTrue(b.assistantPanelOpen)
    }

    func testClosingThePanelEndsOnlyThatWindowsChat() {
        let app = app()
        let a = app.claim(requested: .personal)
        let b = app.claim(requested: .personal)
        a.openAssistantPanel()
        b.openAssistantPanel()
        a.assistant.sessionID = "a-session"
        a.assistant.transcript.appendUser("from a", turn: "1")
        b.assistant.sessionID = "b-session"
        b.assistant.transcript.appendUser("from b", turn: "1")
        b.assistant.draft = "b draft"

        a.setAssistantPanelOpen(false)
        XCTAssertEqual(a.assistant.sessionID, "")
        XCTAssertTrue(a.assistant.transcript.items.isEmpty)
        XCTAssertEqual(b.assistant.sessionID, "b-session", "the other window keeps its conversation")
        XCTAssertEqual(b.assistant.transcript.items.count, 1)
        XCTAssertEqual(b.assistant.draft, "b draft")
    }

    func testEachWindowHasItsOwnComposerAndSession() {
        let app = app()
        let a = app.claim(requested: .personal)
        let b = app.claim(requested: .personal)
        a.assistant.draft = "typed in a"
        a.assistant.sessionID = "sess"
        XCTAssertEqual(b.assistant.draft, "")
        XCTAssertEqual(b.assistant.sessionID, "", "a second window starts its own conversation")
    }

    func testPrivateWindowHasItsOwnPanelAndSession() {
        let app = app()
        let personal = app.claim(requested: .personal)
        app.windowDidBecomeKey(personal)
        personal.openAssistantPanel()
        personal.assistant.sessionID = "personal-session"
        app.openWindow(profile: .private)
        let priv = app.stores.last!
        XCTAssertEqual(priv.profile, .private)
        XCTAssertTrue(priv.settings === personal.settings, "private borrows the profile's settings")
        XCTAssertFalse(priv.assistantPanelOpen)
        XCTAssertEqual(priv.assistant.sessionID, "", "a private window never joins the profile's conversation")

        priv.openAssistantPanel()
        personal.setAssistantPanelOpen(false)
        XCTAssertTrue(priv.assistantPanelOpen)
        XCTAssertFalse(personal.settings.assistantPanelOpenAtLaunch)
        priv.setAssistantPanelOpen(false)
        priv.openAssistantPanel()
        XCTAssertFalse(personal.settings.assistantPanelOpenAtLaunch, "a private window does not set the launch state")
    }

    func testOnlyTheFirstWindowOfALaunchReopensThePanel() {
        let shared = UserDefaults(suiteName: "parallax.tests.panel-launch.\(UUID().uuidString)")!
        let first = app(shared: shared)
        let window = first.claim(requested: .personal)
        XCTAssertFalse(window.assistantPanelOpen)
        window.openAssistantPanel()
        XCTAssertTrue(window.settings.assistantPanelOpenAtLaunch)

        let next = app(shared: shared)
        let reopened = next.claim(requested: .personal)
        let second = next.claim(requested: .personal)
        XCTAssertTrue(reopened.assistantPanelOpen, "the first window comes back as it was left")
        XCTAssertFalse(second.assistantPanelOpen, "later windows start closed")
    }

    func testRecentChatsAreSharedByTheProfilesWindows() {
        let app = app()
        let a = app.claim(requested: .personal)
        let b = app.claim(requested: .personal)
        a.settings.assistantBackend = "grok"
        a.openAssistantPanel()
        a.assistant.transcript.appendUser("What is this?", turn: "1")
        a.assistant.transcript.apply(.text(id: "1", delta: "A page."))
        a.assistant.transcript.apply(.done(id: "1", sessionID: "sess"))
        a.assistant.transcript.sessionID = "sess"
        a.assistant.sessionID = "sess"
        a.setAssistantPanelOpen(false)

        XCTAssertEqual(b.settings.assistantChats.first?.title, "What is this?")
        b.assistant.openChat(b.settings.assistantChats[0].id)
        XCTAssertEqual(b.assistant.sessionID, "sess")
        XCTAssertEqual(a.assistant.sessionID, "", "reopening in b does not touch a")
    }
}
