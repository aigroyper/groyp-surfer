import AppKit
import ObjectiveC
import SwiftUI
import UniformTypeIdentifiers
import UniformTypeIdentifiers

/// Slot sizes shared by the tab pills and the drag math.
enum TabMetrics {
    static let spacing: CGFloat = 4
    static let pinnedWidth: CGFloat = 44
    static let openWidth: CGFloat = 196
    /// Height of the strip across the top of the window, traffic lights included.
    static let barHeight: CGFloat = 42

    static func width(pinned: Bool) -> CGFloat { pinned ? pinnedWidth : openWidth }
    static func step(pinned: Bool) -> CGFloat { width(pinned: pinned) + spacing }
}

/// Where a dragged tab sits, and how far its neighbors slide to open that slot.
enum TabDrag {
    static let liftThreshold: CGFloat = 4

    static func targetIndex(from: Int, translation: CGFloat, lower: Int, upper: Int, step: CGFloat) -> Int {
        guard step > 0, upper >= lower else { return from }
        let limited = min(max(translation, CGFloat(lower - from) * step), CGFloat(upper - from) * step)
        let shift = Int((limited / step).rounded())
        return min(max(from + shift, lower), upper)
    }

    static func offset(index: Int, from: Int, translation: CGFloat, lower: Int, upper: Int, step: CGFloat) -> CGFloat {
        let target = targetIndex(from: from, translation: translation, lower: lower, upper: upper, step: step)
        let limited = min(max(translation, CGFloat(lower - from) * step), CGFloat(upper - from) * step)
        if index == from { return limited }
        if from < target, index > from, index <= target { return -step }
        if target < from, index >= target, index < from { return step }
        return 0
    }
}

struct TabBarView: View {
    @ObservedObject var store: TabStore
    @State private var draggingID: UUID?
    @State private var dragTranslation: CGFloat = 0
    @State private var dragToken = 0
    @State private var plusHovering = false
    @State private var receivingDrop = false

