import XCTest
import WebKit
@testable import Parallax

/// The assistant's own tabs during a column turn: it works in the background once the person
/// looks elsewhere, and the research tabs it opened close when the turn ends.
/// Tabs here are pending (never loaded), so nothing touches the network.
@MainActor
final class AgentTabsTests: XCTestCase {
    private func makeStore() -> (TabStore, BrowserTab) {
        let store = TabStore(session: nil, prompter: ScriptedPrompter(), restore: false)
        let origin = BrowserTab(pendingURL: URL(string: "https://origin.example/")!, title: "Origin", host: store)
        store.adopt(origin, at: 1, select: true)
        // Drop the start page the store began with, so the origin is the person's only tab.
        if let start = store.tabs.first(where: { $0.id != origin.id }) { store.closeTab(start) }
        return (store, origin)
    }

    /// A page the assistant opened, the way new_tab does, without loading it.
    private func agentOpens(_ host: String, in store: TabStore) -> BrowserTab {
        let follow = store.personFollowsAgent
        let tab = BrowserTab(pendingURL: URL(string: "https://\(host)/")!, title: host, host: store)
        store.adopt(tab, at: store.tabs.count, select: false)
        store.noteAgentOpened(tab)
        if follow { store.agentSelect(tab) }
        return tab
    }

    private func begin(_ store: TabStore, _ prompt: String) { store.assistant.setActiveTurnForTesting("turn", prompt: prompt) }
    private func end(_ store: TabStore) { store.assistant.setActiveTurnForTesting(nil) }

    // MARK: Cleanup

    func testResearchTabsCloseWhenTheTurnEndsAndCanBeReopened() {
        let (store, origin) = makeStore()
        begin(store, "compare comet with parallax")
        let pages = ["comet.example", "parallax.example", "review.example"].map { agentOpens($0, in: store) }
        XCTAssertEqual(store.tabs.count, 4)
        XCTAssertEqual(store.selectedID, pages.last?.id, "the person was watching, so the tabs showed")

        end(store)
        XCTAssertEqual(store.tabs.map(\.id), [origin.id])
        XCTAssertEqual(store.selectedID, origin.id, "back where they asked from")
        XCTAssertEqual(store.notice?.text, "Closed 3 tabs the assistant opened")
        XCTAssertEqual(store.notice?.actionTitle, "Reopen")

        store.notice?.action?()
        XCTAssertEqual(store.tabs.count, 4)
        XCTAssertEqual(Set(store.tabs.compactMap { $0.displayURL?.host() }),
                       ["origin.example", "comet.example", "parallax.example", "review.example"])
    }

    func testAGoToRequestKeepsThePageItFinishedOn() {
        let (store, _) = makeStore()
        begin(store, "Please go to the Lucide icon site")
        let search = agentOpens("search.example", in: store)
        let site = agentOpens("lucide.example", in: store)
        end(store)
        XCTAssertNil(store.tab(withID: search.id), "the search it passed through closes")
        XCTAssertNotNil(store.tab(withID: site.id))
        XCTAssertEqual(store.selectedID, site.id)
    }

    func testUnsentTextSurvivesTheTurn() {
        let (store, _) = makeStore()
        begin(store, "research flights and start a draft email")
        let draft = agentOpens("mail.example", in: store)
        store.noteAgentEdited(draft)
        let typedThenSearched = agentOpens("search.example", in: store)
        store.noteAgentEdited(typedThenSearched)
        // The typed text was a search that ran: the tab has moved on from the page it was typed on.
        store.agentTurn?.edited[typedThenSearched.id] = URL(string: "https://search.example/form")!
        let research = agentOpens("flights.example", in: store)
        end(store)
        XCTAssertNotNil(store.tab(withID: draft.id), "closing it would lose the typed text")
        XCTAssertNil(store.tab(withID: research.id))
        XCTAssertNil(store.tab(withID: typedThenSearched.id), "the typed search ran, so nothing is left to lose")
    }

    func testTabsThePersonOpenedThemselvesStay() {
        let (store, _) = makeStore()
        begin(store, "summarize these reviews")
        _ = agentOpens("review.example", in: store)
        let mine = store.newTab(select: false, focusAddressBar: false)
        end(store)
        XCTAssertNotNil(store.tab(withID: mine.id))
    }

