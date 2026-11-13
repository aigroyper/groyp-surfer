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
