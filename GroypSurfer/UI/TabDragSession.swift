import AppKit
import SwiftUI

/// One tab being dragged, from lift to drop. `TabDragGate` feeds it pointer positions in
/// screen coordinates; this decides what the drag means at each point:
///
/// - In its own strip, the tab reorders.
/// - Pulled off the strip, it becomes a translucent window preview. Dropping it there opens
///   a new window with the live page (same web view, no reload).
/// - Over another compatible window's strip, that strip opens a gap and the tab joins it on drop.
/// - The only tab in a window carries the window with it, and can join another window too.
/// - Over the hidden-tabs button at the right end of its strip, the button lights up and the
///   tab is hidden on drop.
///
/// Escape puts everything back.
@MainActor
final class TabDragSession {
    private(set) static var current: TabDragSession?

    private enum Mode { case reorder, detached, hovering, overHide }

    let tab: BrowserTab
    let source: TabStore
    private weak var sourceWindow: NSWindow?
    private let id = UUID()
    private let origin: NSPoint
    private let grab: NSPoint
    /// Tear-out and merge are allowed. Off for fullscreen and while the agent drives the page.
    private let canLeave: Bool
    /// The window has just this tab, so dragging the tab drags the window.
    private let movesWindow: Bool
    private let windowStart: NSPoint?
    private var mode: Mode = .reorder
    private weak var target: TabStore?
    private var targetIndex = 0
    private var ghost: TabGhostPanel?

    /// Entry point for the tab's drag handle.
    static func route(_ event: TabDragEvent, tab: BrowserTab, store: TabStore) {
        switch event.phase {
        case .lifted:
            current?.cancel()
            let session = TabDragSession(tab: tab, store: store, event: event)
            current = session
            session.move(to: event.point)
        case .moved:
            guard let session = current, session.tab === tab else { return }
            session.move(to: event.point)
        case .ended:
            guard let session = current, session.tab === tab else { return }
            current = nil
            session.finish(at: event.point)
        case .cancelled:
            guard let session = current, session.tab === tab else { return }
            current = nil
            session.cancel()
        }
    }

    private init(tab: BrowserTab, store: TabStore, event: TabDragEvent) {
        self.tab = tab
        self.source = store
        let window = event.window ?? store.window
        self.sourceWindow = window
        self.origin = event.origin
        self.grab = event.grab
        let blocked = window == nil
            || tab.webView.fullscreenState != .notInFullscreen
            || window?.styleMask.contains(.fullScreen) == true
            || store.agentAttention
        self.canLeave = !blocked && store.app != nil
        self.movesWindow = !blocked && store.tabs.count == 1
        self.windowStart = window?.frame.origin
        if !movesWindow {
            store.stripDrag = StripDrag(session: id, tabID: tab.id)
        }
    }

    // MARK: Following the pointer

    private func move(to point: NSPoint) {
        if movesWindow {
            carryWindow(to: point)
            return
        }
        let overHide = isOverHideButton(point)
        if source.hideDropTargeted != overHide { source.hideDropTargeted = overHide }
        if overHide {
            showOverHide(at: point)
        } else if staysInSourceStrip(point) {
            showReorder(at: point)
        } else if let (store, index) = hoverTarget(at: point) {
            showHovering(over: store, index: index, at: point)
        } else {
            showDetached(at: point)
        }
    }

    private func staysInSourceStrip(_ point: NSPoint) -> Bool {
        guard canLeave, let window = sourceWindow else { return true }
        let distance = TabDrag.distance(from: point, to: TabDrag.stripBand(of: window.frame))
        return TabDrag.staysInStrip(distance: distance, wasInStrip: mode == .reorder)
    }

    private func showReorder(at point: NSPoint) {
        if mode != .reorder {
            leaveTarget()
            ghost?.orderOut(nil)
            mode = .reorder
        }
        updateSourceDrag(detached: false, translation: point.x - origin.x)
    }

    /// The pointer is on this window's hidden-tabs button. The tab's slot closes up and a chip
    /// of the tab follows the pointer, as when it hovers another strip.
    private func isOverHideButton(_ point: NSPoint) -> Bool {
        guard let window = sourceWindow, window.frame.contains(point) else { return false }
        let local = CGPoint(x: point.x - window.frame.minX, y: window.frame.maxY - point.y)
        return source.isOverHideButton(windowPoint: local)
    }

    private func showOverHide(at point: NSPoint) {
        leaveTarget()
        mode = .overHide
        updateSourceDrag(detached: true)
        makeGhost().showTab(frame: chipFrame(at: point, width: TabMetrics.width(pinned: tab.isPinned, open: source.openTabWidth)))
    }