    var body: some View {
        HStack(spacing: 6) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: TabMetrics.spacing) {
                        ForEach(store.tabs) { tab in
                            TabPill(
                                store: store,
                                tab: tab,
                                isSelected: tab.id == store.selectedID,
                                isDragging: draggingID == tab.id,
                                onDragChanged: { updateDrag(of: tab, translation: $0) },
                                onDragEnded: { finishDrag(of: tab.id, translation: $0) }
                            )
                            .offset(x: slotOffset(for: tab.id))
                            .animation(draggingID == tab.id ? nil : .easeOut(duration: 0.12), value: draggedSlot)
                            .zIndex(draggingID == tab.id ? 1 : 0)
                            .id(tab.id)
                        }
                        // Sits right after the last tab and scrolls with the tabs.
                        // A plain SwiftUI button here is not an NSControl, so the strip's
                        // window drag was swallowing the first click.
                        TitlebarButton(help: "New Tab (⌘T)", onHover: { plusHovering = $0 }) { store.newTab() }
                            .frame(width: 26, height: 26)
                            .background(Rectangle().fill(plusHovering ? Theme.surfaceRaised : .clear))
                            .overlay {
                                Image(systemName: "plus")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Theme.textSecondary)
                                    .allowsHitTesting(false)
                            }
                            .id("newTab")
                    }
                    .padding(.vertical, 6)
                }
                .scrollDisabled(draggingID != nil)
                .onChange(of: store.selectedID) { _, id in
                    if let id { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) } }
                }
            }
        }
        .padding(.leading, 78) // room for the traffic lights
        .padding(.trailing, 10)
        .overlay(alignment: .trailing) {
            if store.profile != .personal {
                Text(store.profile.label.uppercased())
                    .font(.display(10))
                    .foregroundStyle(store.profile == .private ? Theme.warning : Theme.textSecondary)
                    .padding(.trailing, 12)
            }
        }
        .frame(height: TabMetrics.barHeight)
        .background(receivingDrop ? Theme.surfaceRaised : Theme.window)
        .onDrop(of: [UTType.url, UTType.plainText], isTargeted: $receivingDrop) { providers in
            LinkDrop.open(providers) { url in
                store.newTab(url: url, select: true, focusAddressBar: false)
            }
        }
    }

    private var draggedSlot: Int? {
        guard let draggingID,
              let from = store.tabs.firstIndex(where: { $0.id == draggingID }) else { return nil }
        let pinned = store.tabs[from].isPinned
        let range = groupRange(pinned: pinned)
        return TabDrag.targetIndex(
            from: from,
            translation: dragTranslation,
            lower: range.lower,
            upper: range.upper,
            step: TabMetrics.step(pinned: pinned)
        )
    }

    private func slotOffset(for id: UUID) -> CGFloat {
        guard let draggingID,
              let from = store.tabs.firstIndex(where: { $0.id == draggingID }),
              let index = store.tabs.firstIndex(where: { $0.id == id }) else { return 0 }
        let pinned = store.tabs[from].isPinned
        let range = groupRange(pinned: pinned)
        return TabDrag.offset(
            index: index,
            from: from,
            translation: dragTranslation,
            lower: range.lower,
            upper: range.upper,
            step: TabMetrics.step(pinned: pinned)
        )
    }

    private func groupRange(pinned: Bool) -> (lower: Int, upper: Int) {
        let indexes = store.tabs.indices.filter { store.tabs[$0].isPinned == pinned }
        return (indexes.first ?? 0, indexes.last ?? 0)
    }

    private func updateDrag(of tab: BrowserTab, translation: CGFloat) {
        if draggingID != tab.id {
            dragToken += 1
            draggingID = tab.id
            store.select(tab)
        }
        dragTranslation = translation
    }

    /// Slide the dragged tab into its slot, then commit that order with no second animation.
    private func finishDrag(of id: UUID, translation: CGFloat) {
        guard draggingID == id,
              let from = store.tabs.firstIndex(where: { $0.id == id }) else {
            clearDrag()
            return
        }
        let pinned = store.tabs[from].isPinned
        let range = groupRange(pinned: pinned)
        let step = TabMetrics.step(pinned: pinned)
        let target = TabDrag.targetIndex(
            from: from,
            translation: translation,
            lower: range.lower,
            upper: range.upper,
            step: step
        )
        let token = dragToken
        let shift = target - from
        // Commit the new order immediately, and keep the same pixels under the pointer
        // by pulling the drag offset back by the distance the slot just moved.
        var snap = Transaction()
        snap.disablesAnimations = true
        withTransaction(snap) {
            if shift != 0 { store.moveTab(id, to: target) }
            dragTranslation = translation - CGFloat(shift) * step
        }
        withAnimation(.easeOut(duration: 0.12)) {
            dragTranslation = 0
        } completion: {
            guard token == dragToken else { return }
            draggingID = nil
            dragTranslation = 0
        }
    }

    private func clearDrag() {
        draggingID = nil
        dragTranslation = 0
    }
}

