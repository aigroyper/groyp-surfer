import SwiftUI

/// The ⋮ button at the right end of the toolbar. Opens the browser menu:
/// windows and tabs, history, downloads, bookmarks, zoom, page tools, and Settings.
struct BrowserMenuButton: View {
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    @State private var showing = false

    var body: some View {
        ChromeButton(symbol: "ellipsis", help: "Customize and control Parallax") { showing.toggle() }
            .rotationEffect(.degrees(90))
            .accessibilityLabel("Browser menu")
            .overlay(alignment: .bottom) {
                if showing {
                    Rectangle().fill(Theme.glow).frame(width: 14, height: 2)
                }
            }
            .popover(isPresented: $showing, arrowEdge: .bottom) {
                BrowserMenuPanel(store: store, tab: tab) { showing = false }
            }
    }
}

struct BrowserMenuPanel: View {
    @ObservedObject var store: TabStore
    @ObservedObject var tab: BrowserTab
    let close: () -> Void
    @State private var zoom: CGFloat = 1
    /// Nil shows the main menu. A folder id shows the Bookmarks submenu at that folder, as Chrome's
    /// "Bookmarks and lists" does; the menu pages in place instead of opening a side menu.
    @State private var bookmarkFolder: String?

    private var app: AppModel? { store.app }
    private var onPage: Bool { !tab.isStartPage && tab.internalPage == nil }
    private var siteHost: String? { SiteHost.key(for: tab.url ?? tab.displayURL) }

    var body: some View {
        Group {
            if let folder = bookmarkFolder, let bookmarks = store.bookmarks {
                BookmarksMenuPage(store: store, bookmarks: bookmarks, tab: tab, folder: folder,
                                  onPage: onPage, close: close) { bookmarkFolder = $0 }
            } else {
                mainPage
            }
        }
        .padding(.vertical, 6)
        .frame(width: 300)
        .background(Theme.surface)
        .onAppear { zoom = tab.webView.pageZoom }
    }

