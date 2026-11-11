import SwiftUI
import AppKit

@main
struct ParallaxApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var app = AppModel.live()

    init() {
        Typeface.registerBundledFonts()
    }

    var body: some Scene {
        WindowGroup(id: "browser", for: String.self) { $value in
            WindowHost(app: app, requested: BrowserProfile(rawValue: value ?? BrowserProfile.personal.rawValue) ?? .personal)
        } defaultValue: {
            BrowserProfile.personal.rawValue
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 820)
        .commands { BrowserCommands(app: app) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            AppModel.current?.endAssistantConversations()
            AppModel.current?.saveNow()
            // The bridge and tunnel are outside the sandbox. Ask their hooks to
            // stop them before this process exits. They also notice a crash on
            // their own and exit, so a force quit does not leave them behind.
            stopOutsideHelpers(["start-grok-tunnel", "start-panel-bridge"])
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            for url in urls { AppModel.current?.openIncoming(url) }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Parallax draws its own tabs; turn off the system window-tab menu items.
        NSWindow.allowsAutomaticWindowTabbing = false
        MainActor.assumeIsolated { WebViewFactory.warm() }
        // Older installs started cloudflared from this hook. Stop it once. New
        // installs delete the hook, so this becomes a no-op.
        stopOutsideHelpers(["start-grok-tunnel"])
    }
}

/// Runs the Application Scripts hooks with `stop`. Each hook kills the helper
/// it started, including a panel CLI. `start-grok-tunnel` is only here so an
/// older install's cloudflared process is stopped.
private func stopOutsideHelpers(_ names: [String]) {
    let group = DispatchGroup()
    var pending = 0
    for name in names {
        guard let hook = try? FileManager.default
            .url(for: .applicationScriptsDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent(name),
              FileManager.default.isExecutableFile(atPath: hook.path),
              let task = try? NSUserUnixTask(url: hook) else { continue }
        pending += 1
        group.enter()
        task.execute(withArguments: ["stop"]) { _ in
            group.leave()
        }
    }
    guard pending > 0 else { return }
    let deadline = Date().addingTimeInterval(2)
    while group.wait(timeout: .now() + 0.05) == .timedOut, Date() < deadline {
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
    }
}