private struct TabPill: View {
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    let isSelected: Bool
    let isDragging: Bool
    var onDragChanged: (CGFloat) -> Void
    var onDragEnded: (CGFloat) -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 0) {
            ZStack(alignment: .leading) {
                HStack(spacing: 8) {
                    if showsIcon {
                        TabIcon(tab: tab)
                    }
                    if !tab.isPinned {
                        Text(tab.displayTitle)
                            .font(.ui(12, isSelected ? .medium : .regular))
                            .foregroundStyle(isSelected ? Theme.text : Theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.leading, tab.isPinned ? 8 : 10)
                .padding(.trailing, tab.isPinned && !showsAudio ? 8 : 0)
                // The tab strip sits in the transparent title bar. This handle takes the
                // click so a drag reorders the tab instead of moving the window.
                // Close and mute stay outside it, as later siblings.
                TabDragHandle(
                    onHover: { hovering = $0 },
                    onPress: { store.select(tab) },
                    onDrag: onDragChanged,
                    onEnd: onDragEnded,
                    onContext: { event, view in
                        let menu = NSMenu()
                        menu.addItem(menuItem(tab.isPinned ? "Unpin Tab" : "Pin Tab") { store.togglePin(tab) })
                        let mute = menuItem(tab.isAudioMuted ? "Unmute Site" : "Mute Site") { store.toggleMute(tab) }
                        mute.isEnabled = !tab.isStartPage
                        menu.addItem(mute)
                        menu.addItem(.separator())
                        menu.addItem(menuItem("Close Tab") { store.closeTab(tab) })
                        NSMenu.popUpContextMenu(menu, with: event, for: view)
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

            if showsAudio || !tab.isPinned {
                HStack(spacing: 8) {
                    if showsAudio {
                        TitlebarButton(help: tab.isAudioMuted ? "Unmute Site" : "Mute Site", enabled: !tab.isStartPage) {
                            store.toggleMute(tab)
                        }
                        .frame(width: 16, height: 16)
                        .overlay {
                            Image(systemName: tab.isAudioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(Theme.textSecondary)
                                .allowsHitTesting(false)
                        }
                    }
                    if !tab.isPinned {
                        TitlebarButton(help: "Close Tab (⌘W)") { store.closeTab(tab) }
                            .frame(width: 16, height: 16)
                            .background(Rectangle().fill(hovering ? Theme.strokeStrong : .clear))
                            .overlay {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(Theme.textSecondary)
                                    .allowsHitTesting(false)
                            }
                            .opacity(isSelected || hovering ? 1 : 0)
                    }
                }
                .padding(.leading, 8)
                .padding(.trailing, tab.isPinned ? 8 : 6)
            }
        }
        .frame(width: TabMetrics.width(pinned: tab.isPinned), height: 30)
        .background(
            Rectangle()
                .fill(isSelected ? Theme.surfaceRaised : (hovering ? Theme.surface : .clear))
        )
        .overlay(
            Rectangle()
                .strokeBorder(isSelected ? Theme.strokeStrong : .clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(tab.displayURL?.absoluteString ?? "New Tab")
        .contextMenu {
            Button(tab.isPinned ? "Unpin Tab" : "Pin Tab") { store.togglePin(tab) }
            Button("Duplicate Tab") { store.duplicateTab(tab) }
            Button(tab.isAudioMuted ? "Unmute Site" : "Mute Site") { store.toggleMute(tab) }
                .disabled(tab.isStartPage)
            Divider()
            Button("Close Other Tabs") { store.closeOtherTabs(keeping: tab) }
                .disabled(!store.tabs.contains { $0.id != tab.id && !$0.isPinned })
            Button("Close Tab") { store.closeTab(tab) }
        }
        .shadow(color: isDragging ? .black.opacity(0.22) : .clear, radius: isDragging ? 5 : 0, y: 1)
        .animation(.easeOut(duration: 0.12), value: hovering)
    }

    private var showsAudio: Bool { !tab.isStartPage && (tab.isAudible || tab.isAudioMuted) }

    /// A blank new tab has no glyph, including one you came back to. Loading and other pages do.
    private var showsIcon: Bool { !tab.isStartPage }
}

/// Close, mute, and new-tab. A SwiftUI button in the title strip is not an `NSControl`,
/// so the window-drag monitor treated it as empty space and kept the first click.
struct TitlebarButton: NSViewRepresentable {
    var help: String = ""
    var enabled: Bool = true
    var onHover: (Bool) -> Void = { _ in }
    var action: () -> Void

    func makeNSView(context: Context) -> ButtonView {
        let view = ButtonView()
        view.toolTip = help
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.button)
        view.setAccessibilityLabel(help)
        view.setAccessibilityEnabled(enabled)
        view.enabled = enabled
        view.onHover = onHover
        view.action = action
        return view
    }

    func updateNSView(_ view: ButtonView, context: Context) {
        view.toolTip = help
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.button)
        view.setAccessibilityLabel(help)
        view.setAccessibilityEnabled(enabled)
        view.enabled = enabled
        view.onHover = onHover
        view.action = action
        TabDragGate.shared.register(view)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ButtonView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height,
              width > 1, height > 1, width < 80, height < 80 else { return nil }
        return CGSize(width: width, height: height)
    }

    final class ButtonView: NSView {
        static let identifier = NSUserInterfaceItemIdentifier("TitlebarButton")
        var onHover: ((Bool) -> Void)?
        var action: (() -> Void)?
        var enabled = true
        private var armed = false

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                TabDragGate.shared.unregister(self)
            } else {
                TabDragGate.shared.register(self)
            }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard enabled, let superview, superview.isMousePoint(point, in: frame) else { return nil }
            return self
        }

        override func mouseEntered(with event: NSEvent) { onHover?(true) }
        override func mouseExited(with event: NSEvent) { onHover?(false) }

        override func mouseDown(with event: NSEvent) {
            armed = enabled
        }

        override func mouseUp(with event: NSEvent) {
            guard armed else { return }
            armed = false
            let inside = bounds.contains(convert(event.locationInWindow, from: nil))
            if inside { action?() }
        }

        /// VoiceOver's press action. Without it the button is announced but can't be used.
        override func accessibilityPerformPress() -> Bool {
            guard enabled, let action else { return false }
            action()
            return true
        }
    }
}

/// Grabs left-clicks on the tab title. Buttons stay outside this view so close and mute still click.
struct TabDragHandle: NSViewRepresentable {
    var onHover: (Bool) -> Void
    var onPress: () -> Void
    var onDrag: (CGFloat) -> Void
    var onEnd: (CGFloat) -> Void
    var onContext: (NSEvent, NSView) -> Void

    func makeNSView(context: Context) -> HandleView {
        let view = HandleView()
        view.onHover = onHover
        view.onPress = onPress
        view.onDrag = onDrag
        view.onEnd = onEnd
        view.onContext = onContext
        return view
    }

    func updateNSView(_ view: HandleView, context: Context) {
        view.onHover = onHover
        view.onPress = onPress
        view.onDrag = onDrag
        view.onEnd = onEnd
        view.onContext = onContext
        TabDragGate.shared.register(view)
    }

    /// Take the space the tab title offers. An empty NSView would otherwise collapse
    /// and the click would fall through to the title-bar drag region.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: HandleView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height,
              width > 1, height > 1, width < 400, height < 80 else { return nil }
        return CGSize(width: width, height: height)
    }

    final class HandleView: NSView {
        static let identifier = NSUserInterfaceItemIdentifier("TabDragHandle")
        var onHover: ((Bool) -> Void)?
        var onPress: (() -> Void)?
        var onDrag: ((CGFloat) -> Void)?
        var onEnd: ((CGFloat) -> Void)?
        var onContext: ((NSEvent, NSView) -> Void)?

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                TabDragGate.shared.unregister(self)
            } else {
                TabDragGate.shared.register(self)
            }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
        }

        /// `point` is in the superview's coordinates. Comparing it to `bounds` misses
        /// any handle that is not sitting at the superview origin.
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let superview, superview.isMousePoint(point, in: frame) else { return nil }
            return self
        }

        override func mouseEntered(with event: NSEvent) { onHover?(true) }
        override func mouseExited(with event: NSEvent) { onHover?(false) }

        /// Fallback when the event is delivered straight to the view. The gate's monitor
        /// normally starts the drag first and swallows this mouseDown.
        override func mouseDown(with event: NSEvent) {
            TabDragGate.shared.begin(self, with: event)
        }

        override func rightMouseDown(with event: NSEvent) {
            onContext?(event, self)
        }
    }
}