    private func chipFrame(at point: NSPoint, width: CGFloat) -> NSRect {
        let top = point.y + grab.y
        return NSRect(x: point.x - min(grab.x, width - 12), y: top - TabMetrics.tabHeight,
                      width: width, height: TabMetrics.tabHeight)
    }

    private func showDetached(at point: NSPoint) {
        leaveTarget()
        mode = .detached
        updateSourceDrag(detached: true)
        guard let window = sourceWindow else { return }
        makeGhost().showWindow(frame: newWindowFrame(at: point, size: window.frame.size))
    }

    private func showHovering(over store: TabStore, index: Int, at point: NSPoint) {
        if target !== store { leaveTarget() }
        mode = .hovering
        target = store
        targetIndex = index
        let slot = IncomingSlot(index: index, width: store.stripStep(pinned: tab.isPinned))
        if store.incomingSlot != slot { store.incomingSlot = slot }
        updateSourceDrag(detached: true)
        makeGhost().showTab(frame: chipFrame(at: point, width: TabMetrics.width(pinned: tab.isPinned, open: store.openTabWidth)))
    }

    /// The only tab drags its window along. Over another strip the window hides and the tab
    /// shows as a chip, ready to join that window.
    private func carryWindow(to point: NSPoint) {
        guard let window = sourceWindow, let start = windowStart else { return }
        window.setFrameOrigin(NSPoint(x: start.x + point.x - origin.x, y: start.y + point.y - origin.y))
        if canLeave, let (store, index) = hoverTarget(at: point) {
            window.alphaValue = 0
            showHovering(over: store, index: index, at: point)
        } else if mode == .hovering {
            leaveTarget()
            ghost?.orderOut(nil)
            window.alphaValue = 1
            mode = .reorder
        }
    }

    private func updateSourceDrag(detached: Bool, translation: CGFloat? = nil) {
        guard var drag = source.stripDrag, drag.session == id else { return }
        drag.detached = detached
        if let translation { drag.translation = translation }
        if source.stripDrag != drag { source.stripDrag = drag }
    }

    private func leaveTarget() {
        target?.incomingSlot = nil
        target = nil
    }

    /// The front-most Groyp Surfer window under the pointer, if the pointer is on its strip and the
    /// tab may join it. Pointing anywhere else on that window does not count.
    private func hoverTarget(at point: NSPoint) -> (TabStore, Int)? {
        guard canLeave, let app = source.app else { return nil }
        for window in NSApp.orderedWindows where window.isVisible && !window.isMiniaturized {
            if window === ghost || (movesWindow && window === sourceWindow) { continue }
            guard window.frame.contains(point) else { continue }
            guard let store = app.stores.first(where: { $0.window === window }), store !== source,
                  // A window showing the side rail has no strip to drop onto.
                  TabDragGate.shared.railWidth(in: window) == nil,
                  AppModel.canMerge(source, into: store),
                  TabDrag.stripBand(of: window.frame).contains(point) else { return nil }
            let slots = TabDragGate.shared.stripSlots(in: window)
            let mids = store.tabs.map { other in
                slots[other.id].map { $0.minX + TabMetrics.width(pinned: other.isPinned, open: store.openTabWidth) / 2 }
            }
            let index = TabDrag.insertionIndex(pointerX: point.x, pinnedFlags: store.tabs.map(\.isPinned),
                                               mids: mids, pinned: tab.isPinned)
            return (store, index)
        }
        return nil
    }

    private func newWindowFrame(at point: NSPoint, size: NSSize) -> NSRect {
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? sourceWindow?.screen
        return TabDrag.windowFrame(pointer: point, grab: grab, size: size, visible: screen?.visibleFrame)
    }

    private func makeGhost() -> TabGhostPanel {
        if let ghost { return ghost }
        let made = TabGhostPanel(tab: tab, chipWidth: TabMetrics.width(pinned: tab.isPinned, open: source.openTabWidth))
        ghost = made
        return made
    }

    // MARK: Drop

    private func finish(at point: NSPoint) {
        move(to: point)
        defer { closeGhost() }
        if movesWindow {
            if mode == .hovering, let target {
                join(target)
            } else {
                sourceWindow?.alphaValue = 1
            }
            return
        }
        switch mode {
        case .reorder:
            if let drag = source.stripDrag, drag.session == id { source.finishReorder(drag) }
        case .detached:
            guard let app = source.app, let window = sourceWindow else { return cancel() }
            let frame = newWindowFrame(at: point, size: window.frame.size)
            withoutAnimation {
                source.stripDrag = nil
                app.detach(tab, from: source, frame: frame)
            }
        case .hovering:
            guard let target else { return cancel() }
            join(target)
        case .overHide:
            source.hideDropTargeted = false
            withoutAnimation {
                if source.stripDrag?.session == id { source.stripDrag = nil }
                source.hideTab(tab)
            }
        }
    }

