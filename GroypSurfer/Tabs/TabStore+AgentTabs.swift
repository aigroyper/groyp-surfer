import AppKit

/// The tabs one assistant column turn opened, and which of them outlive it.
struct AgentTurnTabs {
    /// The tab the person was on when they asked. They come back to it when the turn's tabs close.
    var originID: UUID?
    /// What they asked, to tell "go to …" (keep the page) from research (close the pages).
    var prompt: String
    /// Tabs the turn opened, oldest first.
    var opened: [UUID] = []
    /// Tabs where the assistant left typed text or a choice in a form, and the page it was on.
    /// A tab that has since moved on (the form was sent, Enter ran a search) has nothing to lose.
    var edited: [UUID: URL?] = [:]
}

/// How the assistant shares the window with the person during a column turn.
///
/// - It works in its own tab (`agentTabID`). Tools without a tab act there, not on whatever
///   the person has selected, so they can switch tabs and keep reading while it works.
/// - While they watch its tab, new tabs and navigation follow along on screen as before. Once
///   they switch away, it opens and switches tabs in the background and never pulls them back.
/// - A tab it works in off screen stays in the window behind the page (`agentStageID`), so
///   WebKit keeps painting it, running its timers, and taking screenshots of it.
/// - When the turn ends, the research tabs it opened close, unless the page was the point
///   ("go to …") or holds text it typed. A notice offers to reopen them. The model is not asked
///   to choose: given a keep flag, Grok set it on every research tab.
extension TabStore {
    func tab(withID id: UUID?) -> BrowserTab? {
        guard let id else { return nil }
        return tabs.first { $0.id == id }
    }

    /// The assistant's working tab during a turn. Nil outside a turn.
    var agentTab: BrowserTab? { agentTurn == nil ? nil : tab(withID: agentTabID) }

    /// Every task's off-screen working tab, kept in the window behind the page.
    var agentBackstageTabs: [BrowserTab] {
        var seen = Set<UUID>()
        return allTasks.compactMap { task in AgentScope.$session.withValue(task) { agentBackstageTab } }
            .filter { seen.insert($0.id).inserted }
    }

    /// The tab to keep in the window behind the page: the assistant's latest tab, while it is off screen.
    var agentBackstageTab: BrowserTab? {
        guard agentTurn != nil, let tab = tab(withID: agentStageID) ?? agentTab, !isShowing(tab),
              !tab.isStartPage, tab.internalPage == nil, !tab.coveringWithStartPage else { return nil }
        return tab
    }

    /// The person is looking at the assistant's tab, so its tab changes show on screen. Outside a
    /// turn (terminal clients) the assistant drives the selected tab, as it always did.
    var personFollowsAgent: Bool {
        guard agentTurn != nil, let id = agentTabID, tabs.contains(where: { $0.id == id }) else { return true }
        return selectedID == id
    }

    /// The page edge glows while the assistant reads or drives a page the person can see.
    var agentGlowVisible: Bool {
        guard agentAttention else { return false }
        guard agentTurn != nil, let tab = tab(withID: agentStageID) ?? agentTab else { return true }
        return isShowing(tab)
    }

    /// The assistant is working in this tab right now (marks it in the strip).
    func isAgentWorking(in tab: BrowserTab) -> Bool {
        allTasks.contains { $0.agentTurnTabs != nil && $0.busy && tab.id == ($0.agentStageID ?? $0.agentTabID) }
    }

    // MARK: Turn lifecycle

    func startAgentTurn() {
        agentTurn = AgentTurnTabs(originID: selectedID, prompt: agentSession.turnPrompt)
        agentStageID = nil
        agentTabID = startingTabForTask()
    }

