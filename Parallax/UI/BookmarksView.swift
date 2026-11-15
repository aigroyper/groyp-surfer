import SwiftUI
import AppKit

// MARK: - Icons

/// A bookmark's site icon: the favicon when one can be had, else a globe. Folders get a folder.
struct BookmarkIcon: View {
    let url: URL?
    var size: CGFloat = 14
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "globe")
                    .font(.system(size: size * 0.8))
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .frame(width: size, height: size)
        .task(id: url) {
            image = nil
            guard let url else { return }
            FaviconLoader.shared.icon(for: url) { image = $0 }
        }
    }
}

struct FolderIcon: View {
    var size: CGFloat = 14
    var body: some View {
        Image(systemName: "folder")
            .font(.system(size: size * 0.85, weight: .medium))
            .foregroundStyle(Theme.textSecondary)
            .frame(width: size, height: size)
    }
}

// MARK: - Folder picker

/// Every folder, indented under its parent, as in Chrome's folder dropdown.
struct BookmarkFolderPicker: View {
    @ObservedObject var bookmarks: BookmarkStore
    @Binding var selection: String

    var body: some View {
        Picker("", selection: $selection) {
            ForEach(bookmarks.folderTree(), id: \.folder.id) { entry in
                Text(String(repeating: "    ", count: entry.depth) + entry.folder.title).tag(entry.folder.id)
            }
        }
        .labelsHidden()
    }
}

// MARK: - Star bubble (⌘D)

/// The bubble under the star: "Bookmark added" with name, folder, Remove and Done.
struct BookmarkBubble: View {
    @ObservedObject var store: TabStore
    @ObservedObject var bookmarks: BookmarkStore
    let url: URL
    @State private var name = ""
    @State private var folder = BookmarkFolder.barID
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(store.bookmarkEditorIsNew ? "Bookmark added" : "Edit bookmark")
                    .font(.display(15))
                    .textCase(.uppercase)
                    .tracking(1)
                    .foregroundStyle(Theme.text)
                Spacer()
                ChromeButton(symbol: "xmark", help: "Close", size: 22) { done() }
            }
            FieldLabel("Name") {
                SettingsField(placeholder: "Name", text: $name) { done() }
            }
            FieldLabel("Folder") {
                BookmarkFolderPicker(bookmarks: bookmarks, selection: $folder)
            }
            HStack(spacing: 8) {
                Button("More…") {
                    done()
                    store.showBookmarks()
                }
                .buttonStyle(.plain)
                .font(.ui(TypeScale.footnote))
                .foregroundStyle(Theme.textSecondary)
                Spacer()
                Button("Remove") {
                    bookmarks.remove(url: url)
                    store.bookmarkEditorURL = nil
                }
                .buttonStyle(SettingsButtonStyle())
                Button("Done") { done() }
                    .buttonStyle(SettingsButtonStyle(kind: .primary))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 340)
        .background(Theme.surface)
        .onAppear {
            guard !loaded, let saved = bookmarks.bookmark(for: url) else { return }
            name = saved.title
            folder = saved.folder
            loaded = true
        }
    }

    private func done() {
        if bookmarks.contains(url) {
            bookmarks.update(url, title: name.trimmingCharacters(in: .whitespacesAndNewlines), folder: folder)
        }
        store.bookmarkEditorURL = nil
    }
}

// MARK: - Edit dialog (bar, menu, manager)

/// Edits name, address and folder of a bookmark, or the name of a folder. Drawn over the window.
struct BookmarkEditSheet: View {
    @ObservedObject var store: TabStore
    @ObservedObject var bookmarks: BookmarkStore
    let target: BookmarkEditTarget
    @State private var name = ""
    @State private var address = ""
    @State private var folder = BookmarkFolder.barID
    @State private var invalid = false