    func testNoCleanupOutsideATurn() {
        let (store, _) = makeStore()
        _ = agentOpens("terminal.example", in: store)
        XCTAssertEqual(store.tabs.count, 2)
        XCTAssertNil(store.notice)
    }

    // MARK: Working in the background

    func testOnceThePersonLooksElsewhereTheAssistantNeverSwitchesThem() async {
        let (store, origin) = makeStore()
        begin(store, "compare two laptops")
        let first = agentOpens("laptop-a.example", in: store)
        XCTAssertEqual(store.selectedID, first.id)

        store.select(origin) // the person goes back to their own tab
        XCTAssertFalse(store.personFollowsAgent)
        let second = agentOpens("laptop-b.example", in: store)
        XCTAssertEqual(store.selectedID, origin.id, "opened in the background")
        XCTAssertEqual(store.agentTabID, second.id)

        store.agentFocus(first)
        XCTAssertEqual(store.selectedID, origin.id, "select_tab moves the assistant, not the person")
        XCTAssertTrue(AgentActions.resolve([:], store: store, fallbackSelected: true) === first,
                      "tools without a tab act on the assistant's tab")
        XCTAssertTrue(store.agentBackstageTab === first, "kept in the window behind the page")

        store.select(first) // they come back to watch
        XCTAssertTrue(store.personFollowsAgent)
        XCTAssertNil(store.agentBackstageTab, "on screen now, so nothing to keep behind the page")
        end(store)
        XCTAssertNil(store.agentTabID)
    }

    func testTheAssistantsTabIsNotSleptWhileItWorks() {
        let (store, origin) = makeStore()
        begin(store, "watch the build page")
        let page = agentOpens("ci.example", in: store)
        store.select(origin)
        page.lastActiveAt = .distantPast
        XCTAssertFalse(store.mayAutoSleep(page))
        end(store)
    }

    func testOutsideATurnNewTabStillSwitches() async {
        let prompter = ScriptedPrompter()
        prompter.choice = 1
        let store = TabStore(session: nil, prompter: prompter, restore: false)
        let opened = await AgentActions.perform("new_tab", [:], store: store)
        XCTAssertEqual(opened["ok"] as? Bool, true)
        XCTAssertEqual(store.selectedIndex, 1)
    }

    func testNewTabInATurnOpensInTheBackgroundOnceThePersonLeft() async {
        let prompter = ScriptedPrompter()
        prompter.choice = 1
        let store = TabStore(session: nil, prompter: prompter, restore: false)
        let origin = store.tabs[0]
        let other = store.newTab(select: false, focusAddressBar: false)
        begin(store, "look something up")
        store.select(other)
        let opened = await AgentActions.perform("new_tab", [:], store: store)
        XCTAssertEqual(opened["ok"] as? Bool, true)
        XCTAssertEqual(store.selectedID, other.id)
        XCTAssertEqual(store.tabs.count, 3)
        XCTAssertNotEqual(store.agentTabID, origin.id)
        end(store)
        XCTAssertEqual(store.tabs.count, 2, "the research tab closed")
        XCTAssertEqual(store.selectedID, other.id, "and the person stayed where they were")
    }

    // MARK: Reading the request

    func testNavigationRequests() {
        for yes in ["go to youtube", "Open the Lucide site", "please take me to my inbox", "can you show me the trailer",
                    "play lofi beats", "hey pull up the docs", "find the cheapest one and leave it open"] {
            XCTAssertTrue(TabStore.isNavigationRequest(yes), yes)
        }
        for no in ["compare comet with parallax", "what's the weather tomorrow", "summarize this page",
                   "which laptop has the better battery", "is open source software safer?"] {
            XCTAssertFalse(TabStore.isNavigationRequest(no), no)
        }
    }

    func testBatchThatTypesWithoutSubmittingLeavesInput() {
        XCTAssertTrue(AgentActions.leavesFormInput(["actions": [["action": "type", "ref": "ref_1", "text": "x"]]]))
        XCTAssertTrue(AgentActions.leavesFormInput(["actions": [["action": "select", "ref": "ref_2", "value": "TX"]]]))
        XCTAssertFalse(AgentActions.leavesFormInput(["actions": [["action": "type", "ref": "ref_1", "text": "x", "submit": true]]]))
        XCTAssertFalse(AgentActions.leavesFormInput(["actions": [["action": "click", "ref": "ref_3"]]]))
    }
}
