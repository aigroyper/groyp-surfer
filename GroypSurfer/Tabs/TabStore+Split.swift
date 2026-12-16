import AppKit

/// Split View, as in Arc: two to four tabs side by side in one window. The selected tab is the
/// focused pane; the toolbar, find bar and shortcuts act on it. Its partners stay on screen,
/// awake and playing, until the person picks a tab outside the split.
extension TabStore {
    // MARK: Reading

    func split(of tab: BrowserTab) -> TabSplit? { splits.first { $0.contains(tab.id) } }

    /// The split's panes, left to right in strip order.
    func panes(of split: TabSplit) -> [BrowserTab] { tabs.filter { split.contains($0.id) } }

    /// What the page area shows when `tab` is selected: its split's panes, or the tab alone.
    func panes(showing tab: BrowserTab) -> [BrowserTab] {
        guard let split = split(of: tab) else { return [tab] }
        let panes = panes(of: split)
        return panes.count > 1 ? panes : [tab]
    }

    /// Every tab on screen in this window right now.
    var visiblePanes: [BrowserTab] { selectedTab.map { panes(showing: $0) } ?? [] }

    /// The split on screen, if the selected tab is in one.
    var visibleSplit: TabSplit? { selectedTab.flatMap { split(of: $0) } }

    func isShowing(_ tab: BrowserTab) -> Bool { visiblePanes.contains { $0.id == tab.id } }

    /// The pane that takes focus when `tab` closes: the one to its right, else its left.
    func splitPartner(of tab: BrowserTab) -> BrowserTab? {
        guard let split = split(of: tab) else { return nil }
        let panes = panes(of: split)
        guard let i = panes.firstIndex(where: { $0.id == tab.id }) else { return nil }
        return panes.indices.contains(i + 1) ? panes[i + 1] : (i > 0 ? panes[i - 1] : nil)
    }

    /// Whether the tab's right-click menu can offer "Open in Split View".
    func canOpenInSplit(_ tab: BrowserTab) -> Bool {
        guard let selected = selectedTab, !tab.isHiddenFromStrip else { return false }
        if tab.id == selected.id { return !(split(of: selected)?.isFull ?? false) }
        if let current = split(of: selected) { return !current.contains(tab.id) && !current.isFull }
        return true
    }

    // MARK: Making and leaving

    /// ⌃⇧= : a new tab beside the selected one, both on screen. In a split, it adds a pane.
    func addSplitPane() {
        guard let anchor = selectedTab else { return }
        if let split = split(of: anchor), split.isFull {
            post(Notice(text: "A split view holds up to \(TabSplit.maxPanes) tabs", symbol: .columns3, kind: .info))
            return
        }
        let last = split(of: anchor).flatMap { panes(of: $0).last } ?? anchor
        let tab = newTab(select: false, after: last, focusAddressBar: false)
        join(tab, with: anchor)
        select(tab)
        requestAddressFocus()
    }

    /// Right-click ▸ Open in Split View: puts `tab` beside the selected tab (or its split).
    func openInSplit(_ tab: BrowserTab) {
        guard let anchor = selectedTab else { return }
        if tab.id == anchor.id { return addSplitPane() }
        if let split = split(of: anchor), split.isFull {
            post(Notice(text: "A split view holds up to \(TabSplit.maxPanes) tabs", symbol: .columns3, kind: .info))
            return
        }
        if split(of: tab) != nil { removeFromSplit(tab, reselect: false) }
        if tab.isHiddenFromStrip { returnToStrip(tab) }
        // The new pane goes right after the split's last pane, so the panes stay together.
        let last = split(of: anchor).flatMap { panes(of: $0).last } ?? anchor
        if tab.isPinned == last.isPinned, let from = tabs.firstIndex(where: { $0.id == tab.id }),
           let at = tabs.firstIndex(where: { $0.id == last.id }) {
            moveTab(tab.id, to: from < at ? at : at + 1)
        }
        join(tab, with: anchor)
        select(tab)
        scheduleSave()
    }

    /// Opens two or more tabs as one split view and focuses the first.
    func openSplit(_ members: [BrowserTab]) {
        let members = Array(members.prefix(TabSplit.maxPanes))
        guard members.count > 1, let first = members.first else { return }
        for tab in members where split(of: tab) != nil { removeFromSplit(tab, reselect: false) }
        for tab in members.dropFirst() { join(tab, with: first) }
        select(first)
        scheduleSave()
    }

    private func join(_ tab: BrowserTab, with anchor: BrowserTab) {
        if let i = splits.firstIndex(where: { $0.contains(anchor.id) }) {
            splits[i].add(tab.id)
        } else {
            splits.append(TabSplit(tabIDs: [anchor.id, tab.id]))
        }
        installPaneFocusMonitor()
        scheduleSave()
    }

