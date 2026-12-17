import AppKit
import ObjectiveC
import SwiftUI

// AppKit pieces for the tab strip, split out of TabBarView.swift: buttons and drag handles that
// are real NSViews (so the title bar's window drag doesn't eat their clicks), and the app-wide
// mouse gate and swizzle that decide whether a drag in the strip moves a tab or the window.

/// Close, mute, and new-tab. A SwiftUI button in the title strip is not an `NSControl`,
/// so the window-drag monitor treated it as empty space and kept the first click.
struct TitlebarButton: NSViewRepresentable {
    var help: String = ""
    var enabled: Bool = true
    var onHover: (Bool) -> Void = { _ in }
    /// Right-click, for buttons with a menu (a tab group's chip).
    var onRightClick: ((NSEvent, NSView) -> Void)? = nil
    /// True while the mouse is down inside the button, for a pressed look.
    var onPressChange: (Bool) -> Void = { _ in }
    var action: () -> Void

    func makeNSView(context: Context) -> ButtonView {
        let view = ButtonView()
        view.onRightClick = onRightClick
        view.onPressChange = onPressChange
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
        view.onRightClick = onRightClick
        view.onPressChange = onPressChange
        view.action = action
        TabDragGate.shared.register(view)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ButtonView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height,
              width > 1, height > 1, width < 220, height < 80 else { return nil }
        return CGSize(width: width, height: height)
    }

    final class ButtonView: NSView {
        static let identifier = NSUserInterfaceItemIdentifier("TitlebarButton")
        var onHover: ((Bool) -> Void)?
        var onRightClick: ((NSEvent, NSView) -> Void)?
        var onPressChange: ((Bool) -> Void)?
        var action: (() -> Void)?
        var enabled = true {
            didSet { if enabled != oldValue { TitlebarDragExclusion.invalidate(window) } }
        }
        private var armed = false

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            TitlebarDragExclusion.invalidate(window)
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

        /// AppKit's hook for carving a view out of the title-bar drag region (see `TitlebarDragExclusion`).
        @objc func _opaqueRectForWindowMoveWhenInTitlebar() -> NSRect { enabled ? bounds : .zero }
        override func setFrameOrigin(_ newOrigin: NSPoint) { super.setFrameOrigin(newOrigin); TitlebarDragExclusion.invalidate(window) }
        override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); TitlebarDragExclusion.invalidate(window) }
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { TitlebarDragExclusion.invalidate(window) }
            super.viewWillMove(toWindow: newWindow)
        }
        override func viewDidHide() { super.viewDidHide(); TitlebarDragExclusion.invalidate(window) }
        override func viewDidUnhide() { super.viewDidUnhide(); TitlebarDragExclusion.invalidate(window) }

        override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control), let onRightClick { onRightClick(event, self); return }
            armed = enabled
            if armed { onPressChange?(true) }
        }

        /// Dragging off the button lifts the pressed look, and back on restores it, as AppKit buttons do.
        override func mouseDragged(with event: NSEvent) {
            guard armed else { return }
            onPressChange?(bounds.contains(convert(event.locationInWindow, from: nil)))
        }

        override func rightMouseDown(with event: NSEvent) {
            if let onRightClick { onRightClick(event, self) } else { super.rightMouseDown(with: event) }
        }

        override func mouseUp(with event: NSEvent) {
            guard armed else { return }
            armed = false
            onPressChange?(false)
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
    var tabID: UUID
    var onHover: (Bool) -> Void
    var onPress: () -> Void
    var onDragEvent: (TabDragEvent) -> Void
    var onContext: (NSEvent, NSView) -> Void
    /// A middle-click on the tab. The side rail closes the tab; the strip leaves it unset.
    var onMiddleClick: (() -> Void)? = nil

    func makeNSView(context: Context) -> HandleView {
        let view = HandleView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: HandleView, context: Context) {
        view.tabID = tabID
        view.onHover = onHover
        view.onPress = onPress
        view.onDragEvent = onDragEvent
        view.onContext = onContext
        view.onMiddleClick = onMiddleClick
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
        var tabID: UUID?
        var onHover: ((Bool) -> Void)?
        var onPress: (() -> Void)?
        var onDragEvent: ((TabDragEvent) -> Void)?
        var onContext: ((NSEvent, NSView) -> Void)?
        var onMiddleClick: (() -> Void)?

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            TitlebarDragExclusion.invalidate(window)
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

        /// AppKit's hook for carving a view out of the title-bar drag region (see `TitlebarDragExclusion`).
        @objc func _opaqueRectForWindowMoveWhenInTitlebar() -> NSRect { bounds }
        override func setFrameOrigin(_ newOrigin: NSPoint) { super.setFrameOrigin(newOrigin); TitlebarDragExclusion.invalidate(window) }
        override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); TitlebarDragExclusion.invalidate(window) }
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { TitlebarDragExclusion.invalidate(window) }
            super.viewWillMove(toWindow: newWindow)
        }
        override func viewDidHide() { super.viewDidHide(); TitlebarDragExclusion.invalidate(window) }
        override func viewDidUnhide() { super.viewDidUnhide(); TitlebarDragExclusion.invalidate(window) }

        /// Fallback when the event is delivered straight to the view. The gate's monitor
        /// normally starts the drag first and swallows this mouseDown.
        override func mouseDown(with event: NSEvent) {
            TabDragGate.shared.begin(self, with: event)
        }

        override func rightMouseDown(with event: NSEvent) {
            onContext?(event, self)
        }

        override func otherMouseUp(with event: NSEvent) {
            guard event.buttonNumber == 2, let onMiddleClick,
                  bounds.contains(convert(event.locationInWindow, from: nil)) else {
                return super.otherMouseUp(with: event)
            }
            onMiddleClick()
        }
    }
}