    private func join(_ target: TabStore) {
        guard let app = source.app else { return cancel() }
        withoutAnimation {
            target.incomingSlot = nil
            if source.stripDrag?.session == id { source.stripDrag = nil }
            if !app.transfer(tab, from: source, to: target, at: targetIndex) {
                sourceWindow?.alphaValue = 1
            }
        }
    }

    private func cancel() {
        closeGhost()
        leaveTarget()
        if source.hideDropTargeted { source.hideDropTargeted = false }
        if movesWindow, let window = sourceWindow {
            if let windowStart { window.setFrameOrigin(windowStart) }
            window.alphaValue = 1
        }
        guard source.stripDrag?.session == id else { return }
        let id = id
        let source = source
        withAnimation(.easeOut(duration: 0.12)) {
            source.stripDrag?.translation = 0
            source.stripDrag?.detached = false
        } completion: {
            if source.stripDrag?.session == id { source.stripDrag = nil }
        }
    }

    private func closeGhost() {
        ghost?.orderOut(nil)
        ghost = nil
    }

    private func withoutAnimation(_ body: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, body)
    }
}

// MARK: - Ghost

/// The translucent preview that follows a torn-off tab: a whole window (strip and page
/// snapshot) where a new window would open, or just the tab over another window's strip.
@MainActor
final class TabGhostPanel: NSPanel {
    private let model: TabGhostModel

    init(tab: BrowserTab, chipWidth: CGFloat) {
        model = TabGhostModel(chipWidth: chipWidth)
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = true
        level = .floating
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        alphaValue = 0.88
        // The ghost floats outside any window's view tree: give it the theme of the window it left.
        let theme = ThemeManager.forWindow(tab.webView.window)
        contentView = NSHostingView(rootView: ThemedRoot(manager: theme) { TabGhostView(tab: tab, model: model) })
        if tab.webView.window != nil {
            tab.webView.takeSnapshot(with: nil) { [weak model] image, _ in
                MainActor.assumeIsolated { model?.snapshot = image }
            }
        }
    }

    func showWindow(frame: NSRect) {
        if model.compact { model.compact = false }
        place(frame)
    }

    func showTab(frame: NSRect) {
        if !model.compact { model.compact = true }
        place(frame)
    }

    private func place(_ frame: NSRect) {
        if self.frame != frame { setFrame(frame, display: true) }
        if !isVisible { orderFront(nil) }
    }
}

@MainActor
private final class TabGhostModel: ObservableObject {
    @Published var compact = false
    @Published var snapshot: NSImage?
    let chipWidth: CGFloat
    init(chipWidth: CGFloat) { self.chipWidth = chipWidth }
}

private struct TabGhostView: View {
    @Environment(\.theme) private var theme
    @ObservedObject var tab: BrowserTab
    @ObservedObject var model: TabGhostModel

    var body: some View {
        if model.compact {
            chip.background(theme.surfaceRaised, in: theme.controlShape)
                .overlay(theme.controlShape.strokeBorder(theme.strokeStrong, lineWidth: 1))
        } else {
            VStack(spacing: 0) {
                chip
                    .padding(.leading, TabMetrics.leadingInset)
                    .frame(maxWidth: .infinity, minHeight: TabMetrics.barHeight, maxHeight: TabMetrics.barHeight, alignment: .leading)
                Rectangle().fill(theme.stroke).frame(height: 1)
                ZStack(alignment: .top) {
                    theme.surface
                    if let image = model.snapshot {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            }
            .background(theme.window)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.strokeStrong, lineWidth: 1))
        }
    }

    private var chip: some View {
        HStack(spacing: 8) {
            if !tab.isStartPage { TabIcon(tab: tab) }
            if !tab.isPinned {
                Text(tab.displayTitle)
                    .spaceLabel(10.5, tracking: 1.1, weight: .semibold)
                    .foregroundStyle(theme.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, tab.isPinned ? 8 : 10)
        .frame(width: model.chipWidth, height: TabMetrics.tabHeight, alignment: tab.isPinned ? .center : .leading)
        .overlay(alignment: .bottom) {
            Rectangle().fill(theme.text).frame(height: 2)
        }
    }
}
