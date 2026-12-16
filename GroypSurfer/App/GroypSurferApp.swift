import SwiftUI
import AppKit

@main
struct GroypSurferApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var app = AppModel.live()

    init() {
        Typeface.registerBundledFonts()
    }

    var body: some Scene {
        WindowGroup(id: "browser", for: String.self) { $value in
            WindowHost(app: app, request: WindowRequest(value: value))
        } defaultValue: {
            BrowserProfile.personal.rawValue
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 820)
        .commands {
            BrowserCommands(app: app)
            DeveloperCommands(app: app)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Waits for Clear when quitting and Forget me, which ask WebKit to remove data.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            guard let app = AppModel.current, QuitCleanup.hasWork(app.stores) else { return .terminateNow }
            QuitCleanup.run(app.stores) { NSApp.reply(toApplicationShouldTerminate: true) }
            return .terminateLater
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            // Close the meeting recording's file so it plays.
            MeetingRecorder.shared.stop()
            AppModel.current?.endAssistantConversations()
            NoteEditors.flushAll()
            AppModel.current?.saveNow()
            // The panel bridge is outside the sandbox. Ask its hook to stop it before
            // this process exits. It also notices a crash on its own and exits, so a
            // force quit does not leave it behind.
            stopOutsideHelpers(["start-panel-bridge"])
        }
    }

    /// Chrome's Dock menu: Profiles, New Window, New Private Window.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        MainActor.assumeIsolated {
            AppModel.current.map(DockMenu.make(for:))
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            for url in urls {
                if let app = AppModel.current { app.openIncoming(url) } else { AppModel.launchURLs.append(url) }
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Groyp Surfer draws its own tabs; turn off the system window-tab menu items.
        NSWindow.allowsAutomaticWindowTabbing = false
        MainActor.assumeIsolated {
            WebViewFactory.warm()
            // The side panel's shortcut (⌥Space by default), inside the app's windows only.
            SidePanel.shared.start()
            // A page in element fullscreen stays clickable after switching apps and back.
            FullscreenFocus.start()
        }
    }
}

/// Runs the Application Scripts hooks with `stop`. Each hook kills the helper
/// it started, including a panel CLI.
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