    private var mainPage: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let app {
                section { ProfileMenuSection(app: app, profiles: app.profiles, store: store, close: close) }
            }
            section {
                item("New Tab", "plus.square.on.square", "⌘T") { store.newTab() }
                if let app {
                    item("New Window", "macwindow.badge.plus", "⌘N") { app.openWindow(profile: store.profile) }
                    item("New Private Window", "eye.slash", "⇧⌘N") { app.openWindow(profile: .private) }
                }
            }
            section {
                item("Passwords", "key", "⌥⇧⌘P") { store.openPasswords() }
                item("History", "clock.arrow.circlepath", "⌘Y", enabled: store.history != nil) { store.showHistory() }
                item("Reopen Closed Tab", "arrow.uturn.backward", "⇧⌘T", enabled: !store.closedTabs.isEmpty) {
                    store.reopenLastClosed()
                }
                item("Downloads", "arrow.down.circle", "⌥⌘L") { store.showDownloads() }
                submenu("Bookmarks", "star", enabled: store.bookmarks != nil) { bookmarkFolder = BookmarkFolder.barID }
                item("Search Tabs", "rectangle.stack", "⇧⌘A") { store.showTabSearch() }
                item("Clear Browsing Data…", "trash", "⇧⌘⌫") { store.showClearBrowsingData() }
                item("Clear Data for This Site…", "trash.slash", nil, enabled: onPage && siteHost != nil) {
                    store.confirmClearSiteData()
                }
                item("Task Manager", "gauge.with.dots.needle.67percent", nil) { store.showTaskManager() }
            }
            section { zoomRow }
            section {
                item("Print…", "printer", "⌘P", enabled: onPage) { store.printPage() }
                item("Save as PDF…", "doc.richtext", nil, enabled: onPage) { store.savePageAsPDF() }
                item("Share…", "square.and.arrow.up", nil, enabled: store.shareableURL != nil) { store.showSharePicker() }
                item("Copy Link", "link", "⇧⌘C", enabled: store.shareableURL != nil) { store.copyPageLink() }
                item("Find in Page…", "text.magnifyingglass", "⌘F", enabled: onPage) { store.showFindBar() }
                item("Send Page to Assistant", "sparkles", nil, enabled: onPage) { store.sendPageToAssistant() }
            }
            section(divider: false) {
                item("Settings", "gearshape", "⌘,") { store.showSettings() }
            }
        }
    }

    /// A row that opens a submenu in place.
    private func submenu(_ title: String, _ symbol: String, enabled: Bool = true, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(enabled ? Theme.textSecondary : Theme.textTertiary.opacity(0.6))
                    .frame(width: 18)
                Text(title)
                    .font(.ui(TypeScale.body))
                    .foregroundStyle(enabled ? Theme.text : Theme.textTertiary.opacity(0.6))
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 14)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(MenuRowStyle())
        .disabled(!enabled)
    }

    // MARK: Rows

    @ViewBuilder
    private func section<Content: View>(divider: Bool = true, @ViewBuilder _ content: () -> Content) -> some View {
        content()
        if divider {
            Divider().overlay(Theme.stroke).padding(.vertical, 6)
        }
    }

    private func item(_ title: String, _ symbol: String, _ shortcut: String?, enabled: Bool = true,
                      action: @escaping () -> Void) -> some View {
        Button {
            close()
            // Let the popover go first: several of these open another popover, a sheet, or an overlay.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: action)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(enabled ? Theme.textSecondary : Theme.textTertiary.opacity(0.6))
                    .frame(width: 18)
                Text(title)
                    .font(.ui(TypeScale.body))
                    .foregroundStyle(enabled ? Theme.text : Theme.textTertiary.opacity(0.6))
                Spacer(minLength: 8)
                if let shortcut {
                    Text(shortcut)
                        .font(.dataMono(TypeScale.caption))
                        .foregroundStyle(Theme.textTertiary)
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
            Image(systemName: "plus.magnifyingglass")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(onPage ? Theme.textSecondary : Theme.textTertiary.opacity(0.6))
                .frame(width: 18)
            Text("Zoom")
                .font(.ui(TypeScale.body))
                .foregroundStyle(onPage ? Theme.text : Theme.textTertiary.opacity(0.6))
            Spacer(minLength: 8)
            HStack(spacing: 0) {
                ChromeButton(symbol: "minus", help: "Zoom Out (⌘−)", isEnabled: onPage && zoom > 0.5 + 0.001, size: 24) {
                    setZoom(zoom - 0.1)
                }
                Button { setZoom(1) } label: {
                    Text(verbatim: "\(Int((zoom * 100).rounded()))%")
                        .font(.dataMono(TypeScale.footnote))
                        .foregroundStyle(onPage ? Theme.text : Theme.textTertiary.opacity(0.6))
                        .frame(width: 46, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!onPage)
                .help("Actual Size (⌘0)")
                ChromeButton(symbol: "plus", help: "Zoom In (⌘+)", isEnabled: onPage && zoom < 3 - 0.001, size: 24) {
                    setZoom(zoom + 0.1)
                }
            }
            .overlay(Rectangle().strokeBorder(Theme.stroke))
            ChromeButton(symbol: "arrow.up.left.and.arrow.down.right", help: "Full Screen (⌃⌘F)", size: 24) {
                close()
                let window = store.window ?? tab.webView.window
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { window?.toggleFullScreen(nil) }
            }
            .overlay(Rectangle().strokeBorder(Theme.stroke))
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
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .background(Rectangle().fill(
                    !isEnabled ? .clear : configuration.isPressed ? Theme.surfaceRaised : (hovering ? Theme.surfaceHover : .clear)
                ))
                .overlay(alignment: .leading) {
                    if isEnabled && hovering { Rectangle().fill(Theme.glow).frame(width: 2) }
                }
                .onHover { hovering = $0 }
        }
    }
}

// MARK: - Bookmarks submenu

/// The Bookmarks page of the ⋮ menu: actions on top, then the folder's bookmarks.
/// Folders page further in; the first row goes back.
private struct BookmarksMenuPage: View {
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
                action(saved ? "Edit Bookmark…" : "Bookmark This Tab…", saved ? "star.fill" : "star", "⌘D",
                       enabled: onPage && SessionStore.sanitize(tab.url ?? tab.displayURL) != nil) { store.toggleBookmark() }
                action("Bookmark All Tabs…", "star.square.on.square", "⇧⌘D") { store.bookmarkAllTabs() }
                divider
                action(store.settings.showBookmarksBar ? "Hide Bookmarks Bar" : "Show Bookmarks Bar",
                       "menubar.rectangle", "⇧⌘B") { store.toggleBookmarksBar() }
                action("Bookmark Manager", "folder", "⌥⌘B") { store.showBookmarks() }
                action("Import Bookmarks…", "square.and.arrow.down", nil) { store.importBookmarks() }
                divider
                Text("Bookmarks")
                    .font(.ui(TypeScale.caption, .semibold))
                    .textCase(.uppercase)
                    .tracking(1.2)
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    let children = bookmarks.children(of: folder)
                    if children.isEmpty && !isTop {
                        Text("Empty folder")
                            .font(.ui(TypeScale.footnote))
                            .foregroundStyle(Theme.textTertiary)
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
        Divider().overlay(Theme.stroke).padding(.vertical, 6)
    }

    private func backRow(_ title: String, back: @escaping () -> Void) -> some View {
        Button(action: back) {
            HStack(spacing: 10) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 18)
                Text(title)
                    .font(.ui(TypeScale.body, .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 14)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(MenuRowStyle())
    }

    private func action(_ title: String, _ symbol: String, _ shortcut: String?, enabled: Bool = true,
                        run: @escaping () -> Void) -> some View {
        Button {
            close()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: run)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(enabled ? Theme.textSecondary : Theme.textTertiary.opacity(0.6))
                    .frame(width: 18)
                Text(title)
                    .font(.ui(TypeScale.body))
                    .foregroundStyle(enabled ? Theme.text : Theme.textTertiary.opacity(0.6))
                Spacer(minLength: 8)
                if let shortcut {
                    Text(shortcut).font(.dataMono(TypeScale.caption)).foregroundStyle(Theme.textTertiary)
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
                    .font(.ui(TypeScale.body))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                if case .folder = node {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.textTertiary)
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
