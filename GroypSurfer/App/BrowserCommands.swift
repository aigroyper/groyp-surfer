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
        CommandGroup(replacing: .appInfo) {
            Button("About Groyp Surfer") {
                if let store { store.showSettings(.about) } else { NSApp.orderFrontStandardAboutPanel(nil) }
            }
            // Progress and any error show on the About page.
            Button(updater.isUpdating ? "Updating from Source…" : "Update from Source…") {
                store?.showSettings(.about)
                updater.update()
            }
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
            Button("New Private Window with Tor") { app.openWindow(profile: .tor) }
                .keyboardShortcut("n", modifiers: [.command, .shift, .option])
            Menu("New Window in Profile") {
                ForEach(app.profiles.profiles) { info in
                    Button(info.name) { app.openWindow(profile: info.id) }
                }
                Divider()
                Button("Manage Profiles…") { store?.showProfiles() ?? app.openWindow(profile: app.profiles.defaultProfile) }
                    .keyboardShortcut("n", modifiers: [.command, .option])
            }
            Button("New Tab") { store?.newTab() }
                .keyboardShortcut("t", modifiers: .command)
                .disabled(store == nil)
            Button("Open File…") { store?.openLocalFile() }
                .keyboardShortcut("o", modifiers: .command)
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
                .disabled(tab?.isStartPage ?? true || tab?.internalPage != nil)
            // ⌥⌘P stays with Edit ▸ Fill Password.
            Button("Print Using System Dialog…") { store?.printWithSystemDialog() }
                .disabled(tab?.isStartPage ?? true || tab?.internalPage != nil)
            Button("Save as PDF…") { store?.savePageAsPDF() }
                .disabled(tab?.isStartPage ?? true)
            Divider()
            Menu("Share") {
                ForEach(store?.shareServices ?? [], id: \.title) { service in
                    Button(service.menuItemTitle) { store?.share(using: service) }
                }
                Divider()
                Button("More…") { store?.showSharePicker() }
            }
            .disabled(store?.shareableURL == nil)
            Button("Copy Link") { store?.copyPageLink() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(store?.shareableURL == nil)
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
            Button("Use Selection for Find") { store?.useSelectionForFind() }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(tab?.isStartPage ?? true)
            Divider()
            Button("Fill Password") { store?.fillPasswordCommand() }
                .keyboardShortcut("p", modifiers: [.command, .option])
                .disabled(tab?.isStartPage ?? true || store?.passwordWindow == .tor)
            Button("Passwords…") { store?.showPasswordSettings() }
                .keyboardShortcut("p", modifiers: [.command, .shift, .option])
                .disabled(store == nil)
            Button("AutoFill Address") { store?.fillAddress() }
                .keyboardShortcut("a", modifiers: [.command, .option])
                .disabled(tab?.isStartPage ?? true)
            if let addresses = store?.settings.autofillAddresses, addresses.count > 1 {
                Menu("AutoFill Address With") {
                    ForEach(addresses) { address in
                        Button(address.summary) { store?.fillAddress(address) }
                    }
                }
            }
        }

        CommandGroup(before: .toolbar) {
            Button("Reload Page") { tab?.reload() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(tab == nil)
            Button("Stop Loading") { tab?.stop() }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(tab == nil)
            Divider()
            Button(tab?.readerArticle != nil ? "Hide Reader" : "Show Reader") { store?.toggleReader() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(tab?.isStartPage ?? true || tab?.internalPage != nil)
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
                .keyboardShortcut("p", modifiers: [.command, .control])
                .disabled(store == nil)
            Button("Pop Out Live Chat") { store?.toggleLiveChat() }
                .keyboardShortcut("c", modifiers: [.command, .control])
                .disabled(tab?.isStartPage ?? true)
            RecordingMenuItem(store: store)
            // Its shortcut (⌥Space by default) is set in Settings ▸ General, so it isn't a menu key.
            Button("Side Panel") { SidePanel.shared.toggle(in: store) }
                .disabled(store == nil)
            // Opens and closes this window's Site Map column. ⌥⌘S: ⌘S is Save Page As, and no other menu uses it.
            Button("Site Map") { store?.toggleSiteMap() }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(store == nil)
            Divider()
            // Split View, with Arc's shortcuts.
            Button("New Split View") { store?.addSplitPane() }
                .keyboardShortcut("=", modifiers: [.control, .shift])
                .disabled(store == nil)
            Button("Separate Split View") { store?.separateSplit() }
                .keyboardShortcut("-", modifiers: [.control, .shift])
                .disabled(store == nil)
            Button("Focus Previous Pane") { store?.focusAdjacentPane(-1) }
                .keyboardShortcut("[", modifiers: [.control, .shift])
                .disabled(store == nil)
            Button("Focus Next Pane") { store?.focusAdjacentPane(1) }
                .keyboardShortcut("]", modifiers: [.control, .shift])
                .disabled(store == nil)
        }

        CommandMenu("History") {
            Button("Back") { if tab?.internalPage != nil { store?.closeInternalPage() } else { tab?.goBack() } }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(tab?.canGoBack != true && !(tab?.internalPage != nil && tab?.isStartPage == false))
            Button("Forward") { tab?.goForward() }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(tab?.canGoForward != true)
            Divider()
            Button("Show All History") { store?.showHistory() }
                .keyboardShortcut("y", modifiers: .command)
                .disabled(store?.history == nil)
            Button("Downloads") { store?.showDownloads() }
                .keyboardShortcut("l", modifiers: [.command, .option])
                .disabled(store == nil)
            Button("Notes") { store?.showNotes() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(store == nil)
            Button("Clip to Notes") { store?.clipToNotes() }
                .disabled(tab == nil || tab?.isStartPage == true || tab?.internalPage != nil)
            Button("Clear Browsing Data…") { store?.showClearBrowsingData() }
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
                .disabled(store == nil)
            Button("Clear Data for This Site") { store?.confirmClearSiteData() }
            .disabled(SiteHost.key(for: tab?.url ?? tab?.displayURL) == nil)
            Button("Start Page") { store?.newTab() }
                .keyboardShortcut("h", modifiers: [.command, .shift])
                .disabled(store == nil)
            Button("Ask the Assistant…") { store?.requestAddressFocus() }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(store == nil)
            Button("Send Page to Assistant") { store?.sendPageToAssistant() }
                .disabled(tab?.isStartPage ?? true)
            Button(store?.assistantPanelOpen == true ? "Collapse Assistant" : "Assistant") {
                store?.toggleAssistantPanel()
            }
            .keyboardShortcut("g", modifiers: [.command, .option])
            .disabled(store == nil)
        }

        CommandMenu("Bookmarks") {
            Button(store?.isBookmarked(tab?.url ?? tab?.displayURL) == true ? "Edit Bookmark…" : "Bookmark This Tab…") {
                store?.toggleBookmark()
            }
            .keyboardShortcut("d", modifiers: .command)
            .disabled(store?.bookmarks == nil || tab?.isStartPage ?? true)
            Button("Bookmark All Tabs…") { store?.bookmarkAllTabs() }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(store?.bookmarks == nil)
            Button(store?.settings.showBookmarksBar == true ? "Hide Bookmarks Bar" : "Show Bookmarks Bar") {
                store?.toggleBookmarksBar()
            }
            .keyboardShortcut("b", modifiers: [.command, .shift])
            .disabled(store?.bookmarks == nil)
            Divider()
            Button("Import Bookmarks…") { store?.importBookmarks() }
                .disabled(store?.bookmarks == nil)
            Menu("Import History and Bookmarks From") {
                ForEach(ChromiumImport.Browser.all) { browser in
                    Button("\(browser.name)…") { store?.importFromBrowser(browser) }
                }
            }
            .disabled(store?.bookmarks == nil && store?.history == nil)
            Button("Export Bookmarks…") { store?.exportBookmarks() }
                .disabled(store?.bookmarks == nil)
            Divider()
            Button("Bookmark Manager") { store?.showBookmarks() }
                .keyboardShortcut("b", modifiers: [.command, .option])
                .disabled(store?.bookmarks == nil)
        }

        CommandGroup(before: .windowList) {
            Button("Search Tabs") { store?.showTabSearch() }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(store == nil)
            Button("Task Manager") { store?.showTaskManager() }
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
