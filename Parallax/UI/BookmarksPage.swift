import SwiftUI
import AppKit

/// parallax://bookmarks — the bookmark manager: folders on the left, the open folder on the right,
/// search across everything, drag to reorder or move, and import or export.
struct BookmarksPage: View {
    @ObservedObject var store: TabStore
    @State private var query = ""
    @State private var folder = BookmarkFolder.barID

    var body: some View {
        BrowserPageFrame(title: "Bookmarks", searchPrompt: "Search bookmarks", query: $query) {
            if let bookmarks = store.bookmarks {
                HStack(spacing: 8) {
                    Button("Add Folder") { store.bookmarkEdit = .newFolder(in: folder) }
                        .buttonStyle(SettingsButtonStyle())
                    Menu {
                        Button("Add Page…") { store.bookmarkEdit = .newBookmark(in: folder) }
                        Divider()
                        Button("Import Bookmarks…") { store.importBookmarks() }
                        Button("Import from Chrome…") { store.importFromBrowser() }
                        Button("Export Bookmarks…") { store.exportBookmarks() }
                            .disabled(bookmarks.bookmarks.isEmpty)
                    } label: {
                        Lucide.ellipsis.image(size: 16)
                    }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                    .buttonStyle(SettingsButtonStyle())
                    .help("More")
                }
                .fixedSize()
            }
        } content: {
            if let bookmarks = store.bookmarks {
                ManagerBody(store: store, bookmarks: bookmarks, query: query, folder: $folder)
            } else {
                BrowserPageEmpty(symbol: .eyeOff, text: "Private windows don’t keep bookmarks.")
            }
        }
    }
}