    /// Closes the research tabs the turn opened. Kept: tabs holding typed text, and, for a
    /// "go to …" request, the page the assistant finished on.
    func finishAgentTurn() {
        guard let turn = agentTurn else { return }
        let finalID = agentTabID
        agentTurn = nil
        agentTabID = nil
        agentStageID = nil
        // Pop-ups the assistant left unanswered go to the person.
        handOverAgentDialogs()

        let navigational = Self.isNavigationRequest(turn.prompt)
        var keep = Set<UUID>()
        for (id, page) in turn.edited where tab(withID: id)?.displayURL == page { keep.insert(id) }
        if navigational, let finalID, turn.opened.contains(finalID) { keep.insert(finalID) }
        // A tab the assistant set a watch on stays open, or the watch would end with the turn.
        for id in turn.opened where TabWatches.shared.isWatching(id) { keep.insert(id) }
        var closing = tabs.filter { turn.opened.contains($0.id) && !keep.contains($0.id) && !$0.isPinned }
        // Never close every tab in the window (that would close the window).
        if closing.count >= tabs.count, let spare = closing.first(where: { $0.id == finalID }) ?? closing.last {
            closing.removeAll { $0.id == spare.id }
        }
        guard !closing.isEmpty else { return }

        // Someone watching a page that is about to close goes back to where they asked from,
        // or to the page they asked to see.
        if let selected = selectedTab, closing.contains(where: { $0.id == selected.id }) {
            let candidates = [navigational ? finalID : nil, turn.originID] + turn.opened.reversed().map(Optional.some)
            if let landing = candidates.lazy.compactMap({ self.tab(withID: $0) })
                .first(where: { landing in !closing.contains { $0.id == landing.id } }) {
                agentSelect(landing)
            }
        }
        let before = closedTabs.count
        for tab in closing { agentClose(tab) }
        let reopen = Array(closedTabs.suffix(max(0, closedTabs.count - before)))
        let count = closing.count
        post(Notice(text: count == 1 ? "Closed the tab the assistant opened" : "Closed \(count) tabs the assistant opened",
                    symbol: .sparkles, kind: .info, actionTitle: reopen.isEmpty ? nil : "Reopen",
                    action: reopen.isEmpty ? nil : { [weak self] in
                        for closed in reopen { self?.reopenClosedTab(closed) }
                    }))
    }

    /// "go to", "open", "show me": the person wants the page itself, not an answer about it.
    nonisolated static func isNavigationRequest(_ prompt: String) -> Bool {
        var text = prompt.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        for lead in ["hey ", "please ", "pls ", "can you ", "could you ", "would you ", "will you ", "now ", "then ", "and "] {
            while text.hasPrefix(lead) { text = String(text.dropFirst(lead.count)) }
        }
        let starts = ["go to ", "goto ", "go on ", "open ", "navigate ", "take me ", "bring me ", "show me ", "pull up ",
                      "bring up ", "load ", "visit ", "launch ", "play ", "watch ", "listen to ", "put on ", "head to ",
                      "switch to ", "get me to ", "find me the page", "find the page", "log in", "sign in", "start a ",
                      "compose ", "draft ", "write an email", "book ", "add to cart", "add it to my cart", "check out"]
        if starts.contains(where: { text.hasPrefix($0) }) { return true }
        let anywhere = ["leave it open", "leave the tab open", "keep it open", "keep the tab", "keep that tab",
                        "in a new tab", "open it", "open that", "open the page", "take me there", "let me see the page"]
        return anywhere.contains { text.contains($0) }
    }

    // MARK: What the assistant does to tabs

    /// Records a tab the assistant opened in this turn and makes it the working tab.
    func noteAgentOpened(_ tab: BrowserTab) {
        guard agentTurn != nil else { return }
        agentTurn?.opened.append(tab.id)
        agentTabID = tab.id
        agentStageID = tab.id
    }

    /// The assistant switched its work to `tab` (select_tab, navigate). Shown only while the person follows along.
    func agentFocus(_ tab: BrowserTab) {
        let follow = personFollowsAgent
        if agentTurn != nil {
            agentTabID = tab.id
            agentStageID = tab.id
        }
        if follow { agentSelect(tab) }
    }

    /// A read or action on `tab`: keep it running in the window if it is off screen.
    func noteAgentTouched(_ tab: BrowserTab) {
        guard agentTurn != nil, agentStageID != tab.id else { return }
        agentStageID = tab.id
    }

    /// Text typed or an option chosen and not yet submitted: the tab stays when the turn ends.
    func noteAgentEdited(_ tab: BrowserTab) {
        guard agentTurn?.opened.contains(tab.id) == true else { return }
        agentTurn?.edited[tab.id] = tab.displayURL
    }

    func agentSelect(_ tab: BrowserTab) { select(tab) }

    func agentClose(_ tab: BrowserTab) {
        let wasWorking = tab.id == agentTabID
        closeTab(tab)
        agentTurn?.opened.removeAll { $0 == tab.id }
        if agentStageID == tab.id { agentStageID = nil }
        // Its next tool without a tab acts where the person asked from, never on whatever they are reading now.
        if wasWorking, agentTurn != nil {
            let origin = self.tab(withID: agentTurn?.originID)
            agentTabID = origin?.internalPage == .assistant ? nil : (origin?.id ?? selectedID)
        }
    }
}
