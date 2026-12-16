import AppKit

/// How big a browser window opens. A window with no saved frame fills most of the screen,
/// as Comet and Chrome do on first launch; once the person moves or resizes one, that frame is
/// saved for its profile and the next window opens there.
///
/// Groyp Surfer saves frames itself instead of using `setFrameAutosaveName`: SwiftUI's WindowGroup
/// keeps its own autosave name (`browser-AppWindow-N`) and restores whatever the last window of
/// any run left there, including a small test-host window, which is how windows came to open at 800×500.
@MainActor
enum WindowSizing {
    /// Tests and DEBUG automation open windows too; they must not change the saved size.
    static let persists = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
        && !ProcessInfo.processInfo.arguments.contains("-NGAutomation")

    /// The key a profile's frame is saved under. The `Browser` infix is new: frames saved under
    /// the old `ParallaxWindow-<profile>` key were often a stale 800×500, so they are left behind.
    static func autosaveName(for profile: BrowserProfile) -> String {
        "ParallaxBrowserWindow-\(profile.rawValue)"
    }

    /// True when AppKit has a frame saved under `name`.
    static func hasSavedFrame(named name: String, defaults: UserDefaults = .standard) -> Bool {
        defaults.string(forKey: "NSWindow Frame \(name)") != nil
    }

    /// Sizes a new window: `frame` when given (a torn-off tab), else the profile's saved frame,
    /// else `defaultFrame`. `cascade` is how many other windows are open; each steps the new one
    /// down and right so it doesn't sit exactly on top of them.
    static func place(_ window: NSWindow, profile: BrowserProfile, frame: NSRect?, cascade: Int,
                      defaults: UserDefaults = .standard) {
        if let frame {
            window.setFrame(frame, display: true)
            return
        }
        let name = autosaveName(for: profile)
        if !(persists && hasSavedFrame(named: name, defaults: defaults) && window.setFrameUsingName(name)),
           let screen = window.screen ?? NSScreen.main {
            window.setFrame(defaultFrame(in: screen.visibleFrame), display: true)
        }
        guard cascade > 0, let visible = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        let step = CGFloat(24 * min(cascade, 8))
        var moved = window.frame.offsetBy(dx: step, dy: -step)
        moved.origin.x = min(moved.origin.x, visible.maxX - moved.width)
        moved.origin.y = max(moved.origin.y, visible.minY)
        window.setFrame(moved, display: true)
    }

    /// Saves where the person left `window`. Full screen is not a size to come back to.
    static func save(_ window: NSWindow, profile: BrowserProfile) {
        guard persists, !window.styleMask.contains(.fullScreen), window.isVisible else { return }
        window.saveFrame(usingName: autosaveName(for: profile))
    }

    /// Share of the screen's visible frame a new window takes.
    static let widthShare: CGFloat = 0.92
    static let heightShare: CGFloat = 0.94
    /// Past this a window is more wall than browser, so very large displays get a centered window.
    static let maxSize = NSSize(width: 1920, height: 1280)
    static let minSize = NSSize(width: 760, height: 480)

    /// A frame centered in `visible` (a screen's `visibleFrame`) covering most of it.
    static func defaultFrame(in visible: NSRect) -> NSRect {
        let width = min(max(visible.width * widthShare, min(minSize.width, visible.width)), maxSize.width)
        let height = min(max(visible.height * heightShare, min(minSize.height, visible.height)), maxSize.height)
        return NSRect(x: (visible.midX - width / 2).rounded(), y: (visible.midY - height / 2).rounded(),
                      width: width.rounded(), height: height.rounded())
    }
}