/// The title bar starts a window drag from the click itself, before a view-local monitor
/// can see the move. On macOS 27 that drag is also registered with the window server, so
/// swallowing the mouse-down does not stop it. This watches left mouse-down for the whole
/// app: a tab title reorders, and empty space in the top strip moves the window.
final class TabDragGate {
    static let shared = TabDragGate()

    private let handles = NSHashTable<TabDragHandle.HandleView>.weakObjects()
    private let buttons = NSHashTable<TitlebarButton.ButtonView>.weakObjects()
    private var downMonitor: Any?
    private var dragMonitor: Any?
    private var session: Session?
    private var didScheduleMonitorRemoval = false

    private struct Session {
        let windowNumber: Int
        let originX: CGFloat
        var lifted = false
        var pushedCursor = false
        let onDrag: ((CGFloat) -> Void)?
        let onEnd: ((CGFloat) -> Void)?
    }

    func register(_ handle: TabDragHandle.HandleView) {
        handle.identifier = TabDragHandle.HandleView.identifier
        handles.add(handle)
        installDownMonitor()
        if let window = handle.window {
            WindowDragSwizzle.install(on: window)
        }
    }

    /// Called from a window that is about to drag itself. Starts a tab reorder and refuses the window drag.
    func redirectWindowDrag(_ event: NSEvent) -> Bool {
        guard let handle = handle(for: event) else { return false }
        begin(handle, with: event)
        return true
    }

