import SwiftUI

/// A tab of this window's strip being dragged.
struct StripDrag: Equatable {
    /// One per drag, so a finished drag's animation can't clear the next one.
    let session: UUID
    let tabID: UUID
    /// Horizontal distance from where the tab was picked up.
    var translation: CGFloat = 0
    /// The tab has left the strip: its slot closes up while it is away.
    var detached = false
}

/// A gap opened in this strip for a tab dragged in from another window.
struct IncomingSlot: Equatable {
    var index: Int
    /// How far the tabs from `index` on slide right.
    var width: CGFloat
}

extension TabStore {
    func stripStep(pinned: Bool) -> CGFloat {
        TabMetrics.step(pinned: pinned, open: openTabWidth)
    }

    /// The first and last index of the pinned or unpinned group.
    func groupRange(pinned: Bool) -> (lower: Int, upper: Int) {
        let indexes = tabs.indices.filter { tabs[$0].isPinned == pinned }
        return (indexes.first ?? 0, indexes.last ?? 0)
    }

    /// The slot a reordering tab would drop into.
    func reorderTarget(for drag: StripDrag) -> Int? {
        guard !drag.detached, let from = tabs.firstIndex(where: { $0.id == drag.tabID }) else { return nil }
        let pinned = tabs[from].isPinned
        let range = groupRange(pinned: pinned)
        return TabDrag.targetIndex(from: from, translation: drag.translation, lower: range.lower,
                                   upper: range.upper, step: stripStep(pinned: pinned))
    }

    /// How far a tab is drawn from its slot while a drag is in progress, in this strip or into it.
    func dragOffset(for id: UUID) -> CGFloat {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return 0 }
        var offset: CGFloat = 0
        if let drag = stripDrag, let from = tabs.firstIndex(where: { $0.id == drag.tabID }) {
            let pinned = tabs[from].isPinned
            let step = stripStep(pinned: pinned)
            if drag.detached {
                if index > from { offset -= step }
            } else {
                let range = groupRange(pinned: pinned)
                offset += TabDrag.offset(index: index, from: from, translation: drag.translation,
                                         lower: range.lower, upper: range.upper, step: step)
            }
        }
        if let incoming = incomingSlot, index >= incoming.index { offset += incoming.width }
        return offset
    }

    /// The new-tab button follows the last tab.
    var newTabButtonOffset: CGFloat {
        var offset: CGFloat = 0
        if let drag = stripDrag, drag.detached, let tab = tabs.first(where: { $0.id == drag.tabID }) {
            offset -= stripStep(pinned: tab.isPinned)
        }
        if let incoming = incomingSlot { offset += incoming.width }
        return offset
    }

    /// Drop a reordering tab: commit the new order at once, keeping the same pixels under the
    /// pointer by pulling the drag offset back by the distance the slot moved, then slide it home.
    func finishReorder(_ drag: StripDrag) {
        guard stripDrag?.session == drag.session,
              let from = tabs.firstIndex(where: { $0.id == drag.tabID }),
              let target = reorderTarget(for: drag) else {
            stripDrag = nil
            return
        }
        let step = stripStep(pinned: tabs[from].isPinned)
        let shift = target - from
        var snap = Transaction()
        snap.disablesAnimations = true
        withTransaction(snap) {
            if shift != 0 { moveTab(drag.tabID, to: target) }
            stripDrag?.translation = drag.translation - CGFloat(shift) * step
        }
        withAnimation(.easeOut(duration: 0.12)) {
            stripDrag?.translation = 0
        } completion: { [weak self] in
            guard let self, self.stripDrag?.session == drag.session else { return }
            self.stripDrag = nil
        }
    }
}