private struct ManagerBody: View {
    @Environment(\.theme) private var theme
    let store: TabStore
    @ObservedObject var bookmarks: BookmarkStore
    let query: String
    @Binding var folder: String

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            sidebar
            VStack(alignment: .leading, spacing: 10) {
                if searching {
                    results
                } else {
                    folderContents
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onChange(of: bookmarks.folders) { _, _ in
            if !bookmarks.folderExists(folder) { folder = BookmarkFolder.barID }
        }
    }

    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(bookmarks.folderTree(), id: \.folder.id) { entry in
                SidebarFolderRow(store: store, bookmarks: bookmarks, folder: entry.folder, depth: entry.depth,
                                 isSelected: !searching && folder == entry.folder.id) {
                    folder = entry.folder.id
                }
            }
        }
        .frame(width: 220, alignment: .leading)
    }

    // MARK: Folder

    @ViewBuilder private var folderContents: some View {
        let children = bookmarks.children(of: folder)
        HStack {
            Text(bookmarks.title(ofFolder: folder))
                .font(theme.ui(TypeScale.footnote, .semibold))
                .labelCase(tracking: 1.2)
                .foregroundStyle(theme.textTertiary)
            Spacer()
            if !bookmarks.allBookmarks(in: folder).isEmpty {
                Button("Open All") { store.openAll(inFolder: folder) }
                    .buttonStyle(.plain)
                    .font(theme.ui(TypeScale.footnote, .medium))
                    .foregroundStyle(theme.textSecondary)
            }
        }
        if children.isEmpty {
            VStack(spacing: 6) {
                Text("This folder is empty.")
                    .font(theme.ui(TypeScale.callout))
                    .foregroundStyle(theme.textSecondary)
                Text("Drag bookmarks here, or use Add Folder and Add Page.")
                    .font(theme.ui(TypeScale.footnote))
                    .foregroundStyle(theme.textTertiary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
            .background(theme.cardShape.fill(theme.surface))
            .clipShape(theme.cardShape)
            .overlay(theme.cardShape.strokeBorder(theme.stroke))
            .dropDestination(for: String.self) { ids, _ in drop(ids, into: folder, at: nil) }
        } else {
            VStack(spacing: 0) {
                ForEach(Array(children.enumerated()), id: \.element.id) { index, node in
                    if index > 0 { RowDivider() }
                    ManagerRow(store: store, bookmarks: bookmarks, node: node, showsFolderPath: false) {
                        if case .folder(let f) = node { folder = f.id }
                    }
                    .draggable(node.id)
                    .dropDestination(for: String.self) { ids, _ in drop(ids, into: folder, at: index) }
                }
            }
            .background(theme.cardShape.fill(theme.surface))
            .clipShape(theme.cardShape)
            .overlay(theme.cardShape.strokeBorder(theme.stroke))
            Text("Drag rows to reorder them, or onto a folder on the left to move them. Right-click for more.")
                .font(theme.ui(TypeScale.footnote))
                .foregroundStyle(theme.textTertiary)
        }
    }

    // MARK: Search

    @ViewBuilder private var results: some View {
        let hits = bookmarks.browse(matching: query)
        Text("Search results")
            .font(theme.ui(TypeScale.footnote, .semibold))
            .labelCase(tracking: 1.2)
            .foregroundStyle(theme.textTertiary)
        if hits.isEmpty {
            BrowserPageEmpty(symbol: .star, text: "No bookmarks match “\(query)”.")
        } else {
            VStack(spacing: 0) {
                ForEach(Array(hits.enumerated()), id: \.element.id) { index, b in
                    if index > 0 { RowDivider() }
                    ManagerRow(store: store, bookmarks: bookmarks, node: .bookmark(b), showsFolderPath: true) {}
                }
            }
            .background(theme.cardShape.fill(theme.surface))
            .clipShape(theme.cardShape)
            .overlay(theme.cardShape.strokeBorder(theme.stroke))
        }
    }

    private func drop(_ ids: [String], into parent: String, at index: Int?) -> Bool {
        var moved = false
        for id in ids {
            guard let node = node(for: id) else { continue }
            bookmarks.move(node, to: parent, at: index)
            moved = true
        }
        return moved
    }

    private func node(for id: String) -> BookmarkNode? {
        if id.hasPrefix("folder:") {
            return bookmarks.folders.first { "folder:" + $0.id == id }.map(BookmarkNode.folder)
        }
        return bookmarks.bookmarks.first { "bookmark:" + $0.id == id }.map(BookmarkNode.bookmark)
    }

    // MARK: Rows

    private struct SidebarFolderRow: View {
        @Environment(\.theme) private var theme
        let store: TabStore
        @ObservedObject var bookmarks: BookmarkStore
        let folder: BookmarkFolder
        let depth: Int
        let isSelected: Bool
        let select: () -> Void
        @State private var hovering = false
        @State private var targeted = false

        var body: some View {
            Button(action: select) {
                HStack(spacing: 8) {
                    Icon(folder.id == BookmarkFolder.barID ? .panelTop : (isSelected ? .folderFill : .folder), size: 14)
                        .frame(width: 16)
                    Text(folder.title)
                        .font(theme.ui(TypeScale.body, isSelected ? .semibold : .regular))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(isSelected || hovering ? theme.text : theme.textSecondary)
                .padding(.leading, 12 + CGFloat(depth) * 14)
                .padding(.trailing, 8)
                .frame(height: 32)
                .background(theme.controlShape.fill(targeted ? theme.surfaceRaised : (isSelected ? theme.surfaceRaised : (hovering ? theme.surfaceHover : .clear))))
                .overlay(alignment: .leading) {
                    if isSelected || targeted { Rectangle().fill(theme.glow).frame(width: 2) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .dropDestination(for: String.self) { ids, _ in
                var moved = false
                for id in ids {
                    if id.hasPrefix("folder:"), let f = bookmarks.folders.first(where: { "folder:" + $0.id == id }) {
                        bookmarks.move(.folder(f), to: folder.id); moved = true
                    } else if let b = bookmarks.bookmarks.first(where: { "bookmark:" + $0.id == id }) {
                        bookmarks.move(.bookmark(b), to: folder.id); moved = true
                    }
                }
                return moved
            } isTargeted: { targeted = $0 }
            .contextMenu {
                if folder.isRoot {
                    Button("Open All") { store.openAll(inFolder: folder.id) }
                    Button("New Folder…") { store.bookmarkEdit = .newFolder(in: folder.id) }
                } else {
                    BookmarkContextItems(store: store, bookmarks: bookmarks, node: .folder(folder))
                }
            }
        }
    }

    private struct ManagerRow: View {
        @Environment(\.theme) private var theme
        let store: TabStore
        @ObservedObject var bookmarks: BookmarkStore
        let node: BookmarkNode
        let showsFolderPath: Bool
        let openFolder: () -> Void
        @State private var hovering = false

        var body: some View {
            HStack(spacing: 12) {
                Button(action: open) {
                    HStack(spacing: 12) {
                        switch node {
                        case .bookmark(let b): BookmarkIcon(url: b.url, size: 16)
                        case .folder: FolderIcon(size: 16)
                        }
                        Text(node.title)
                            .font(theme.ui(TypeScale.body, .medium))
                            .foregroundStyle(theme.text)
                            .lineLimit(1)
                            .layoutPriority(1)
                        detail
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 9)
                    .padding(.leading, 14)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                HStack(spacing: 2) {
                    switch node {
                    case .bookmark(let b):
                        ChromeButton(symbol: .pencil, help: "Edit", size: 24) { store.bookmarkEdit = .bookmark(b.url) }
                    case .folder(let f):
                        ChromeButton(symbol: .pencil, help: "Rename", size: 24) { store.bookmarkEdit = .folder(f.id) }
                    }
                    Menu {
                        BookmarkContextItems(store: store, bookmarks: bookmarks, node: node)
                    } label: {
                        Lucide.ellipsis.image(size: 15)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .frame(width: 24)
                }
                .opacity(hovering ? 1 : 0)
                .padding(.trailing, 10)
            }
            .background(theme.controlShape.fill(hovering ? theme.surfaceHover : .clear))
            .overlay(alignment: .leading) {
                if hovering { Rectangle().fill(theme.glow).frame(width: 2) }
            }
            .onHover { hovering = $0 }
            .contextMenu { BookmarkContextItems(store: store, bookmarks: bookmarks, node: node) }
        }

        @ViewBuilder private var detail: some View {
            switch node {
            case .bookmark(let b):
                Text(showsFolderPath ? "\(HostDisplay.string(for: b.url))  ·  \(bookmarks.title(ofFolder: b.folder))"
                                     : HostDisplay.string(for: b.url))
                    .font(theme.dataMono(TypeScale.caption))
                    .foregroundStyle(theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            case .folder(let f):
                let count = bookmarks.children(of: f.id).count
                Text("\(count) item\(count == 1 ? "" : "s")")
                    .font(theme.ui(TypeScale.caption))
                    .foregroundStyle(theme.textTertiary)
            }
        }

        private func open() {
            switch node {
            case .bookmark(let b): openFromBrowserPage(b.url, store: store)
            case .folder: openFolder()
            }
        }
    }
}
