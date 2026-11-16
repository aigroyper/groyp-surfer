import AppKit
import SwiftUI
import ObjectiveC
import QuartzCore

/// Which profile's theme the chrome is being drawn with right now.
///
/// Themes belong to a profile, so two windows of different profiles show different themes. The
/// `Theme.*` tokens stay static (they are read in hundreds of places), and resolve through
/// `ThemeManager.current`, which is, in order:
/// 1. the manager of the window AppKit is laying out, displaying or sending an event to
///    (`stack`, pushed by the wrapped NSWindow and hosting-view methods below);
/// 2. `ambient`: the theme of the windows waiting for SwiftUI's run-loop flush, which is where
///    most view bodies are evaluated (see `prepareFlush`);
/// 3. the key window's theme, then the default profile's.
/// So each view body reads, and subscribes to, its own window's theme. `ThemeTests` and the
/// `themeprobe` automation command check that reads outside 1 and 2 stay rare.
///
/// Code that sets colors from a timer or notification should read the manager it means
/// explicitly, e.g. `ThemeManager.forWindow(window).tokens`.
enum ThemeScope {
    /// Managers of the window passes in progress, innermost last.
    nonisolated(unsafe) private(set) static var stack: [ThemeManager] = []

    /// Finds the theme of a browser window. Set by the app model; nil in unit tests.
    nonisolated(unsafe) static var resolver: ((NSWindow) -> ThemeManager?)?

    /// The theme of `window`, following child windows (popups) and sheets to their parent.
    static func manager(for window: NSWindow?) -> ThemeManager? {
        var w = window
        var hops = 0
        while let current = w, hops < 8 {
            if let m = resolver?(current) { return m }
            w = current.parent ?? current.sheetParent
            hops += 1
        }
        return nil
    }

    /// Runs `body` with `manager` as the current theme. A nil manager leaves the scope as is.
    @discardableResult
    static func run<T>(_ manager: ThemeManager?, _ body: () throws -> T) rethrows -> T {
        guard let manager else { return try body() }
        stack.append(manager)
        defer { stack.removeLast() }
        return try body()
    }

    static func run<T>(in window: NSWindow?, _ body: () throws -> T) rethrows -> T {
        try run(manager(for: window), body)
    }

    // MARK: Window passes

    private static var installed = false

