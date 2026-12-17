import SwiftUI
import AppKit

/// Which edge of the anchor a popup lines up with, as Chrome's menus do: the ⋮ menu's right edge
/// sits under the button's right edge; the site info panel's left edge under the lock.
enum PopupAlignment {
    case leading, trailing
}

/// Whether a popup drops below its anchor (menus) or rises above it (pickers in the assistant composer).
enum PopupEdge {
    case below, above
}

extension View {
    /// Shows `content` as a square-cornered panel dropped from this view, without an arrow, kept inside
    /// the browser window. Replaces `.popover`: a click outside, Esc, or a click on the anchor closes it.
    func windowPopup<Content: View>(isPresented: Binding<Bool>, alignment: PopupAlignment = .trailing,
                                    edge: PopupEdge = .below,
                                    @ViewBuilder content: @escaping () -> Content) -> some View {
        background(PopupAnchor(isPresented: isPresented, alignment: alignment, edge: edge, content: content))
    }
}

/// Inset kept between a popup and the window's edges, and the gap under the anchor.
private enum PopupMetrics {
    static let windowInset: CGFloat = 8
    static let gap: CGFloat = 4
}

private struct PopupAnchor<Content: View>: NSViewRepresentable {
    @Binding var isPresented: Bool
    let alignment: PopupAlignment
    let edge: PopupEdge
    let content: () -> Content

    func makeCoordinator() -> PopupController { PopupController() }

    func makeNSView(context: Context) -> NSView {
        let view = AnchorView()
        context.coordinator.anchor = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        let controller = context.coordinator
        controller.alignment = alignment
        controller.edge = edge
        controller.onDismiss = { isPresented = false }
        if !isPresented {
            controller.suppressed = false
            controller.close()
        } else if !controller.suppressed {
            controller.show(PopupSurface(content: content()) { [weak controller] _ in controller?.contentResized() })
        }
    }

    static func dismantleNSView(_ view: NSView, coordinator: PopupController) {
        coordinator.close()
    }
}

private final class AnchorView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The popup's look: a slightly raised surface (a step above the black window in dark mode) with a
/// hairline border, cornered by the theme. The panel window draws the soft shadow.
private struct PopupSurface<Content: View>: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    let content: Content
    let onSize: (CGSize) -> Void

    var body: some View {
        content
            .background(theme.surface.overlay(Color.white.opacity(colorScheme == .dark ? 0.045 : 0)))
            .clipShape(theme.panelShape)
            .overlay(theme.panelShape.strokeBorder(theme.strokeStrong, lineWidth: 1))
            .fixedSize()
            .background(GeometryReader { geo in
                Color.clear
                    .onAppear { onSize(geo.size) }
                    .onChange(of: geo.size) { _, size in onSize(size) }
            })
    }
}

/// A borderless child window that can take key focus, so fields inside a popup can be typed into.
private final class PopupPanel: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

final class PopupController: NSObject, NSWindowDelegate {
    fileprivate weak var anchor: NSView?
    var alignment: PopupAlignment = .trailing
    var edge: PopupEdge = .below
    var onDismiss: (() -> Void)?
    /// Set when the popup closes itself, until the owner's binding catches up and reads false.
    /// Without it, a view update that lands first would reopen the popup.
    var suppressed = false

    private var panel: PopupPanel?
    private var host: NSHostingView<AnyView>?
    /// The parent window's theme, while the popup is open.
    private var theme: ThemeManager?
    private var monitor: Any?
    private var keyMonitor: Any?
    /// Only one popup is open at a time, as with Chrome's bubbles and menus.
    private static weak var current: PopupController?
    private var observers: [NSObjectProtocol] = []