    func unregister(_ handle: TabDragHandle.HandleView) {
        handles.remove(handle)
    }

    func register(_ button: TitlebarButton.ButtonView) {
        button.identifier = TitlebarButton.ButtonView.identifier
        buttons.add(button)
        installDownMonitor()
    }

    func unregister(_ button: TitlebarButton.ButtonView) {
        buttons.remove(button)
    }

    /// True when this mouse-down is on a tab title and should reorder instead of moving the window.
    func claims(_ event: NSEvent) -> Bool {
        handle(for: event) != nil
    }

    func begin(_ handle: TabDragHandle.HandleView, with event: NSEvent) {
        guard session == nil else { return }
        // The mouse-down never reaches AppKit, so activate the window ourselves.
        handle.window?.makeKey()
        session = Session(
            windowNumber: event.windowNumber,
            originX: event.locationInWindow.x,
            onDrag: handle.onDrag,
            onEnd: handle.onEnd
        )
        installDragMonitor()
        handle.onPress?()
    }

    private func installDownMonitor() {
        guard downMonitor == nil else { return }
        downMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            guard let self else { return event }
            // Close, mute, and new-tab take the click. A window drag would keep it.
            if self.button(for: event) != nil { return event }
            if let handle = self.handle(for: event) {
                self.begin(handle, with: event)
                return nil
            }
            // A tab button (close, mute) sits beside the title. Leave that click alone.
            if self.geometricHandle(for: event) != nil { return event }
            if self.shouldMoveWindow(event) {
                guard let window = event.window ?? NSApp.window(withWindowNumber: event.windowNumber) else { return event }
                window.makeKey()
                WindowDragSwizzle.drag(window, with: event)
                return nil
            }
            return event
        }
    }

    /// Empty space in the top strip moves the window. Tabs, buttons, and the page do not.
    func shouldMoveWindow(_ event: NSEvent) -> Bool {
        guard event.type == .leftMouseDown, event.clickCount < 2, event.windowNumber != 0 else { return false }
        guard button(for: event) == nil else { return false }
        guard geometricHandle(for: event) == nil else { return false }
        guard let window = event.window ?? NSApp.window(withWindowNumber: event.windowNumber),
              WindowDragSwizzle.manages(window) else { return false }
        guard event.locationInWindow.y >= window.frame.height - TabMetrics.barHeight else { return false }
        return !blocksWindowDrag(event, in: window)
    }

    private func installDragMonitor() {
        guard dragMonitor == nil else { return }
        dragMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] event in
            self?.follow(event) ?? event
        }
    }

    private func handle(for event: NSEvent) -> TabDragHandle.HandleView? {
        guard event.type == .leftMouseDown, event.windowNumber != 0 else { return nil }
        if eventOverControl(event) { return nil }
        return geometricHandle(for: event)
    }

    private func geometricHandle(for event: NSEvent) -> TabDragHandle.HandleView? {
        guard event.windowNumber != 0 else { return nil }
        let matches = handles.allObjects.filter { view in
            guard let window = view.window, window.isVisible, window.windowNumber == event.windowNumber else { return false }
            guard !view.isHiddenOrHasHiddenAncestor, view.bounds.width > 1, view.bounds.height > 1 else { return false }
            return view.bounds.contains(view.convert(event.locationInWindow, from: nil))
        }
        return matches.max { frontness($0) < frontness($1) }
    }

    private func button(for event: NSEvent) -> TitlebarButton.ButtonView? {
        guard event.windowNumber != 0 else { return nil }
        let matches = buttons.allObjects.filter { view in
            guard view.enabled, let window = view.window, window.isVisible, window.windowNumber == event.windowNumber else { return false }
            guard !view.isHiddenOrHasHiddenAncestor, view.alphaValue > 0.01, view.bounds.width > 1, view.bounds.height > 1 else { return false }
            return view.bounds.contains(view.convert(event.locationInWindow, from: nil))
        }
        return matches.max { frontness($0) < frontness($1) }
    }

    /// Traffic lights and other buttons in the strip keep their own clicks.
    private func blocksWindowDrag(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard let theme = window.contentView?.superview else { return false }
        var view = theme.hitTest(event.locationInWindow)
        while let current = view {
            if current is TabDragHandle.HandleView { return false }
            if current is TitlebarButton.ButtonView { return true }
            if current is NSControl { return true }
            if NSStringFromClass(type(of: current)).contains("Widget") { return true }
            view = current.superview
        }
        return false
    }

    /// Close and mute are buttons sitting on the tab. A click there must not start a reorder.
    private func eventOverControl(_ event: NSEvent) -> Bool {
        let window = event.window ?? NSApp.window(withWindowNumber: event.windowNumber)
        guard let content = window?.contentView else { return false }
        let point = content.convert(event.locationInWindow, from: nil)
        guard let hit = content.hitTest(point) else { return false }
        var view: NSView? = hit
        while let current = view {
            if current is TabDragHandle.HandleView { return false }
            if current is TitlebarButton.ButtonView { return true }
            if current is NSControl { return true }
            view = current.superview
        }
        return false
    }

    private func frontness(_ view: NSView) -> Int {
        var score = 0
        var weight = 1
        var current: NSView? = view
        while let view = current, let parent = view.superview {
            score += (parent.subviews.firstIndex(of: view) ?? 0) * weight
            weight *= 64
            current = parent
        }
        return score
    }

    private func follow(_ event: NSEvent) -> NSEvent? {
        guard var session, event.windowNumber == session.windowNumber else { return event }
        let dx = event.locationInWindow.x - session.originX
        if event.type == .leftMouseUp {
            let commit = session.lifted
            let onEnd = session.onEnd
            self.session = nil
            if session.pushedCursor { NSCursor.pop() }
            if commit { onEnd?(dx) }
            scheduleMonitorRemoval()
            return nil
        }
        guard abs(dx) >= TabDrag.liftThreshold else { return nil }
        if !session.lifted {
            session.lifted = true
            NSCursor.closedHand.push()
            session.pushedCursor = true
        }
        self.session = session
        session.onDrag?(dx)
        return nil
    }

    /// Removing a monitor from inside its own callback crashes. Drop it on the next turn.
    private func scheduleMonitorRemoval() {
        guard dragMonitor != nil, !didScheduleMonitorRemoval else { return }
        didScheduleMonitorRemoval = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.didScheduleMonitorRemoval = false
            // A new drag may have started before this turn. Leave that monitor in place.
            guard self.session == nil, let monitor = self.dragMonitor else { return }
            self.dragMonitor = nil
            NSEvent.removeMonitor(monitor)
        }
    }
}

