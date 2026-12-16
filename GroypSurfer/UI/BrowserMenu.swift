import SwiftUI

/// The ⋮ button at the right end of the toolbar. Opens the browser menu (see `BrowserMenuPanel`).
struct BrowserMenuButton: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    @State private var showing = false
    @State private var startPage: BrowserMenuPage = .main

    var body: some View {
        ChromeButton(symbol: .ellipsisVertical, help: "Customize and control Groyp Surfer") { showing.toggle() }
            .accessibilityLabel("Browser menu")
            .overlay(alignment: .bottom) {
                if showing {
                    Rectangle().fill(theme.glow).frame(width: 14, height: 2)
                }
            }
            .windowPopup(isPresented: $showing) {
                BrowserMenuPanel(store: store, tab: tab, close: { showing = false }, page: startPage)
            }
            .onChange(of: showing) { _, open in if !open { startPage = .main } }
            #if DEBUG
            .onReceive(NotificationCenter.default.publisher(for: BrowserMenuPage.debugOpen)) { note in
                guard (note.object as? TabStore) === store else { return }
                startPage = note.userInfo?["page"] as? BrowserMenuPage ?? .main
                showing = true
            }
            #endif
    }
}

/// Where the ⋮ menu is. Submenus page in place (with a back row) so the menu never leaves the window.
enum BrowserMenuPage: Equatable {
    case main, profiles, tabs, history, moreTools, findAndEdit, saveAndShare, help
    /// The Bookmarks submenu at a folder id.
    case bookmarks(String)

    var title: String {
        switch self {
        case .main: "Groyp Surfer"
        case .profiles: "Profiles"
        case .tabs: "Tabs"
        case .history: "History"
        case .moreTools: "More Tools"
        case .findAndEdit: "Find and Edit"
        case .saveAndShare: "Save and Share"
        case .help: "Help"
        case .bookmarks: "Bookmarks"
        }
    }

    #if DEBUG
    /// DEBUG automation `browsermenu:<page>` opens the ⋮ menu at a page.
    static let debugOpen = Notification.Name("GroypSurferDebugOpenBrowserMenu")
    static func debugPage(_ name: String) -> BrowserMenuPage {
        switch name {
        case "profiles": .profiles
        case "tabs": .tabs
        case "history": .history
        case "more", "moretools": .moreTools
        case "find", "findandedit": .findAndEdit
        case "share", "saveandshare": .saveAndShare
        case "help": .help
        case "bookmarks": .bookmarks(BookmarkFolder.barID)
        default: .main
        }
    }
    #endif

    /// The page the back row returns to.
    var parent: BrowserMenuPage {
        switch self {
        case .findAndEdit, .saveAndShare: .moreTools
        default: .main
        }
    }
}