/// The title bar starts a window drag from the click itself, before a view-local monitor
/// can see the move. This watches left mouse-down for the whole app: a tab title reorders,
/// empty space in the top strip moves the window natively, a double-click there zooms or
/// minimizes, and the resize border is left to AppKit.
final class TabDragGate {
    static let shared = TabDragGate()

    private let handles = NSHashTable<TabDragHandle.HandleView>.weakObjects()
    private let buttons = NSHashTable<TitlebarButton.ButtonView>.weakObjects()
    private var downMonitor: Any?
    private var dragMonitor: Any?
    private var session: Session?
    private var didScheduleMonitorRemoval = false

    private var keyMonitor: Any?
    /// Windows that show their tabs in the side rail, with the rail's width. There the title-bar
    /// band moves the window only over the rail (and the thin gap above the page frame); the
    /// toolbar beside the rail keeps its clicks and starts window drags itself.
    private let railWidths = NSMapTable<NSWindow, NSNumber>.weakToStrongObjects()

    private struct Session {
        let windowNumber: Int
        /// Pointer at mouse-down, in screen coordinates. Screen space keeps the math right
        /// while the window itself moves under the pointer (a single tab drags its window).
        let origin: NSPoint
        /// Pointer offset from the tab's top-left corner.
        let grab: NSPoint
        var lifted = false
        var pushedCursor = false
        let onEvent: ((TabDragEvent) -> Void)?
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

    /// Marks `window` as showing the side rail `width` points wide, or the top strip (nil).
    func setRailWidth(_ width: CGFloat?, for window: NSWindow) {
        if let width {
            railWidths.setObject(NSNumber(value: Double(width)), forKey: window)
        } else {
            railWidths.removeObject(forKey: window)
        }
        installDownMonitor()
    }

    /// The side rail's width in `window`, or nil while the window shows the top strip.
    func railWidth(in window: NSWindow) -> CGFloat? {
        railWidths.object(forKey: window).map { CGFloat($0.doubleValue) }
    }

    /// True when this mouse-down is on a tab title and should reorder instead of moving the window.
    func claims(_ event: NSEvent) -> Bool {
        handle(for: event) != nil
    }

    func begin(_ handle: TabDragHandle.HandleView, with event: NSEvent) {
        guard session == nil else { return }
        let window = handle.window ?? event.window ?? NSApp.window(withWindowNumber: event.windowNumber)
        // The mouse-down never reaches AppKit, so activate the window ourselves.
        window?.makeKey()
        let local = handle.convert(event.locationInWindow, from: nil)
        let grab = NSPoint(x: local.x, y: handle.isFlipped ? local.y : handle.bounds.height - local.y)
        session = Session(
            windowNumber: event.windowNumber,
            origin: window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation,
            grab: grab,
            onEvent: handle.onDragEvent
        )
        installDragMonitor()
        handle.onPress?()
    }

    /// Screen rectangles of the tab titles in `window`, keyed by tab. Each starts at its tab's leading edge.
    func stripSlots(in window: NSWindow) -> [UUID: NSRect] {
        var slots: [UUID: NSRect] = [:]
        for view in handles.allObjects where view.window === window {
            guard let id = view.tabID, !view.isHiddenOrHasHiddenAncestor else { continue }
            slots[id] = window.convertToScreen(view.convert(view.bounds, to: nil))
        }
        return slots
    }

    private func installDownMonitor() {
        guard downMonitor == nil else { return }
        downMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            guard let self else { return event }
            // The window's resize edges and corners belong to AppKit, even where they overlap the strip.
            if self.inResizeZone(event) { return event }
            // Close, mute, and new-tab take the click. A window drag would keep it.
            if self.button(for: event) != nil { return event }
            if self.isStripDoubleClick(event) {
                guard let window = event.window ?? NSApp.window(withWindowNumber: event.windowNumber) else { return event }
                WindowTitlebarAction.perform(on: window)
                return nil
            }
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
        guard event.clickCount < 2 else { return false }
        return isEmptyStrip(event)
    }