/// Where a title-bar drag should leave the window, in screen coordinates.
enum WindowMotion {
    static func origin(startOrigin: NSPoint, startMouse: NSPoint, mouse: NSPoint) -> NSPoint {
        NSPoint(x: startOrigin.x + mouse.x - startMouse.x, y: startOrigin.y + mouse.y - startMouse.y)
    }
}

/// `performWindowDrag` is one way the title bar moves the browser. On macOS 27 the
/// title bar is also a window-server drag region, and that path ignores a swallowed
/// mouse-down. Server-side dragging is turned off for browser windows. Empty space
/// in the top strip is then moved from here. A drag that still arrives on a tab title
/// reorders the tab instead.
enum WindowDragSwizzle {
    static var installed = Set<ObjectIdentifier>()
    private static var managed = NSHashTable<NSWindow>.weakObjects()
    private static var updateSwizzled = false

    static func install(on window: NSWindow) {
        managed.add(window)
        suppressServerDrag(on: window)
        swizzleServerDragUpdate()
        var cls: AnyClass? = object_getClass(window)
        while let current = cls {
            swizzle(current)
            if current == NSWindow.self { break }
            cls = class_getSuperclass(current)
        }
    }

    static func manages(_ window: NSWindow) -> Bool {
        managed.allObjects.contains { $0 === window }
    }

