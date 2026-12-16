import AppKit
import WebKit

/// Keeps a page in element fullscreen (a video's own fullscreen, YouTube, Prime Video) clickable
/// after Groyp Surfer loses focus and gets it back.
///
/// WebKit's fullscreen window can come back from an app switch in a state AppKit does not fix by
/// itself: `NSApp.keyWindow` still names it, but the window is not key. A click on a window that
/// is not key only tries to make it key, and `makeKey()` does nothing on the window AppKit already
/// lists as key, so every click is swallowed: play and the exit-fullscreen button go dead. Clicking
/// the title bar fixed it because focus moved to another window and back. This does that move for
/// the click, so the click that follows lands in the page.
@MainActor
enum FullscreenFocus {
    private static var monitor: Any?
    private static var activation: NSObjectProtocol?

    static func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { event in
            if let window = event.window {
                MainActor.assumeIsolated { restoreKey(window) }
            }
            return event
        }
        activation = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                            object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if let window = NSApp.keyWindow { restoreKey(window) }
            }
        }
    }

    /// Makes `window` key again when it holds a page in fullscreen and is not key while Groyp Surfer is active.
    static func restoreKey(_ window: NSWindow) {
        guard NSApp.isActive, !window.isKeyWindow, window.canBecomeKey, holdsFullscreenPage(window) else { return }
        window.makeKey()
        if window.isKeyWindow { return }
        // AppKit still lists it as the key window, so it ignored that. Hand focus to another window and back.
        let other = NSApp.mainWindow.flatMap { $0 === window ? nil : $0 }
            ?? NSApp.windows.first { $0 !== window && $0.isVisible && $0.canBecomeKey && $0.parent == nil }
        guard let other else { return }
        other.makeKey()
        window.makeKey()
    }

    private static func holdsFullscreenPage(_ window: NSWindow) -> Bool {
        guard window.styleMask.contains(.fullScreen), let content = window.contentView else { return false }
        return webView(in: content, depth: 0)?.fullscreenState == .inFullscreen
    }

    private static func webView(in view: NSView, depth: Int) -> WKWebView? {
        if let web = view as? WKWebView { return web }
        guard depth < 6 else { return nil }
        for subview in view.subviews {
            if let web = webView(in: subview, depth: depth + 1) { return web }
        }
        return nil
    }
}