    /// A double-click on empty strip space zooms or minimizes, per the system setting.
    func isStripDoubleClick(_ event: NSEvent) -> Bool {
        event.clickCount == 2 && isEmptyStrip(event)
    }

    private func isEmptyStrip(_ event: NSEvent) -> Bool {
        guard event.type == .leftMouseDown, event.windowNumber != 0 else { return false }
        guard !inResizeZone(event) else { return false }
        guard button(for: event) == nil else { return false }
        guard geometricHandle(for: event) == nil else { return false }
        guard let window = event.window ?? NSApp.window(withWindowNumber: event.windowNumber),
              WindowDragSwizzle.manages(window) else { return false }
        let point = event.locationInWindow
        guard point.y >= window.frame.height - TabMetrics.barHeight, point.y <= window.frame.height else { return false }
        if let rail = railWidth(in: window),
           !TabRailMetrics.isWindowDragBand(point, windowSize: window.frame.size, railWidth: rail) { return false }
        return !blocksWindowDrag(event, in: window)
    }

    /// True when the click lands on the window's resize border, where AppKit must see it.
    func inResizeZone(_ event: NSEvent) -> Bool {
        guard event.type == .leftMouseDown, event.windowNumber != 0,
              let window = event.window ?? NSApp.window(withWindowNumber: event.windowNumber),
              WindowDragSwizzle.manages(window) else { return false }
        let resizable = window.styleMask.contains(.resizable) && !window.styleMask.contains(.fullScreen)
        return WindowResizeZone.contains(event.locationInWindow, in: window.frame.size, resizable: resizable)
    }

    private func installDragMonitor() {
        if dragMonitor == nil {
            dragMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] event in
                self?.follow(event) ?? event
            }
        }
        if keyMonitor == nil {
            // Escape puts a lifted tab back where it was.
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
                guard let self, event.keyCode == 53, let session = self.session, session.lifted else { return event }
                self.finish(session, phase: .cancelled, at: NSEvent.mouseLocation)
                return nil
            }
        }
    }

    private func handle(for event: NSEvent) -> TabDragHandle.HandleView? {
        guard event.type == .leftMouseDown, event.windowNumber != 0 else { return nil }
        if inResizeZone(event) { return nil }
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
        guard let session, event.windowNumber == session.windowNumber else { return event }
        let window = event.window ?? NSApp.window(withWindowNumber: session.windowNumber)
        let point = window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
        if event.type == .leftMouseUp {
            finish(session, phase: session.lifted ? .ended : nil, at: point)
            return nil
        }
        let dx = point.x - session.origin.x
        let dy = point.y - session.origin.y
        if !session.lifted {
            guard hypot(dx, dy) >= TabDrag.liftThreshold else { return nil }
            self.session?.lifted = true
            NSCursor.closedHand.push()
            self.session?.pushedCursor = true
            session.onEvent?(TabDragEvent(phase: .lifted, point: point, origin: session.origin, grab: session.grab, window: window))
            return nil
        }
        session.onEvent?(TabDragEvent(phase: .moved, point: point, origin: session.origin, grab: session.grab, window: window))
        return nil
    }

    /// Ends the press. A press that never lifted was a plain click and reports nothing.
    private func finish(_ ended: Session, phase: TabDragEvent.Phase?, at point: NSPoint) {
        session = nil
        if ended.pushedCursor { NSCursor.pop() }
        scheduleMonitorRemoval()
        guard let phase else { return }
        let window = NSApp.window(withWindowNumber: ended.windowNumber)
        ended.onEvent?(TabDragEvent(phase: phase, point: point, origin: ended.origin, grab: ended.grab, window: window))
    }

    /// Removing a monitor from inside its own callback crashes. Drop it on the next turn.
    private func scheduleMonitorRemoval() {
        guard dragMonitor != nil || keyMonitor != nil, !didScheduleMonitorRemoval else { return }
        didScheduleMonitorRemoval = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.didScheduleMonitorRemoval = false
            // A new drag may have started before this turn. Leave those monitors in place.
            guard self.session == nil else { return }
            if let monitor = self.dragMonitor { NSEvent.removeMonitor(monitor) }
            if let monitor = self.keyMonitor { NSEvent.removeMonitor(monitor) }
            self.dragMonitor = nil
            self.keyMonitor = nil
        }
    }
}

/// One step of a tab drag, in screen coordinates.
struct TabDragEvent {
    enum Phase { case lifted, moved, ended, cancelled }
    let phase: Phase
    let point: NSPoint
    /// Where the press started.
    let origin: NSPoint
    /// Pointer offset from the tab's top-left corner.
    let grab: NSPoint
    let window: NSWindow?
}