    /// The window-server drag rectangle. Empty after server-side dragging is turned off.
    static func serverDragFrame(of window: NSWindow) -> NSRect {
        let selector = NSSelectorFromString("_draggableFrame")
        typealias Frame = @convention(c) (AnyObject, Selector) -> NSRect
        return unsafeBitCast(window.method(for: selector), to: Frame.self)(window, selector)
    }

    /// Follow the pointer until mouse-up. `performWindowDrag` returns immediately when
    /// the window server is not allowed to drag, so the strip tracks the frame itself.
    static func drag(_ window: NSWindow, with event: NSEvent) {
        guard event.windowNumber == window.windowNumber else { return }
        suppressServerDrag(on: window)
        let start = NSEvent.mouseLocation
        let origin = window.frame.origin
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp { break }
            let now = NSEvent.mouseLocation
            window.setFrameOrigin(WindowMotion.origin(startOrigin: origin, startMouse: start, mouse: now))
        }
    }

    static func suppressServerDrag(on window: NSWindow) {
        let disable = NSSelectorFromString("_setModeDisablesServerSideDrag:")
        guard window.responds(to: disable) else { return }
        typealias Disable = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(window.method(for: disable), to: Disable.self)(window, disable, true)
        let reset = NSSelectorFromString("_resetDragMargins")
        if window.responds(to: reset) { window.perform(reset) }
    }

    /// AppKit rebuilds the server drag region on resize. Turn it back off for our windows.
    private static func swizzleServerDragUpdate() {
        guard !updateSwizzled else { return }
        updateSwizzled = true
        let selector = NSSelectorFromString("_updateWindowCanServerSideDrag")
        guard let method = class_getInstanceMethod(NSWindow.self, selector) else { return }
        let original = method_getImplementation(method)
        let block: @convention(block) (NSWindow) -> Void = { window in
            typealias Update = @convention(c) (AnyObject, Selector) -> Void
            unsafeBitCast(original, to: Update.self)(window, selector)
            if manages(window) { suppressServerDrag(on: window) }
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }

    private static func swizzle(_ cls: AnyClass) {
        guard installed.insert(ObjectIdentifier(cls)).inserted else { return }
        let selector = NSSelectorFromString("performWindowDragWithEvent:")
        var count: UInt32 = 0
        guard let list = class_copyMethodList(cls, &count) else { return }
        defer { free(UnsafeMutableRawPointer(list)) }
        var method: Method?
        for index in 0..<Int(count) where method_getName(list[index]) == selector {
            method = list[index]
        }
        guard let method else { return }
        let original = method_getImplementation(method)
        let block: @convention(block) (NSWindow, NSEvent) -> Void = { window, event in
            if TabDragGate.shared.redirectWindowDrag(event) { return }
            typealias Drag = @convention(c) (AnyObject, Selector, NSEvent) -> Void
            unsafeBitCast(original, to: Drag.self)(window, selector, event)
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }
}

/// Holds a menu action for the life of the menu. `NSMenuItem.target` does not retain.
private final class MenuAction: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire(_ sender: Any?) { run() }
}

private func menuItem(_ title: String, _ run: @escaping () -> Void) -> NSMenuItem {
    let action = MenuAction(run)
    let item = NSMenuItem(title: title, action: #selector(MenuAction.fire(_:)), keyEquivalent: "")
    item.target = action
    item.representedObject = action
    return item
}

private struct TabIcon: View {
    @ObservedObject var tab: BrowserTab

    var body: some View {
        Group {
            if tab.isLoading && tab.favicon == nil {
                ProgressView().controlSize(.mini).scaleEffect(0.8)
            } else if let icon = tab.favicon {
                Image(nsImage: icon).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .clipShape(Rectangle())
            } else if GrokLink.isGrok(tab.displayURL) {
                Image(systemName: "sparkle").foregroundStyle(Theme.glowDiagonal)
                    .font(.system(size: 11, weight: .semibold))
            } else {
                Image(systemName: "globe").foregroundStyle(Theme.textTertiary)
                    .font(.system(size: 11))
            }
        }
        .frame(width: 15, height: 15)
    }
}