    var body: some View {
        ZStack {
            Theme.scrim
                .contentShape(Rectangle())
                .onTapGesture { store.bookmarkEdit = nil }
            ModalCard(title: heading) {
                FieldLabel("Name") { SettingsField(placeholder: "Name", text: $name) { save() } }
                if case .folder = target {} else {
                    FieldLabel("URL") { SettingsField(placeholder: "https://", text: $address, mono: true) { save() } }
                    if invalid {
                        Text("Enter a web address (http or https).")
                            .font(.ui(TypeScale.footnote)).foregroundStyle(Theme.danger)
                    }
                }
                if case .newFolder = target {} else if case .folder = target {} else {
                    FieldLabel("Folder") { BookmarkFolderPicker(bookmarks: bookmarks, selection: $folder) }
                }
                if case .newFolder = target {
                    FieldLabel("In") { BookmarkFolderPicker(bookmarks: bookmarks, selection: $folder) }
                }
                HStack(spacing: 8) {
                    Spacer()
                    Button("Cancel") { store.bookmarkEdit = nil }.buttonStyle(SettingsButtonStyle())
                    Button("Save") { save() }
                        .buttonStyle(SettingsButtonStyle(kind: .primary))
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .background {
            Button("") { store.bookmarkEdit = nil }
                .keyboardShortcut(.cancelAction)
                .frame(width: 0, height: 0).opacity(0).allowsHitTesting(false).accessibilityHidden(true)
        }
        .onAppear(perform: load)
    }

    private var heading: String {
        switch target {
        case .bookmark: "Edit bookmark"
        case .folder: "Rename folder"
        case .newFolder: "New folder"
        case .newBookmark: "Add bookmark"
        }
    }

    private func load() {
        switch target {
        case .bookmark(let url):
            if let b = bookmarks.bookmark(for: url) { name = b.title; address = b.url.absoluteString; folder = b.folder }
        case .folder(let id):
            name = bookmarks.title(ofFolder: id)
        case .newFolder(let parent), .newBookmark(let parent):
            folder = parent
        }
    }

    private func save() {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        switch target {
        case .bookmark(let url):
            guard let newURL = webURL(address), bookmarks.update(url, title: title, newURL: newURL, folder: folder) else {
                invalid = true; return
            }
        case .folder(let id):
            bookmarks.renameFolder(id, to: title)
        case .newFolder:
            bookmarks.addFolder(title: title, in: folder)
        case .newBookmark:
            guard let newURL = webURL(address), bookmarks.add(url: newURL, title: title, folder: folder) else {
                invalid = true; return
            }
        }
        store.bookmarkEdit = nil
    }

    private func webURL(_ text: String) -> URL? {
        if case .navigate(let url) = InputClassifier.classify(text), SessionStore.sanitize(url) != nil { return url }
        return nil
    }
}

enum BookmarkEditTarget: Equatable, Identifiable {
    case bookmark(URL)
    case folder(String)
    case newFolder(in: String)
    case newBookmark(in: String)

    var id: String {
        switch self {
        case .bookmark(let u): "b:" + u.absoluteString
        case .folder(let f): "f:" + f
        case .newFolder(let p): "nf:" + p
        case .newBookmark(let p): "nb:" + p
        }
    }
}

// MARK: - Shared context menu

/// Right-click items for a bookmark or folder, wherever it is shown.
struct BookmarkContextItems: View {
    let store: TabStore
    let bookmarks: BookmarkStore
    let node: BookmarkNode

    var body: some View {
        switch node {
        case .bookmark(let b):
            Button("Open in New Tab") { store.openBookmark(b.url, newTab: true, inBackground: false) }
            Button("Open in New Window") { store.app?.openWindow(profile: store.profile, url: b.url) }
            Divider()
            Button("Edit…") { store.bookmarkEdit = .bookmark(b.url) }
            Button("Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(b.url.absoluteString, forType: .string)
            }
            moveMenu
            Divider()
            Button("Delete") {
                bookmarks.remove(url: b.url)
                store.post(Notice(text: "Bookmark deleted", symbol: "star", kind: .info, actionTitle: "Undo") { [weak bookmarks] in
                    bookmarks?.add(url: b.url, title: b.title, at: b.added, folder: b.folder)
                })
            }
        case .folder(let f):
            Button("Open All (\(bookmarks.allBookmarks(in: f.id).count))") { store.openAll(inFolder: f.id) }
            Divider()
            Button("Rename…") { store.bookmarkEdit = .folder(f.id) }
            Button("New Folder…") { store.bookmarkEdit = .newFolder(in: f.id) }
            moveMenu
            Divider()
            Button("Delete") {
                let count = bookmarks.allBookmarks(in: f.id).count
                if count == 0 {
                    bookmarks.deleteFolder(f.id)
                } else {
                    store.prompter.confirm(title: "Delete “\(f.title)”?",
                                           message: "The folder and the \(count) bookmark\(count == 1 ? "" : "s") in it are deleted.",
                                           confirmTitle: "Delete", cancelTitle: "Cancel", style: .warning) { ok in
                        if ok { bookmarks.deleteFolder(f.id) }
                    }
                }
            }
        }
    }

    @ViewBuilder private var moveMenu: some View {
        Menu("Move To") {
            ForEach(bookmarks.folderTree(), id: \.folder.id) { entry in
                Button(String(repeating: "    ", count: entry.depth) + entry.folder.title) {
                    bookmarks.move(node, to: entry.folder.id)
                }
                .disabled(isInvalidTarget(entry.folder.id))
            }
        }
    }

    private func isInvalidTarget(_ folder: String) -> Bool {
        switch node {
        case .bookmark(let b): b.folder == folder
        case .folder(let f): f.parent == folder || bookmarks.isFolder(folder, inside: f.id)
        }
    }
}

// MARK: - Folder menus (bar folders, overflow)

/// A folder's contents as a native menu, with submenus for subfolders, as Chrome's bar does.
struct BookmarkFolderMenuItems: View {
    let store: TabStore
    @ObservedObject var bookmarks: BookmarkStore
    let folder: String

    var body: some View {
        let children = bookmarks.children(of: folder)
        if children.isEmpty {
            Text("(empty)")
        }
        ForEach(children) { node in
            switch node {
            case .bookmark(let b):
                Button {
                    store.openBookmark(b.url, newTab: NSEvent.modifierFlags.contains(.command))
                } label: {
                    Label(node.title, systemImage: "globe")
                }
            case .folder(let f):
                Menu {
                    BookmarkFolderMenuItems(store: store, bookmarks: bookmarks, folder: f.id)
                } label: {
                    Label(f.title, systemImage: "folder")
                }
            }
        }
        if children.contains(where: { if case .bookmark = $0 { true } else { false } }) {
            Divider()
            Button("Open All") { store.openAll(inFolder: folder) }
        }
    }
}

// MARK: - Bookmarks bar

/// The strip under the toolbar (⇧⌘B). Bookmarks open on click; folders open as menus; what doesn't
/// fit goes under », and Other bookmarks sits at the right end, as in Chrome.
struct BookmarksBar: View {
    @ObservedObject var store: TabStore
    @ObservedObject var bookmarks: BookmarkStore

    private static let font = NSFont(name: Typeface.body, size: 12) ?? .systemFont(ofSize: 12)
    private static let maxItemWidth: CGFloat = 170

    var body: some View {
        GeometryReader { geo in
            let items = bookmarks.children(of: BookmarkFolder.barID)
            let otherCount = bookmarks.children(of: BookmarkFolder.otherID).count
            let reserved: CGFloat = (otherCount > 0 ? 150 : 0) + 34
            let fit = fittingCount(items, width: geo.size.width - 20 - reserved)
            HStack(spacing: 2) {
                if items.isEmpty {
                    Text("For quick access, put your bookmarks here on the bookmarks bar.")
                        .font(.ui(TypeScale.footnote))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                    Button("Import bookmarks now…") { store.importBookmarks() }
                        .buttonStyle(.plain)
                        .font(.ui(TypeScale.footnote, .medium))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.leading, 6)
                }
                ForEach(items.prefix(fit)) { node in
                    BarItem(store: store, bookmarks: bookmarks, node: node, width: Self.itemWidth(node))
                }
                if fit < items.count {
                    Menu {
                        ForEach(items.dropFirst(fit)) { node in
                            switch node {
                            case .bookmark(let b):
                                Button(node.title) { store.openBookmark(b.url, newTab: NSEvent.modifierFlags.contains(.command)) }
                            case .folder(let f):
                                Menu(f.title) { BookmarkFolderMenuItems(store: store, bookmarks: bookmarks, folder: f.id) }
                            }
                        }
                    } label: {
                        Image(systemName: "chevron.right.2")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .padding(.horizontal, 6)
                    .help("More bookmarks")
                }
                Spacer(minLength: 0)
                if otherCount > 0 {
                    Rectangle().fill(Theme.stroke).frame(width: 1, height: 16).padding(.horizontal, 4)
                    let other = BookmarkNode.folder(bookmarks.folder(BookmarkFolder.otherID)!)
                    BarItem(store: store, bookmarks: bookmarks, node: other, width: Self.itemWidth(other))
                }
            }
            .padding(.horizontal, 10)
            .frame(height: geo.size.height)
        }
        .frame(height: 30)
        .background(Theme.chrome)
        .contextMenu {
            Button("Add Page…") { store.bookmarkEdit = .newBookmark(in: BookmarkFolder.barID) }
            Button("Add Folder…") { store.bookmarkEdit = .newFolder(in: BookmarkFolder.barID) }
            Divider()
            Button("Bookmark Manager") { store.showBookmarks() }
            Button("Hide Bookmarks Bar") { store.settings.showBookmarksBar = false }
        }
    }

    /// How many items fit, measuring each title like the bar draws it.
    private func fittingCount(_ items: [BookmarkNode], width: CGFloat) -> Int {
        var used: CGFloat = 0
        for (i, node) in items.enumerated() {
            let w = Self.itemWidth(node) + 2
            if used + w > width { return i }
            used += w
        }
        return items.count
    }

    /// Icon, gap, title and padding, capped like Chrome's bar buttons.
    static func itemWidth(_ node: BookmarkNode) -> CGFloat {
        let text = (node.title as NSString).size(withAttributes: [.font: font]).width
        return min(maxItemWidth, ceil(text) + 14 + 6 + 16 + 2)
    }

    private struct BarItem: View {
        let store: TabStore
        @ObservedObject var bookmarks: BookmarkStore
        let node: BookmarkNode
        let width: CGFloat
        @State private var hovering = false

        var body: some View {
            Group {
                switch node {
                case .bookmark(let b):
                    Button {
                        let flags = NSEvent.modifierFlags
                        store.openBookmark(b.url, newTab: flags.contains(.command), inBackground: !flags.contains(.shift))
                    } label: { label }
                    .buttonStyle(.plain)
                    .help("\(node.title)\n\(b.url.absoluteString)")
                case .folder(let f):
                    Menu {
                        BookmarkFolderMenuItems(store: store, bookmarks: bookmarks, folder: f.id)
                    } label: { label }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            }
            .onHover { hovering = $0 }
            .contextMenu {
                if case .folder(let f) = node, f.isRoot {
                    Button("Open All") { store.openAll(inFolder: f.id) }
                    Button("Bookmark Manager") { store.showBookmarks() }
                } else {
                    BookmarkContextItems(store: store, bookmarks: bookmarks, node: node)
                }
            }
        }

        private var label: some View {
            HStack(spacing: 6) {
                switch node {
                case .bookmark(let b): BookmarkIcon(url: b.url)
                case .folder: FolderIcon()
                }
                Text(node.title)
                    .font(.ui(12))
                    .foregroundStyle(hovering ? Theme.text : Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 8)
            .frame(width: width, height: 24, alignment: .leading)
            .background(Rectangle().fill(hovering ? Theme.surfaceHover : .clear))
            .contentShape(Rectangle())
        }
    }
}