/// The band along the window border where a click resizes. The strip's window drag
/// covers the top edge, so it has to step aside here or the top can't be resized.
enum WindowResizeZone {
    /// Depth of the resize band inside the top, left, and right edges.
    static let edge: CGFloat = 5
    /// Size of the square at each top corner that resizes diagonally.
    static let corner: CGFloat = 12

    /// `point` is in window coordinates (origin bottom-left).
    static func contains(_ point: NSPoint, in size: NSSize, resizable: Bool) -> Bool {
        guard resizable else { return false }
        // AppKit's resize margin reaches a few points outside the frame.
        if point.x < 0 || point.y < 0 || point.x > size.width || point.y > size.height { return true }
        let fromTop = size.height - point.y
        if fromTop <= edge || point.x <= edge || size.width - point.x <= edge { return true }
        if fromTop <= corner && (point.x <= corner || size.width - point.x <= corner) { return true }
        return false
    }
}

/// What a double-click on the title bar does, per System Settings ▸ Desktop & Dock.
enum WindowTitlebarAction {
    static func perform(on window: NSWindow) {
        let defaults = UserDefaults.standard
        switch defaults.string(forKey: "AppleActionOnDoubleClick") {
        case "Minimize": window.performMiniaturize(nil)
        case "None": break
        case nil where defaults.bool(forKey: "AppleMiniaturizeOnDoubleClick"): window.performMiniaturize(nil)
        default:
            // "Fill" fills the screen the way the system title bar does. "Maximize" is the classic zoom.
            let snaps = NSSelectorFromString("_shouldSnapSizeOnDoubleClick")
            let fill = NSSelectorFromString("_zoomFill:")
            if window.responds(to: snaps), window.responds(to: fill), flag(window, snaps) {
                window.perform(fill, with: nil)
            } else {
                window.performZoom(nil)
            }
        }
    }

    private static func flag(_ window: NSWindow, _ selector: Selector) -> Bool {
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(window.method(for: selector), to: Getter.self)(window, selector)
    }
}

/// Window dragging stays native. SwiftUI keeps its content out of the window server's
/// title-bar drag region, so the strip never drags by itself. A press on empty strip
/// space is handed to `performDrag(with:)` instead, which is the system drag, with edge
/// tiling, snapping, and the menu-bar limit. A drag AppKit still starts on a tab title
/// is turned into a tab reorder.
enum WindowDragSwizzle {
    static var installed = Set<ObjectIdentifier>()
    private static var managed = NSHashTable<NSWindow>.weakObjects()

    static func install(on window: NSWindow) {
        managed.add(window)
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

    /// The window-server drag rectangle (the native title bar band), in window coordinates.
    static func serverDragFrame(of window: NSWindow) -> NSRect {
        let selector = NSSelectorFromString("_draggableFrame")
        guard window.responds(to: selector) else { return .zero }
        typealias Frame = @convention(c) (AnyObject, Selector) -> NSRect
        return unsafeBitCast(window.method(for: selector), to: Frame.self)(window, selector)
    }

    /// Browser windows are not movable by the window server. Left movable, it drags the whole
    /// title band from the mouse-down itself, before the app sees the click, so a press on a
    /// tab moved the window instead of the tab. Window moves are started here instead.
    static func lockServerDrag(_ window: NSWindow) {
        guard !unlocked.contains(window) else { return }
        window.isMovable = false
    }

    /// Windows whose server drag is open for the empty-strip drag in progress.
    private static var unlocked = NSHashTable<NSWindow>.weakObjects()

    /// Hand the drag to the system, which tracks it until mouse-up, with tiling and snapping.
    /// The window is movable only while that drag runs.
    static func drag(_ window: NSWindow, with event: NSEvent) {
        guard event.windowNumber == window.windowNumber else { return }
        let locked = !window.isMovable
        if locked {
            unlocked.add(window)
            window.isMovable = true
        }
        window.performDrag(with: event)
        if locked { relockWhenReleased(window) }
    }

    /// The system drag may outlive `performDrag`. Lock again once the button is up.
    private static func relockWhenReleased(_ window: NSWindow) {
        if NSEvent.pressedMouseButtons & 1 == 0 {
            unlocked.remove(window)
            window.isMovable = false
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { relockWhenReleased(window) }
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

/// Keeps a strip view out of the window server's title-bar drag region, the way AppKit
/// does for an `NSControl`. SwiftUI already blocks the strip's content today. This keeps
/// tab titles and buttons safe if that ever changes.
enum TitlebarDragExclusion {
    /// Ask AppKit to rebuild the window's drag region.
    static func invalidate(_ window: NSWindow?) {
        guard let window else { return }
        let post = NSSelectorFromString("_postWindowNeedsToResetDragMargins")
        if window.responds(to: post) { window.perform(post) }
    }
}
