import SwiftUI

/// Menu bar + keyboard shortcuts. Commands go to the key window.
struct BrowserCommands: Commands {
    @ObservedObject var app: AppModel

    private var store: TabStore? {
        _ = app.revision
        return app.keyStore
    }
    private var tab: BrowserTab? { store?.selectedTab }

    @ObservedObject private var updater = SelfUpdater.shared

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button(updater.isUpdating ? "Updating from Source…" : "Update from Source…") { updater.update() }
                .disabled(updater.isUpdating)
        }

        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { store?.showSettings() }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(store == nil)
        }

        CommandGroup(replacing: .newItem) {
            Button("New Window") { app.openWindow(profile: store?.profile ?? .personal) }
                .keyboardShortcut("n", modifiers: .command)
            Button("New Private Window") { app.openWindow(profile: .private) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("New Work Window") { app.openWindow(profile: .work) }
                .keyboardShortcut("n", modifiers: [.command, .option])
            Button("New Tab") { store?.newTab() }
                .keyboardShortcut("t", modifiers: .command)
                .disabled(store == nil)
            Button("Open Location…") { store?.requestAddressFocus() }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(store == nil)
            Divider()
            Button("Close Tab") { store?.closeSelected() }
                .keyboardShortcut("w", modifiers: .command)
                .disabled(store == nil)
            Button("Close Window") { store?.window?.performClose(nil) }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(store == nil)
            Button("Reopen Closed Tab") { store?.reopenLastClosed() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(store?.closedTabs.isEmpty ?? true)
            Divider()
            Button("Duplicate Tab") { store?.duplicateTab() }
                .disabled(store == nil)
            Button("Close Other Tabs") { store?.closeOtherTabs() }
                .disabled(store == nil)
        }

        CommandGroup(replacing: .printItem) {
            Button("Print…") { store?.printPage() }
                .keyboardShortcut("p", modifiers: .command)
                .disabled(tab?.isStartPage ?? true)
            Button("Save as PDF…") { store?.savePageAsPDF() }
                .disabled(tab?.isStartPage ?? true)
        }

        // Removes the default File ▸ Close (⌘W) so ⌘W closes a tab, not the window.
        CommandGroup(replacing: .saveItem) { }

        CommandGroup(after: .textEditing) {
            Divider()
            Button("Find in Page…") { store?.showFindBar() }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(store == nil)
            Button("Find Next") { store?.findInPage(backwards: false) }
                .keyboardShortcut("g", modifiers: .command)
                .disabled(store == nil)
            Button("Find Previous") { store?.findInPage(backwards: true) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(store == nil)
            Divider()
            Button("Open Passwords for This Site") { store?.openPasswords() }
                .keyboardShortcut("p", modifiers: [.command, .shift, .option])
                .disabled(store == nil)
            Button("Fill Login Field from Clipboard") { store?.fillFromClipboard() }
                .keyboardShortcut("p", modifiers: [.command, .option])
                .disabled(store == nil)
        }

        CommandGroup(before: .toolbar) {
            Button("Reload Page") { tab?.reload() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(tab == nil)
            Button("Stop Loading") { tab?.stop() }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(tab == nil)
            Divider()
            Button("Actual Size") { tab?.setZoom(1) }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(tab == nil)
            Button("Zoom In") { if let t = tab { t.setZoom(t.webView.pageZoom + 0.1) } }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(tab == nil)
            Button("Zoom Out") { if let t = tab { t.setZoom(t.webView.pageZoom - 0.1) } }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(tab == nil)
            Divider()
            Button(tab?.isAudioMuted == true ? "Unmute Site" : "Mute Site") {
                if let tab, let store { store.toggleMute(tab) }
            }
            .keyboardShortcut("m", modifiers: [.command, .control])
            .disabled(tab?.isStartPage ?? true)
            Button("Picture in Picture") { store?.togglePictureInPicture() }
                .disabled(tab?.isStartPage ?? true)
        }

        CommandMenu("History") {
            Button("Back") { tab?.goBack() }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(tab?.canGoBack != true)
            Button("Forward") { tab?.goForward() }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(tab?.canGoForward != true)
            Divider()
            Button("Show All History") { store?.showHistory() }
                .keyboardShortcut("y", modifiers: .command)
                .disabled(store?.history == nil)
            Button("Clear Data for This Site") {
                guard let host = SiteHost.key(for: tab?.url ?? tab?.displayURL), let store else { return }
                store.prompter.confirm(
                    title: "Clear data for \(host)?",
                    message: "Removes cookies and site data for this site in this profile. Saved passwords stay.",
                    confirmTitle: "Clear", cancelTitle: "Cancel", style: .warning
                ) { ok in
                    if ok { store.clearWebsiteData(matching: host) }
                }
            }
            .disabled(SiteHost.key(for: tab?.url ?? tab?.displayURL) == nil)
            Button("Start Page") { store?.newTab() }
                .keyboardShortcut("h", modifiers: [.command, .shift])
                .disabled(store == nil)
            Button("Ask the Assistant…") { store?.requestAddressFocus() }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(store == nil)
            Button("Send Page to Assistant") { store?.sendPageToAssistant() }
                .disabled(tab?.isStartPage ?? true)
            Button(store?.settings.assistantPanelOpen == true ? "Collapse Assistant" : "Assistant") {
                store?.toggleAssistantPanel()
            }
            .keyboardShortcut("g", modifiers: [.command, .option])
            .disabled(store == nil)
        }

        CommandMenu("Bookmarks") {
            Button(store?.isBookmarked(tab?.url ?? tab?.displayURL) == true ? "Remove Bookmark" : "Bookmark This Page") {
                store?.toggleBookmark()
            }
            .keyboardShortcut("d", modifiers: .command)
            .disabled(store?.bookmarks == nil || tab?.isStartPage ?? true)
            Button("Show All Bookmarks") { store?.showBookmarks() }
                .keyboardShortcut("b", modifiers: [.command, .option])
                .disabled(store?.bookmarks == nil)
        }

        CommandGroup(before: .windowList) {
            Button("Search Tabs") { store?.showTabSearch() }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(store == nil)
            Divider()
            Button("Show Next Tab") { store?.selectNext() }
                .keyboardShortcut("]", modifiers: [.command, .shift])
                .disabled(store == nil)
            Button("Show Previous Tab") { store?.selectPrevious() }
                .keyboardShortcut("[", modifiers: [.command, .shift])
                .disabled(store == nil)
            Button("Next Tab") { store?.selectNext() }
                .keyboardShortcut(.tab, modifiers: .control)
                .disabled(store == nil)
            Button("Previous Tab") { store?.selectPrevious() }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
                .disabled(store == nil)
            Divider()
            ForEach(1...9, id: \.self) { n in
                Button(n == 9 ? "Last Tab" : "Tab \(n)") { store?.selectNumbered(n) }
                    .keyboardShortcut(KeyEquivalent(Character("\(n)")), modifiers: .command)
                    .disabled(store == nil)
            }
            Divider()
        }
    }
}