/// The ⋮ menu, laid out like Comet's: profile, then Profiles, Tabs, Bookmarks, History,
/// Downloads, More Tools ▸ (print, find and edit, save and share, zoom, window name, performance,
/// task manager, developer tools), Help ▸ and Settings.
struct BrowserMenuPanel: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    let close: () -> Void
    @State private var zoom: CGFloat = 1
    @State var page: BrowserMenuPage = .main

    static let issuesURL = URL(string: "https://github.com/aigroyper/groyp-surfer/issues")!

    private var app: AppModel? { store.app }
    private var onPage: Bool { !tab.isStartPage && tab.internalPage == nil }
    private var siteHost: String? { SiteHost.key(for: tab.url ?? tab.displayURL) }

    var body: some View {
        Group {
            switch page {
            case .bookmarks(let folder):
                if let bookmarks = store.bookmarks {
                    BookmarksMenuPage(store: store, bookmarks: bookmarks, tab: tab, folder: folder,
                                      onPage: onPage, close: close) { page = $0.map(BrowserMenuPage.bookmarks) ?? .main }
                }
            case .main: mainPage
            default: subPage
            }
        }
        .padding(.vertical, 6)
        .frame(width: 300)
        .background(theme.surface)
        .onAppear { zoom = tab.webView.pageZoom }
    }

    private var mainPage: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let app {
                section {
                    ProfileMenuHeader(profiles: app.profiles, store: store, close: close)
                    submenu("Profiles", .users) { page = .profiles }
                }
            }
            section {
                submenu("Tabs", .layers) { page = .tabs }
                submenu("Bookmarks", .star, enabled: store.bookmarks != nil) { page = .bookmarks(BookmarkFolder.barID) }
                submenu("History", .history) { page = .history }
                item("Downloads", .circleArrowDown, "⌥⌘L") { store.showDownloads() }
                item("Notes", .notebookPen, "⇧⌘O") { store.showNotes() }
            }
            section { submenu("More Tools", .wrench) { page = .moreTools } }
            section(divider: false) {
                submenu("Help", .circleHelp) { page = .help }
                item("Settings", .settings, "⌘,") { store.showSettings() }
            }
        }
    }

    private var subPage: some View {
        VStack(alignment: .leading, spacing: 0) {
            backRow(page.title) { page = page.parent }
            Divider().overlay(theme.stroke).padding(.vertical, 6)
            switch page {
            case .profiles:
                if let app { ProfilesMenuList(app: app, profiles: app.profiles, store: store, close: close) }
            case .tabs: tabsPage
            case .history: historyPage
            case .moreTools: moreToolsPage
            case .findAndEdit: findAndEditPage
            case .saveAndShare: saveAndSharePage
            case .help: helpPage
            case .main, .bookmarks: EmptyView()
            }
        }
    }

    @ViewBuilder private var tabsPage: some View {
        section {
            item("New Tab", .copyPlus, "⌘T") { store.newTab() }
            if let app {
                item("New Window", .appWindow, "⌘N") { app.openWindow(profile: store.profile) }
                item("New Private Window", .eyeOff, "⇧⌘N") { app.openWindow(profile: .private) }
                item("New Private Window with Tor", .globe, "⌥⇧⌘N") { app.openWindow(profile: .tor) }
            }
        }
        section(divider: false) {
            item("Reopen Closed Tab", .undo, "⇧⌘T", enabled: !store.closedTabs.isEmpty) { store.reopenLastClosed() }
            item("Search Tabs", .search, "⇧⌘A") { store.showTabSearch() }
            item(store.hiddenTabs.isEmpty ? "Hidden Tabs" : "Hidden Tabs (\(store.hiddenTabs.count))", .archive, nil) {
                store.isHiddenTabsVisible = true
            }
        }
    }

    @ViewBuilder private var historyPage: some View {
        let recent = Array(store.closedTabs.suffix(8).reversed())
        section(divider: !recent.isEmpty) {
            item("History", .history, "⌘Y", enabled: store.history != nil) { store.showHistory() }
            item("Clear Browsing Data…", .trash, "⇧⌘⌫") { store.showClearBrowsingData() }
        }
        if !recent.isEmpty {
            caption("Recently Closed")
            ForEach(Array(recent.enumerated()), id: \.offset) { _, closed in
                item(closed.title.isEmpty ? (closed.url.host() ?? closed.url.absoluteString) : closed.title,
                     .undo, nil) { store.reopenClosedTab(closed) }
                    .help(closed.url.absoluteString)
            }
        }
    }

    @ViewBuilder private var moreToolsPage: some View {
        section {
            item("Print…", .printer, "⌘P", enabled: onPage) { store.printPage() }
            submenu("Find and Edit", .textSearch) { page = .findAndEdit }
            submenu("Save and Share", .share) { page = .saveAndShare }
        }
        section { zoomRow }
        section {
            item("Name Window…", .appWindow, nil) { store.nameWindow() }
            item("Performance", .gauge, nil) { store.showSettings(.performance) }
            item("Task Manager", .panelTop, nil) { store.showTaskManager() }
            item("Extensions", .puzzle, nil) { store.open(.extensions) }
        }
        section {
            item("Passwords", .key, "⌥⇧⌘P") { store.showPasswordSettings() }
            item("Clear Data for This Site…", .fileX, nil, enabled: onPage && siteHost != nil) {
                store.confirmClearSiteData()
            }
            item("Send Page to Assistant", .sparkles, nil, enabled: onPage) { store.sendPageToAssistant() }
            item("Site Map", .network, "⌥⌘S") { store.toggleSiteMap() }
        }
        section(divider: false) {
            item("Developer Tools", .code, "⌥⌘I", enabled: onPage) { store.showDeveloperTools() }
        }
    }

    @ViewBuilder private var findAndEditPage: some View {
        section {
            item("Find…", .textSearch, "⌘F", enabled: onPage) { store.showFindBar() }
        }
        section(divider: false) {
            item("Cut", .scissors, "⌘X") { edit(#selector(NSText.cut(_:))) }
            item("Copy", .copy, "⌘C") { edit(#selector(NSText.copy(_:))) }
            item("Paste", .clipboardPaste, "⌘V") { edit(#selector(NSText.paste(_:))) }
        }
    }

    @ViewBuilder private var saveAndSharePage: some View {
        section {
            item("Save Page As…", .download, "⌘S", enabled: onPage) { store.savePageAs() }
            item("Save as PDF…", .fileText, nil, enabled: onPage) { store.savePageAsPDF() }
        }
        section(divider: false) {
            item("Share…", .share, nil, enabled: store.shareableURL != nil) { store.showSharePicker() }
            item("Copy Link", .link, "⇧⌘C", enabled: store.shareableURL != nil) { store.copyPageLink() }
        }
    }

    @ViewBuilder private var helpPage: some View {
        item("About Groyp Surfer", .info, nil) {
            NSApp.orderFrontStandardAboutPanel(nil)
        }
        item("Report an Issue…", .messageCircleQuestion, nil) { store.newTab(url: Self.issuesURL) }
    }

    /// Sends an edit command to whatever has focus in this window (the page, or a text field).
    private func edit(_ action: Selector) {
        let window = store.window ?? tab.webView.window
        window?.makeKey()
        if window?.firstResponder?.tryToPerform(action, with: nil) != true {
            NSApp.sendAction(action, to: nil, from: nil)
        }
    }

    // MARK: Rows

    @ViewBuilder
    private func section<Content: View>(divider: Bool = true, @ViewBuilder _ content: () -> Content) -> some View {
        content()
        if divider {
            Divider().overlay(theme.stroke).padding(.vertical, 6)
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(theme.ui(TypeScale.caption, .semibold))
            .labelCase(tracking: 1.2)
            .foregroundStyle(theme.textTertiary)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
    }

    private func backRow(_ title: String, back: @escaping () -> Void) -> some View {
        Button(action: back) {
            HStack(spacing: 10) {
                Icon(.chevronLeft, size: 13)
                    .foregroundStyle(theme.textSecondary)
                    .frame(width: 18)
                Text(title)
                    .font(theme.ui(TypeScale.body, .semibold))
                    .foregroundStyle(theme.text)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 14)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(MenuRowStyle())
        .accessibilityLabel("Back")
    }

    /// A row that opens a submenu in place.
    private func submenu(_ title: String, _ symbol: Lucide, enabled: Bool = true, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Icon(symbol, size: 14.5)
                    .foregroundStyle(enabled ? theme.textSecondary : theme.textTertiary.opacity(0.6))
                    .frame(width: 18)
                Text(title)
                    .font(theme.ui(TypeScale.body))
                    .foregroundStyle(enabled ? theme.text : theme.textTertiary.opacity(0.6))
                Spacer(minLength: 8)
                Icon(.chevronRight, size: 12)
                    .foregroundStyle(theme.textTertiary)
            }
            .padding(.horizontal, 14)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(MenuRowStyle())
        .disabled(!enabled)
    }

    private func item(_ title: String, _ symbol: Lucide, _ shortcut: String?, enabled: Bool = true,
                      action: @escaping () -> Void) -> some View {
        Button {
            close()
            // Let the popover go first: several of these open another popover, a sheet, or an overlay.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: action)
        } label: {
            HStack(spacing: 10) {
                Icon(symbol, size: 14.5)
                    .foregroundStyle(enabled ? theme.textSecondary : theme.textTertiary.opacity(0.6))
                    .frame(width: 18)
                Text(title)
                    .font(theme.ui(TypeScale.body))
                    .foregroundStyle(enabled ? theme.text : theme.textTertiary.opacity(0.6))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                if let shortcut {
                    Text(shortcut)
                        .font(theme.dataMono(TypeScale.caption))
                        .foregroundStyle(theme.textTertiary)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(MenuRowStyle())
        .disabled(!enabled)
    }

    private var zoomRow: some View {
        HStack(spacing: 10) {
            Icon(.zoomIn, size: 14.5)
                .foregroundStyle(onPage ? theme.textSecondary : theme.textTertiary.opacity(0.6))
                .frame(width: 18)
            Text("Zoom")
                .font(theme.ui(TypeScale.body))
                .foregroundStyle(onPage ? theme.text : theme.textTertiary.opacity(0.6))
            Spacer(minLength: 8)
            HStack(spacing: 0) {
                ChromeButton(symbol: .minus, help: "Zoom Out (⌘−)", isEnabled: onPage && zoom > 0.5 + 0.001, size: 24) {
                    setZoom(zoom - 0.1)
                }
                Button { setZoom(1) } label: {
                    Text(verbatim: "\(Int((zoom * 100).rounded()))%")
                        .font(theme.dataMono(TypeScale.footnote))
                        .foregroundStyle(onPage ? theme.text : theme.textTertiary.opacity(0.6))
                        .frame(width: 46, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!onPage)
                .help("Actual Size (⌘0)")
                ChromeButton(symbol: .plus, help: "Zoom In (⌘+)", isEnabled: onPage && zoom < 3 - 0.001, size: 24) {
                    setZoom(zoom + 0.1)
                }
            }
            .overlay(theme.controlShape.strokeBorder(theme.stroke))
            ChromeButton(symbol: .maximize, help: "Full Screen (⌃⌘F)", size: 24) {
                close()
                let window = store.window ?? tab.webView.window
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { window?.toggleFullScreen(nil) }
            }
            .overlay(theme.controlShape.strokeBorder(theme.stroke))
        }
        .padding(.horizontal, 14)
        .frame(height: 32)
    }

    private func setZoom(_ value: CGFloat) {
        guard onPage else { return }
        tab.setZoom((value * 10).rounded() / 10) // whole steps, so repeated taps don't drift
        zoom = tab.webView.pageZoom
    }
}

struct MenuRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration)
    }

    private struct Row: View {
        @Environment(\.theme) private var theme
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .background(theme.controlShape.fill(
                    !isEnabled ? .clear : configuration.isPressed ? theme.surfaceRaised : (hovering ? theme.surfaceHover : .clear)
                ))
                .overlay(alignment: .leading) {
                    if isEnabled && hovering { Rectangle().fill(theme.glow).frame(width: 2) }
                }
                .onHover { hovering = $0 }
        }
    }
}

// MARK: - Bookmarks submenu

/// The Bookmarks page of the ⋮ menu: actions on top, then the folder's bookmarks.
/// Folders page further in; the first row goes back.
private struct BookmarksMenuPage: View {
    @Environment(\.theme) private var theme
    let store: TabStore
    @ObservedObject var bookmarks: BookmarkStore
    @ObservedObject var tab: BrowserTab
    let folder: String
    let onPage: Bool
    let close: () -> Void
    let go: (String?) -> Void

    var body: some View {
        let isTop = folder == BookmarkFolder.barID
        VStack(alignment: .leading, spacing: 0) {
            backRow(isTop ? "Bookmarks" : bookmarks.title(ofFolder: folder)) {
                if isTop { go(nil) } else { go(bookmarks.folder(folder).map { $0.parent.isEmpty ? BookmarkFolder.barID : $0.parent }) }
            }
            divider
            if isTop {
                let saved = bookmarks.contains(tab.url ?? tab.displayURL)
                action(saved ? "Edit Bookmark…" : "Bookmark This Tab…", saved ? .starFill : .star, "⌘D",
                       enabled: onPage && SessionStore.sanitize(tab.url ?? tab.displayURL) != nil) { store.toggleBookmark() }
                action("Bookmark All Tabs…", .bookmarkPlus, "⇧⌘D") { store.bookmarkAllTabs() }
                divider
                action(store.settings.showBookmarksBar ? "Hide Bookmarks Bar" : "Show Bookmarks Bar",
                       .panelTop, "⇧⌘B") { store.toggleBookmarksBar() }
                action("Bookmark Manager", .folder, "⌥⌘B") { store.showBookmarks() }
                action("Import Bookmarks…", .download, nil) { store.importBookmarks() }
                action("Import from Chrome…", .importFile, nil) { store.importFromBrowser() }
                divider
                Text("Bookmarks")
                    .font(theme.ui(TypeScale.caption, .semibold))
                    .labelCase(tracking: 1.2)
                    .foregroundStyle(theme.textTertiary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    let children = bookmarks.children(of: folder)
                    if children.isEmpty && !isTop {
                        Text("Empty folder")
                            .font(theme.ui(TypeScale.footnote))
                            .foregroundStyle(theme.textTertiary)
                            .padding(.horizontal, 14).padding(.vertical, 6)
                    }
                    ForEach(children) { node in nodeRow(node) }
                    if isTop {
                        nodeRow(.folder(bookmarks.folder(BookmarkFolder.otherID)!))
                    }
                }
            }
            .frame(maxHeight: 420)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var divider: some View {
        Divider().overlay(theme.stroke).padding(.vertical, 6)
    }

    private func backRow(_ title: String, back: @escaping () -> Void) -> some View {
        Button(action: back) {
            HStack(spacing: 10) {
                Icon(.chevronLeft, size: 13)
                    .foregroundStyle(theme.textSecondary)
                    .frame(width: 18)
                Text(title)
                    .font(theme.ui(TypeScale.body, .semibold))
                    .foregroundStyle(theme.text)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 14)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(MenuRowStyle())
    }

    private func action(_ title: String, _ symbol: Lucide, _ shortcut: String?, enabled: Bool = true,
                        run: @escaping () -> Void) -> some View {
        Button {
            close()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: run)
        } label: {
            HStack(spacing: 10) {
                Icon(symbol, size: 14.5)
                    .foregroundStyle(enabled ? theme.textSecondary : theme.textTertiary.opacity(0.6))
                    .frame(width: 18)
                Text(title)
                    .font(theme.ui(TypeScale.body))
                    .foregroundStyle(enabled ? theme.text : theme.textTertiary.opacity(0.6))
                Spacer(minLength: 8)
                if let shortcut {
                    Text(shortcut).font(theme.dataMono(TypeScale.caption)).foregroundStyle(theme.textTertiary)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(MenuRowStyle())
        .disabled(!enabled)
    }

    private func nodeRow(_ node: BookmarkNode) -> some View {
        Button {
            switch node {
            case .folder(let f): go(f.id)
            case .bookmark(let b):
                let newTab = NSEvent.modifierFlags.contains(.command)
                close()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { store.openBookmark(b.url, newTab: newTab) }
            }
        } label: {
            HStack(spacing: 10) {
                switch node {
                case .bookmark(let b): BookmarkIcon(url: b.url).frame(width: 18)
                case .folder: FolderIcon().frame(width: 18)
                }
                Text(node.title)
                    .font(theme.ui(TypeScale.body))
                    .foregroundStyle(theme.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                if case .folder = node {
                    Icon(.chevronRight, size: 12)
                        .foregroundStyle(theme.textTertiary)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(MenuRowStyle())
        .help({ if case .bookmark(let b) = node { return b.url.absoluteString }; return "" }())
    }
}