    func show<V: View>(_ view: V) {
        if let host, let theme {
            host.rootView = AnyView(ThemedRoot(manager: theme) { view })
            reposition()
            return
        }
        guard let anchor, let parent = anchor.window else {
            // Not in a window yet; try again once SwiftUI has placed the anchor.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.anchor?.window != nil, self.panel == nil else { return }
                self.show(view)
            }
            return
        }
        if let other = Self.current, other !== self { other.dismiss() }
        Self.current = self
        // The popup is its own window, outside the parent's view tree: hand it the parent's theme.
        let theme = ThemeManager.forWindow(parent)
        self.theme = theme
        let host = NSHostingView(rootView: AnyView(ThemedRoot(manager: theme) { view }))
        host.sizingOptions = [.intrinsicContentSize]
        let panel = PopupPanel(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        panel.contentView = host
        // And the parent's light or dark mode.
        panel.appearance = parent.appearance
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow
        panel.level = parent.level
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.dismiss() }
        self.panel = panel
        self.host = host

        reposition()
        parent.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        installMonitors(parent: parent)
    }

    func close() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if Self.current === self { Self.current = nil }
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard let panel else { return }
        self.panel = nil
        host = nil
        theme = nil
        let parent = panel.parent
        parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        if parent?.isVisible == true, NSApp.keyWindow == nil || NSApp.keyWindow === panel {
            parent?.makeKey()
        }
    }

    /// Closes the popup and tells the owner, as a click outside a transient popover does.
    private func dismiss() {
        guard panel != nil else { return }
        suppressed = true
        close()
        onDismiss?()
    }

    /// Drops the panel from the anchor and keeps it inside the parent window's frame.
    private func reposition() {
        guard let panel, let host, let anchor, let parent = anchor.window else { return }
        let size = host.fittingSize
        let anchorRect = parent.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let bounds = parent.frame.insetBy(dx: PopupMetrics.windowInset, dy: PopupMetrics.windowInset)

        var x = alignment == .trailing ? anchorRect.maxX - size.width : anchorRect.minX
        x = min(x, bounds.maxX - size.width)
        x = max(x, bounds.minX)
        if edge == .above {
            let bottom = anchorRect.maxY + PopupMetrics.gap
            let height = min(size.height, bounds.maxY - bottom)
            panel.setFrame(NSRect(x: x, y: bottom, width: size.width, height: max(height, 1)), display: true)
            return
        }
        let top = anchorRect.minY - PopupMetrics.gap
        var y = top - size.height
        y = max(y, bounds.minY)
        let height = min(size.height, top - y)
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: max(height, 1)), display: true)
    }

    private func installMonitors(parent: NSWindow) {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] event in
            guard let self, let panel = self.panel else { return event }
            if event.window === panel { return event }
            // A click on the anchor closes the popup and stops there, so its button doesn't reopen it.
            if let anchor = self.anchor, event.window === anchor.window {
                let point = anchor.convert(event.locationInWindow, from: nil)
                if anchor.bounds.contains(point) {
                    self.dismiss()
                    return nil
                }
            }
            self.dismiss()
            return event
        }
        // Esc closes the popup even while a field inside it has focus.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel, event.keyCode == 53, event.window === panel else { return event }
            self.dismiss()
            return nil
        }
        let center = NotificationCenter.default
        for name in [NSWindow.didResizeNotification, NSWindow.willCloseNotification,
                     NSWindow.didMiniaturizeNotification, NSWindow.didEnterFullScreenNotification,
                     NSWindow.didExitFullScreenNotification] {
            observers.append(center.addObserver(forName: name, object: parent, queue: .main) { [weak self] _ in
                self?.dismiss()
            })
        }
        observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil,
                                            queue: .main) { [weak self] _ in self?.dismiss() })
    }

    /// The content changed size (the ⋮ menu paging into Bookmarks): keep the top edge under the anchor.
    func contentResized() {
        DispatchQueue.main.async { [weak self] in self?.resizeToFit() }
    }

    private func resizeToFit() {
        guard let host, let panel else { return }
        let size = host.fittingSize
        if abs(size.width - panel.frame.width) > 0.5 || abs(size.height - panel.frame.height) > 0.5 {
            reposition()
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        // Focus left for another window of this app (not the parent, whose clicks the monitor handles).
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, !panel.isKeyWindow else { return }
            if let key = NSApp.keyWindow, key !== panel.parent, key.parent !== panel { self.dismiss() }
        }
    }
}
