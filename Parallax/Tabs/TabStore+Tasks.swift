import AppKit

/// Several assistant tasks at once in one window, as in Comet.
///
/// - The column shows one task (`assistant`). New thread while it is still replying moves it to
///   `backgroundTasks`, where it keeps running, and opens a fresh one. So does closing the column.
/// - Each task is its own `AssistantSession`: its own chat, bridge connection, turn, Computer mode,
///   task control and working tab. Its tool calls and turn changes run inside
///   `AgentScope.$session.withValue(task)`, so `agentTabID`, `agentTurn` and the permission checks
///   read that task's state, not the one on screen.
/// - A task starting on a tab another running task works in gets a background tab of its own,
///   so two tasks never drive one page.
/// - When a background task finishes, a notice offers to show it, and its row says Done until
///   it is opened. A background task that needs an answer (the injection card) says so too.
extension TabStore {
    /// Every task in this window: the one on screen first.
    var allTasks: [AssistantSession] { [assistant] + backgroundTasks }

    /// Background tasks still replying.
    var runningBackgroundTasks: Int { backgroundTasks.filter(\.busy).count }

    /// Hooks a task up to this window's tabs and tools.
    func wireTask(_ task: AssistantSession) {
        task.onTurnChange = { [weak self, weak task] ended, started in
            guard let self, let task else { return }
            AgentScope.$session.withValue(task) {
                if ended != nil { self.finishAgentTurn() }
                if started != nil { self.startAgentTurn() }
            }
            if ended != nil, started == nil { self.taskEnded(task) }
        }
        task.performTool = { [weak self, weak task] name, args in
            guard let self, let task else { return ["ok": false, "error": "Browser window is gone"] }
            return await AgentScope.$session.withValue(task) {
                await AgentActions.perform(name, args, store: self, caller: .panel)
            }
        }
    }

    /// The column's New thread: a reply still running keeps going in the background.
    func newAssistantThread() {
        guard assistant.busy else {
            assistant.newChat()
            return
        }
        let running = assistant
        let fresh = AssistantSession(settings: settings)
        fresh.mode = running.mode
        wireTask(fresh)
        backgroundTasks.append(running)
        assistant = fresh
        if assistantPanelOpen { fresh.setPanelWatch(true) }
    }

    /// Opens a saved thread. A reply still running moves to the background first instead of stopping.
    func openAssistantChat(_ id: String) {
        if assistant.busy { newAssistantThread() }
        assistant.openChat(id)
    }

    /// Puts a background task in the column. The one there goes to the background if it is still replying.
    func showTask(_ task: AssistantSession) {
        guard let index = backgroundTasks.firstIndex(where: { $0 === task }) else { return }
        backgroundTasks.remove(at: index)
        let current = assistant
        if current.busy || current.injectionAlert != nil {
            backgroundTasks.insert(current, at: min(index, backgroundTasks.count))
        } else {
            current.newChat()
            current.setPanelWatch(false)
        }
        task.finishedUnseen = false
        assistant = task
        openAssistantPanel()
        task.setPanelWatch(true)
    }

    /// Stops a background task (if it is running) and drops it from the list. Its chat stays in history.
    func dismissTask(_ task: AssistantSession) {
        guard backgroundTasks.contains(where: { $0 === task }) else { return }
        task.newChat()
        task.setPanelWatch(false)
        backgroundTasks.removeAll { $0 === task }
    }

    /// Stop on a background task's row: it ends the reply and stays in the list until dismissed.
    func stopTask(_ task: AssistantSession) {
        task.stop()
    }

    /// Ends every task in this window (Clear Browsing Data, closing the window).
    func endAllTasks() {
        for task in backgroundTasks {
            task.newChat()
            task.setPanelWatch(false)
            task.setSettingsWatch(false)
        }
        backgroundTasks = []
        assistant.newChat()
    }

    /// A task that isn't on screen asks the person something: say which one, and offer to show it.
    func flagBackgroundTask(_ task: AssistantSession, _ text: String) {
        guard task !== assistant else { return }
        post(Notice(text: "“\(Self.short(task.taskTitle))” \(text)", symbol: .sparkles, kind: .info,
                    actionTitle: "Show", action: { [weak self, weak task] in
                        guard let self, let task else { return }
                        self.showTask(task)
                    }))
    }

    /// The injection card for the task this call belongs to. A background task shows it once it is opened.
    func askAboutInjectionInTask(_ alert: InjectionAlert) async -> InjectionChoice {
        let task = agentSession
        if task !== assistant { flagBackgroundTask(task, "paused: a page tries to instruct the assistant") }
        return await task.askAboutInjection(alert)
    }

    /// A background task's reply ended.
    private func taskEnded(_ task: AssistantSession) {
        guard task !== assistant, backgroundTasks.contains(where: { $0 === task }) else { return }
        task.finishedUnseen = true
        objectWillChange.send()
        flagBackgroundTask(task, "is done")
    }

    /// The tab a new turn starts in: the selected one, unless another running task already works there.
    func startingTabForTask() -> UUID? {
        let others = allTasks.filter { $0 !== agentSession && $0.agentTurnTabs != nil }
        let claimed = Set(others.flatMap { [$0.agentTabID, $0.agentStageID].compactMap { $0 } })
        // The assistant's own tab (parallax://assistant) is never a page to drive: work in a new tab.
        let onAssistantPage = selectedTab?.internalPage == .assistant
        guard let selectedID, claimed.contains(selectedID) || onAssistantPage else { return selectedID }
        let tab = newTab(url: nil, select: false, focusAddressBar: false)
        agentTurn?.opened.append(tab.id)
        return tab.id
    }

    nonisolated static func short(_ title: String) -> String {
        title.count > 40 ? String(title.prefix(39)) + "…" : title
    }
}
