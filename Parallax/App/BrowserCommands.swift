import SwiftUI

/// Menu bar + keyboard shortcuts. Every command routes through `TabStore`.
struct BrowserCommands: Commands {
    @ObservedObject var store: TabStore

    private var tab: BrowserTab? { store.selectedTab }

    @ObservedObject private var updater = SelfUpdater.shared

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button(updater.isUpdating ? "Updating from Source…" : "Update from Source…") { updater.update() }
                .disabled(updater.isUpdating)
        }

        // Settings open inside the browser window, not in a separate system window.
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { store.showSettings() }
                .keyboardShortcut(",", modifiers: .command)
        }

        CommandGroup(replacing: .newItem) {
            Button("New Tab") { store.newTab() }
                .keyboardShortcut("t", modifiers: .command)
            Button("Open Location…") { store.requestAddressFocus() }
                .keyboardShortcut("l", modifiers: .command)
            Divider()
            Button("Close Tab") { store.closeSelected() }
                .keyboardShortcut("w", modifiers: .command)
            Button("Reopen Closed Tab") { store.reopenLastClosed() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(store.closedTabs.isEmpty)
        }

        // Removes the default File ▸ Close (⌘W) so ⌘W closes a tab, not the window.
        CommandGroup(replacing: .saveItem) { }

        CommandGroup(after: .textEditing) {
            Divider()
            Button("Find in Page…") { store.showFindBar() }
                .keyboardShortcut("f", modifiers: .command)
            Button("Find Next") { store.findInPage(backwards: false) }
                .keyboardShortcut("g", modifiers: .command)
            Button("Find Previous") { store.findInPage(backwards: true) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
            Divider()
            Button("Open Passwords for This Site") { store.openPasswords() }
                .keyboardShortcut("p", modifiers: [.command, .shift, .option])
            Button("Fill Login Field from Clipboard") { store.fillFromClipboard() }
                .keyboardShortcut("p", modifiers: [.command, .option])
        }

        CommandGroup(before: .toolbar) {
            Button("Reload Page") { tab?.reload() }
                .keyboardShortcut("r", modifiers: .command)
            Button("Stop Loading") { tab?.stop() }
                .keyboardShortcut(".", modifiers: .command)
            Divider()
            Button("Actual Size") { tab?.setZoom(1) }
                .keyboardShortcut("0", modifiers: .command)
            Button("Zoom In") { if let t = tab { t.setZoom(t.webView.pageZoom + 0.1) } }
                .keyboardShortcut("+", modifiers: .command)
            Button("Zoom Out") { if let t = tab { t.setZoom(t.webView.pageZoom - 0.1) } }
                .keyboardShortcut("-", modifiers: .command)
            Divider()
        }

        CommandMenu("History") {
            Button("Back") { tab?.goBack() }
                .keyboardShortcut("[", modifiers: .command)
            Button("Forward") { tab?.goForward() }
                .keyboardShortcut("]", modifiers: .command)
            Divider()
            Button("Start Page") { store.newTab() }
                .keyboardShortcut("h", modifiers: [.command, .shift])
            Button("Ask Grok…") { store.requestAddressFocus() }
                .keyboardShortcut("k", modifiers: .command)
            Button("Send Page to Grok") { store.sendPageToGrok() }
                .disabled(tab?.isStartPage ?? true)
            Button(store.settings.grokPanelOpen ? "Collapse Grok Panel" : "Grok Panel") {
                store.toggleGrokPanel()
            }
            .keyboardShortcut("g", modifiers: [.command, .option])
        }

        CommandGroup(before: .windowList) {
            Button("Show Next Tab") { store.selectNext() }
                .keyboardShortcut("]", modifiers: [.command, .shift])
            Button("Show Previous Tab") { store.selectPrevious() }
                .keyboardShortcut("[", modifiers: [.command, .shift])
            Button("Next Tab") { store.selectNext() }
                .keyboardShortcut(.tab, modifiers: .control)
            Button("Previous Tab") { store.selectPrevious() }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
            Divider()
            ForEach(1...9, id: \.self) { n in
                Button(n == 9 ? "Last Tab" : "Tab \(n)") { store.selectNumbered(n) }
                    .keyboardShortcut(KeyEquivalent(Character("\(n)")), modifiers: .command)
            }
            Divider()
        }
    }
}
