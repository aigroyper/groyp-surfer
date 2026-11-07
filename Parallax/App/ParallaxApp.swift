import SwiftUI
import AppKit

@main
struct ParallaxApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = TabStore.live()

    init() {
        Typeface.registerBundledFonts()
    }

    var body: some Scene {
        // A single browser window. Popups and target=_blank open as tabs in it.
        Window("Parallax", id: "browser") {
            BrowserWindowView(store: store)
                .frame(minWidth: 760, minHeight: 480)
                .onReceive(store.settings.$appearance) { NSApp.appearance = $0.nsAppearance }
                .onAppear {
                    #if DEBUG
                    if let script = DebugAutomation.script { DebugAutomation.run(script, store: store) }
                    #endif
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 820)
        .commands { BrowserCommands(store: store) }

        Settings {
            SettingsView(store: store)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Parallax draws its own tabs; turn off the system window-tab menu items.
        NSWindow.allowsAutomaticWindowTabbing = false
    }
}