    /// Separate the split the tab is in. Every pane goes back to being a plain tab and the
    /// focused pane stays selected; the others step into the background.
    func separateSplit(containing tab: BrowserTab? = nil) {
        guard let tab = tab ?? selectedTab, let split = split(of: tab) else { return }
        let wasShowing = panes(of: split).filter { isShowing($0) && $0.id != selectedID }
        splits.removeAll { $0.id == split.id }
        for pane in wasShowing { park(pane) }
        scheduleSave()
    }

    /// Takes one tab out of its split. The tab stays open, behind the rest of the split.
    func removeFromSplit(_ tab: BrowserTab, reselect: Bool = true) {
        guard let i = splits.firstIndex(where: { $0.contains(tab.id) }) else { return }
        let partner = splitPartner(of: tab)
        let wasSelected = tab.id == selectedID
        splits[i].remove(tab.id)
        if splits[i].tabIDs.count < 2 { splits.remove(at: i) }
        if reselect && wasSelected, let partner {
            select(partner)
        } else if !isShowing(tab) {
            park(tab)
        }
        scheduleSave()
    }

    /// Closes the pane's tab. The pane beside it takes focus.
    func closePane(_ tab: BrowserTab) { closeTab(tab) }

    // MARK: Layout

    /// Drags the divider after pane `index` by `delta` points of a `total`-point-wide page area.
    func moveSplitDivider(_ splitID: UUID, after index: Int, by delta: CGFloat, total: CGFloat) {
        guard total > 0, let i = splits.firstIndex(where: { $0.id == splitID }) else { return }
        let ordered = panes(of: splits[i]).map(\.id)
        splits[i].moveDivider(after: index, by: Double(delta / total), ordered: ordered)
    }

    func equalizeSplit(_ splitID: UUID) {
        guard let i = splits.firstIndex(where: { $0.id == splitID }) else { return }
        splits[i].equalize()
        scheduleSave()
    }

    /// Moves focus one pane left (-1) or right (+1), wrapping around.
    func focusAdjacentPane(_ step: Int) {
        let panes = visiblePanes
        guard panes.count > 1, let i = panes.firstIndex(where: { $0.id == selectedID }) else { return }
        select(panes[(i + step + panes.count) % panes.count])
    }

    // MARK: Housekeeping

    /// Drops closed, hidden and moved-away tabs from every split, and splits left with one pane.
    func pruneSplits() {
        guard !splits.isEmpty else { return }
        let live = Set(tabs.filter { !$0.isHiddenFromStrip }.map(\.id))
        var seen = Set<UUID>()
        var kept: [TabSplit] = []
        for var split in splits {
            for id in split.tabIDs where !live.contains(id) || seen.contains(id) { split.remove(id) }
            seen.formUnion(split.tabIDs)
            if split.tabIDs.count > 1 { kept.append(split) }
        }
        if kept != splits { splits = kept }
        if splits.isEmpty { paneFrames = [:] }
    }

    func splitRecord(for tab: BrowserTab) -> SessionSnapshot.Tab.Split? {
        guard let split = split(of: tab) else { return nil }
        let ordered = panes(of: split).map(\.id)
        guard let i = ordered.firstIndex(of: tab.id) else { return nil }
        return .init(id: split.id, width: split.shares(ordered)[i])
    }

    func restoreSplitMember(_ tab: BrowserTab, from record: SessionSnapshot.Tab.Split) {
        if let i = splits.firstIndex(where: { $0.id == record.id }) {
            splits[i].tabIDs.append(tab.id)
            splits[i].widths[tab.id] = record.width
        } else {
            splits.append(TabSplit(id: record.id, tabIDs: [tab.id], widths: [tab.id: record.width]))
        }
        installPaneFocusMonitor()
    }

    /// Keyboard focus follows the selected pane, so typing after ⌃Tab lands in the right page.
    func focusPaneWebView(_ tab: BrowserTab, among panes: [BrowserTab]) {
        guard panes.count > 1, let window, let responder = window.firstResponder as? NSView else { return }
        let inOtherPane = panes.contains { $0.id != tab.id && responder.isDescendant(of: $0.webView) }
        if inOtherPane, !tab.isStartPage, tab.internalPage == nil, tab.webView.window === window {
            window.makeFirstResponder(tab.webView)
        }
    }

    /// A click anywhere in a pane focuses it. The web view takes the click itself, so the
    /// SwiftUI layer never sees it; a local monitor checks it against the pane frames first.
    func installPaneFocusMonitor() {
        guard paneFocusMonitor == nil else { return }
        paneFocusMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.focusPane(at: event) }
            return event
        }
    }

    private func focusPane(at event: NSEvent) {
        guard let window, event.window === window, visiblePanes.count > 1, let content = window.contentView else { return }
        let point = CGPoint(x: event.locationInWindow.x, y: content.bounds.height - event.locationInWindow.y)
        for pane in visiblePanes where pane.id != selectedID {
            if let frame = paneFrames[pane.id], frame.contains(point) {
                select(pane)
                return
            }
        }
    }
}