    /// Wraps NSWindow's layout, display and event passes so view bodies read their window's theme.
    static func install() {
        guard !installed else { return }
        installed = true
        let pairs: [(Selector, Selector)] = [
            (#selector(NSWindow.layoutIfNeeded), #selector(NSWindow.plx_layoutIfNeeded)),
            (#selector(NSWindow.updateConstraintsIfNeeded), #selector(NSWindow.plx_updateConstraintsIfNeeded)),
            (#selector(NSWindow.displayIfNeeded), #selector(NSWindow.plx_displayIfNeeded)),
            (#selector(NSWindow.display), #selector(NSWindow.plx_display)),
            (#selector(NSWindow.sendEvent(_:)), #selector(NSWindow.plx_sendEvent(_:))),
        ]
        for (original, replacement) in pairs {
            guard let a = class_getInstanceMethod(NSWindow.self, original),
                  let b = class_getInstanceMethod(NSWindow.self, replacement) else { continue }
            method_exchangeImplementations(a, b)
        }
        installPreflush()
    }

    /// SwiftUI flushes pending view updates from a run-loop observer, outside any window pass.
    /// Two observers bracket that flush. The first finds the windows whose views are waiting to
    /// update. When they all share one theme (nearly always: one window changes at a time), that
    /// theme becomes `ambient` for the flush. When windows of different themes are waiting, all
    /// but one are updated right there, each inside its own scope, and the last one's theme is
    /// ambient. The second observer, after the flush and the display commit, clears it.
    nonisolated(unsafe) private(set) static var ambient: ThemeManager?
    private static var observers: [CFRunLoopObserver] = []

    static func installPreflush() {
        guard observers.isEmpty else { return }
        let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
        let before = CFRunLoopObserverCreateWithHandler(nil, activities, true, -2_000_000) { _, activity in
            MainActor.assumeIsolated { prepareFlush(force: activity == .beforeWaiting) }
        }
        let after = CFRunLoopObserverCreateWithHandler(nil, activities, true, Int.max) { _, _ in
            ambient = nil
        }
        for observer in [before, after].compactMap({ $0 }) {
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            observers.append(observer)
        }
    }

    /// When each window's views were last updated here, to cap that at about once a frame.
    private static var lastForced: [ObjectIdentifier: CFTimeInterval] = [:]

    @MainActor
    private static func prepareFlush(force: Bool) {
        var waiting: [(window: NSWindow, host: NSView, manager: ThemeManager)] = []
        for window in NSApp.windows where window.isVisible {
            guard let host = window.contentView, host.needsLayout || host.needsUpdateConstraints,
                  let manager = manager(for: window) else { continue }
            waiting.append((window, host, manager))
        }
        guard !waiting.isEmpty else { ambient = nil; return }
        // The key window's theme is the one left for SwiftUI's own flush: it is where people
        // are working, so its views update most.
        let keep = waiting.first { $0.window.isKeyWindow || $0.window.parent?.isKeyWindow == true }?.manager
            ?? waiting[waiting.count - 1].manager
        let now = CACurrentMediaTime()
        for item in waiting where item.manager !== keep {
            // Laying a window out here makes WebKit wake the run loop again, so a window that is
            // busy loading would be laid out on every pass. Once a frame is enough.
            let id = ObjectIdentifier(item.window)
            guard force, now - (lastForced[id] ?? 0) > 1.0 / 60 else { continue }
            lastForced[id] = now
            run(item.manager) { item.host.layoutSubtreeIfNeeded() }
            #if DEBUG
            ThemeProbe.forced += 1
            #endif
        }
        #if DEBUG
        if waiting.count > 1 { ThemeProbe.multi += 1 }
        #endif
        if lastForced.count > 64 { lastForced = lastForced.filter { now - $0.value < 1 } }
        ambient = keep
    }

    // MARK: New windows

    private static var profileKey = 0

    /// The profile a new window was opened for, recorded the moment its views join it. The
    /// window's `TabStore` only learns its NSWindow a beat later, and the first frames should
    /// already use the right theme.
    static func taggedProfile(_ window: NSWindow) -> String? {
        objc_getAssociatedObject(window, &profileKey) as? String
    }

    static func tag(_ window: NSWindow, profile: String) {
        objc_setAssociatedObject(window, &profileKey, profile, .OBJC_ASSOCIATION_COPY_NONATOMIC)
    }

    /// AppKit's display cycle lays out each window's views without going through the NSWindow
    /// methods above, so also wrap `layout` and `updateConstraints` on the view classes that run
    /// SwiftUI graphs. Each class is patched once, the first time one of its views is seen.
    private static var patchedClasses: Set<ObjectIdentifier> = []

    /// Patches the class of `view` (a SwiftUI hosting view) so its layout runs in its window's scope.
    static func patchHostingView(_ view: NSView) {
        let cls: AnyClass = object_getClass(view) ?? type(of: view)
        guard patchedClasses.insert(ObjectIdentifier(cls)).inserted else { return }
        wrap(cls, #selector(NSView.layout))
        wrap(cls, #selector(NSView.updateConstraints))
        wrap(cls, #selector(NSView.viewWillDraw))
    }

    /// Replaces `selector` on `cls` with a version that runs the original inside the view's
    /// window scope. Uses the class's own implementation, or the inherited one if it has none.
    private static func wrap(_ cls: AnyClass, _ selector: Selector) {
        guard let method = class_getInstanceMethod(cls, selector) else { return }
        typealias Fn = @convention(c) (NSView, Selector) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Fn.self)
        let block: @convention(block) (NSView) -> Void = { view in
            ThemeScope.run(in: view.window) { original(view, selector) }
        }
        let imp = imp_implementationWithBlock(block)
        if !class_addMethod(cls, selector, imp, method_getTypeEncoding(method)) {
            method_setImplementation(method, imp)
        }
    }
}

extension NSWindow {
    @objc fileprivate func plx_layoutIfNeeded() { ThemeScope.run(in: self) { plx_layoutIfNeeded() } }
    @objc fileprivate func plx_updateConstraintsIfNeeded() { ThemeScope.run(in: self) { plx_updateConstraintsIfNeeded() } }
    @objc fileprivate func plx_displayIfNeeded() { ThemeScope.run(in: self) { plx_displayIfNeeded() } }
    @objc fileprivate func plx_display() { ThemeScope.run(in: self) { plx_display() } }
    @objc fileprivate func plx_sendEvent(_ event: NSEvent) { ThemeScope.run(in: self) { plx_sendEvent(event) } }
}

/// Records, on the window it lands in, which profile a window was opened for (see `ThemeScope.tag`).
struct WindowProfileTag: NSViewRepresentable {
    let profile: String

    final class TagView: NSView {
        var profile = ""
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { ThemeScope.tag(window, profile: profile) }
        }
    }

    func makeNSView(context: Context) -> TagView {
        let view = TagView()
        view.profile = profile
        return view
    }

    func updateNSView(_ view: TagView, context: Context) { view.profile = profile }
}

/// Gives a window its profile's light or dark mode. A window-level preference, so windows of
/// other profiles keep theirs.
struct ProfileColorScheme: ViewModifier {
    @ObservedObject var settings: BrowserSettings
    func body(content: Content) -> some View { content.preferredColorScheme(settings.appearance.colorScheme) }
}

extension AppAppearance {
    /// The window's color scheme; nil follows macOS.
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}
