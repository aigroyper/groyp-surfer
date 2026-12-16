import AppKit
import WebKit

/// An extension's toolbar popup, shown as Groyp Surfer's other toolbar popups are: a square-cornered
/// panel without an arrow, dropped from the button and kept inside the window. WebKit's own
/// `popupPopover` has an arrow, so the popup's web view is hosted here instead.
@available(macOS 15.4, *)
@MainActor
final class ExtensionPopup: NSObject, NSWindowDelegate {
    static let shared = ExtensionPopup()

    /// Chrome's limits for an extension popup.
    static let minSize = CGSize(width: 25, height: 25)
    static let maxSize = CGSize(width: 800, height: 600)

    private var panel: PopupWindow?
    private var action: WKWebExtension.Action?
    private weak var parent: NSWindow?
    private var anchor: NSRect = .zero
    private var sizeTimer: Timer?
    private var mouseMonitor: Any?
    private var resignObserver: NSObjectProtocol?

    private final class PopupWindow: NSPanel {
        var onCancel: (() -> Void)?
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
        override func cancelOperation(_ sender: Any?) { onCancel?() }
    }

    var isOpen: Bool { panel != nil }
    /// The open popup's page, for DEBUG automation.
    var webView: WKWebView? { panel == nil ? nil : action?.popupWebView }
    var frameDescription: String {
        guard let panel, let parent else { return "none" }
        let f = panel.frame, w = parent.frame
        return "x=\(Int(f.minX - w.minX)) top=\(Int(w.maxY - f.maxY)) w=\(Int(f.width)) h=\(Int(f.height))"
    }

    func present(_ action: WKWebExtension.Action, in window: NSWindow) {
        close()
        guard let webView = action.popupWebView else { return }
        self.action = action
        parent = window
        let theme = ThemeManager.forWindow(window).tokens
        if let last = ExtensionHub.shared.lastAnchor, last.window === window {
            anchor = last.rect
        } else {
            // A keyboard command or a script opened it: drop from the window's top-right corner.
            let content = window.contentView?.bounds ?? .zero
            anchor = NSRect(x: content.maxX - 80, y: content.maxY - theme.toolbarHeight - 30, width: 28, height: 28)
        }

        let panel = PopupWindow(contentRect: NSRect(origin: .zero, size: CGSize(width: 320, height: 200)),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hasShadow = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.onCancel = { [weak self] in self?.close() }
        panel.delegate = self

        let frame = NSView(frame: NSRect(origin: .zero, size: CGSize(width: 320, height: 200)))
        frame.wantsLayer = true
        frame.layer?.backgroundColor = NSColor(theme.surface).cgColor
        frame.layer?.borderColor = NSColor(theme.strokeStrong).cgColor
        frame.layer?.borderWidth = 1
        frame.layer?.cornerRadius = theme.radius.panel
        frame.layer?.masksToBounds = true
        // Inside the 1-point border, following the panel's size.
        webView.removeFromSuperview()
        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.autoresizingMask = [.width, .height]
        webView.frame = frame.bounds.insetBy(dx: 1, dy: 1)
        frame.addSubview(webView)
        panel.contentView = frame
        self.panel = panel

        window.addChildWindow(panel, ordered: .above)
        resize(to: CGSize(width: 320, height: 200))
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(webView)

        // WebKit's action web view reports the page's size as its intrinsic size; follow it.
        sizeTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.followContentSize() }
        }
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let panel = self.panel else { return event }
            if event.window !== panel { self.close() }
            return event
        }
        resignObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    private func followContentSize() {
        guard let webView = action?.popupWebView else { return close() }
        let size = webView.intrinsicContentSize
        if size.width > 0, size.height > 0, size.width != NSView.noIntrinsicMetric, size.height != NSView.noIntrinsicMetric {
            resize(to: size)
            return
        }
        // No intrinsic size: ask the page how big it wants to be.
        let script = "[Math.ceil(document.documentElement.scrollWidth), Math.ceil(document.documentElement.scrollHeight)]"
        webView.evaluateJavaScript(script) { [weak self] result, _ in
            MainActor.assumeIsolated {
                guard let pair = result as? [NSNumber], pair.count == 2 else { return }
                self?.resize(to: CGSize(width: pair[0].doubleValue, height: pair[1].doubleValue))
            }
        }
    }

    private func resize(to content: CGSize) {
        guard let panel, let parent else { return }
        let size = CGSize(width: min(max(content.width, Self.minSize.width), Self.maxSize.width) + 2,
                          height: min(max(content.height, Self.minSize.height), Self.maxSize.height) + 2)
        // Right edge under the button's right edge, 4 points below it, inside the window by 8.
        let anchorOnScreen = parent.convertToScreen(anchor)
        let bounds = parent.frame.insetBy(dx: 8, dy: 8)
        var x = anchorOnScreen.maxX - size.width
        x = min(max(x, bounds.minX), bounds.maxX - size.width)
        var y = anchorOnScreen.minY - 4 - size.height
        y = max(y, bounds.minY)
        let frame = NSRect(x: x, y: y, width: size.width, height: size.height).integral
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    func close() {
        sizeTimer?.invalidate()
        sizeTimer = nil
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        mouseMonitor = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        guard let panel else { return }
        self.panel = nil
        let action = self.action
        self.action = nil
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        action?.popupWebView?.removeFromSuperview()
        action?.closePopup()
        parent?.makeKey()
    }

    nonisolated func windowDidResignKey(_ notification: Notification) {
        MainActor.assumeIsolated {
            // A click in the page or another window closes the popup, as in Chrome. Sheets the
            // popup itself opens (a permission prompt) keep it.
            guard let panel, panel.attachedSheet == nil, NSApp.modalWindow == nil else { return }
            close()
        }
    }
}
