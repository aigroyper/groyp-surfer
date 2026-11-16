import AppKit

/// Hidden tabs: taken off the strip but still running, like a music player you want out of
/// the way. They stay in `tabs` (so tab search, the Task Manager, the assistant and session
/// restore see them) with `isHiddenFromStrip` set, keep their web view, and never sleep.
/// The button at the right end of the strip lists them.
extension TabStore {
    /// Hidden tabs in this window, in strip order.
    var hiddenTabs: [BrowserTab] { tabs.filter(\.isHiddenFromStrip) }

    /// Takes a tab off the strip. The selected tab hands the selection to its neighbor; the last
    /// tab on the strip leaves a new tab behind. Its group is left, since a hidden tab has no place
    /// in it. Pinned stays pinned, for when it comes back.
    func hideTab(_ tab: BrowserTab) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }), !tab.isHiddenFromStrip else { return }
        if stripDrag?.tabID == tab.id { stripDrag = nil }
        hoverTab(nil, frame: .zero)
        tab.groupID = nil
        tab.isHiddenFromStrip = true
        pruneGroups()
        if tab.id == selectedID {
            if shownTabs.isEmpty {
                newTab(select: true, focusAddressBar: false)
            } else {
                selectNeighbor(of: index)
            }
        }
        // Undo what `park` may have done when it was deselected earlier: it keeps playing.
        tab.resumeFromHidden()
        scheduleSave()
    }

    /// Puts a hidden tab back on the strip and selects it.
    func unhideTab(_ tab: BrowserTab) {
        guard tab.isHiddenFromStrip else { return }
        isHiddenTabsVisible = false
        select(tab) // `select` returns it to the strip first
    }

    /// Puts every hidden tab back on the strip, in order. The selection stays where it is.
    func unhideAllTabs() {
        isHiddenTabsVisible = false
        for tab in hiddenTabs {
            returnToStrip(tab)
            if tab.id != selectedID { park(tab) }
        }
        scheduleSave()
    }

    /// Closes a hidden tab from the list. It can be reopened with ⇧⌘T like any closed tab.
    func closeHiddenTab(_ tab: BrowserTab) {
        guard tab.isHiddenFromStrip else { return }
        closeTab(tab)
        if hiddenTabs.isEmpty { isHiddenTabsVisible = false }
    }

    /// Whether a point in window coordinates (top-left origin) is on the hidden-tabs button,
    /// with a little slack so a dragged tab doesn't have to land exactly on it.
    func isOverHideButton(windowPoint: CGPoint) -> Bool {
        guard hideButtonFrame.width > 0 else { return false }
        return hideButtonFrame.insetBy(dx: -6, dy: -6).contains(windowPoint)
    }
}
