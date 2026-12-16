import AppKit
import SwiftUI

/// Editors are kept per tab, so switching tabs keeps the note, its scroll position and its undo.
@MainActor
enum NoteEditors {
    private final class Entry {
        weak var tab: BrowserTab?
        let controller: NoteEditorController
        init(tab: BrowserTab, controller: NoteEditorController) { self.tab = tab; self.controller = controller }
    }
    private static var entries: [ObjectIdentifier: Entry] = [:]

    static func controller(for tab: BrowserTab, store: TabStore) -> NoteEditorController {
        entries = entries.filter { $0.value.tab != nil && $0.value.tab?.internalPage.map(isNotes) == true }
        let key = ObjectIdentifier(tab)
        if let entry = entries[key] {
            entry.controller.store = store
            return entry.controller
        }
        let controller = NoteEditorController(dataStore: store.isTor ? store.dataStore : nil)
        controller.store = store
        entries[key] = Entry(tab: tab, controller: controller)
        return controller
    }

    /// Saves every open editor, before the app quits.
    static func flushAll() {
        for entry in entries.values { entry.controller.flush() }
    }

    private static func isNotes(_ page: InternalPage) -> Bool {
        switch page {
        case .notes, .markdownFile: true
        default: false
        }
    }
}

/// A request from outside the Notes tab (Finder, a link) to show one note in a window's Notes tab.
struct NoteRequest: Equatable {
    let url: URL
    let store: ObjectIdentifier
    let token = UUID()
}

// MARK: - groyp://notes

/// The Notes tab: the page tree on the left, the block editor on the right.
struct NotesPage: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    let tab: BrowserTab
    @ObservedObject private var library = NotesLibrary.shared
    @ObservedObject private var editor: NoteEditorController
    @State private var selected: URL?
    @State private var expanded: Set<String> = []
    @State private var query = ""
    @State private var renaming: String?
    @State private var dropTarget: String?
    @AppStorage("notes.sidebarWidth") private var sidebarWidth: Double = 260

    init(store: TabStore, tab: BrowserTab) {
        self.store = store
        self.tab = tab
        _editor = ObservedObject(wrappedValue: NoteEditors.controller(for: tab, store: store))
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: sidebarWidth)
            SidebarResizer(width: $sidebarWidth)
            ZStack {
                NoteEditorView(controller: editor)
                    .opacity(editor.document == nil ? 0 : 1)
                if editor.document == nil {
                    emptyState
                }
                if let error = editor.error {
                    VStack {
                        Spacer()
                        Text(error)
                            .font(theme.ui(TypeScale.footnote))
                            .foregroundStyle(theme.window)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(theme.controlShape.fill(theme.danger))
                            .padding(16)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(theme.window)
        .modifier(NoteTheme(editor: editor))
        .modifier(NoteExportHost(editor: editor, store: store))
        .onAppear(perform: appear)
        .onChange(of: selected) { _, url in
            guard let url else { editor.close(); return }
            editor.open(url)
            reveal(url)
        }
        .onChange(of: library.request) { _, request in
            guard let request, request.store == ObjectIdentifier(store) else { return }
            library.request = nil
            selected = request.url
        }
        .onChange(of: library.root) { _, _ in selected = library.lastOpened ?? library.allPages.first?.url }
        .onChange(of: library.revision) { _, _ in
            // The open note was moved or deleted outside Groyp Surfer.
            if let url = selected, !FileManager.default.fileExists(atPath: url.path) { selected = library.allPages.first?.url }
        }
        .onDisappear { editor.flush() }
    }

    private func appear() {
        editor.store = store
        editor.onMoved = { url in selected = url }
        editor.onOpenNote = { url in
            if library.contains(url) { selected = url } else { store.openMarkdownFile(url) }
        }
        if let request = library.request, request.store == ObjectIdentifier(store) {
            library.request = nil
            selected = request.url
        } else if let current = editor.document?.url {
            selected = current
        } else {
            library.seedIfEmpty()
            selected = library.lastOpened ?? library.allPages.first?.url
        }
        if let url = selected { editor.open(url); reveal(url) }
    }

    /// Opens the folders down to a note so it shows in the tree.
    private func reveal(_ url: URL) {
        var dir = url.deletingLastPathComponent()
        let root = library.root.standardizedFileURL.path
        while dir.standardizedFileURL.path.count > root.count {
            let page = NotesLibrary.extensions.lazy.map { dir.appendingPathExtension($0) }.first { FileManager.default.fileExists(atPath: $0.path) }
            expanded.insert((page ?? dir).path)
            dir = dir.deletingLastPathComponent()
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("Notes")
                    .font(theme.display(17))
                    .labelCase(tracking: 1.2)
                    .foregroundStyle(theme.text)
                Spacer()
                iconButton(.folderPlus, help: "New folder") { newFolder(in: nil) }
                iconButton(.squarePen, help: "New page") { newPage(in: nil) }
            }
            .padding(.horizontal, 14)
            .padding(.top, 18)
            .padding(.bottom, 10)

            searchField
                .padding(.horizontal, 12)
                .padding(.bottom, 8)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if query.isEmpty {
                        if library.tree.isEmpty {
                            Text("No notes yet")
                                .font(theme.ui(TypeScale.footnote))
                                .foregroundStyle(theme.textTertiary)
                                .padding(.horizontal, 16).padding(.vertical, 10)
                        }
                        ForEach(library.tree) { node in
                            rows(node, depth: 0)
                        }
                    } else {
                        let hits = library.search(query)
                        if hits.isEmpty {
                            Text("No notes match")
                                .font(theme.ui(TypeScale.footnote))
                                .foregroundStyle(theme.textTertiary)
                                .padding(.horizontal, 16).padding(.vertical, 10)
                        }
                        ForEach(hits) { hit in searchRow(hit) }
                    }
                    Color.clear.frame(height: 40)
                        .contentShape(Rectangle())
                        .dropDestination(for: String.self) { items, _ in drop(items, into: nil) } isTargeted: { dropTarget = $0 ? "" : nil }
                        .overlay(alignment: .top) { if dropTarget == "" { Rectangle().fill(theme.text).frame(height: 1.5) } }
                }
                .padding(.horizontal, 6)
            }
            .scrollIndicators(.automatic)

            Rectangle().fill(theme.stroke).frame(height: 1)
            folderFooter
        }
        .background(theme.chrome)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Icon(.search, size: 13).foregroundStyle(theme.textTertiary)
            TextField("Search notes", text: $query)
                .textFieldStyle(.plain)
                .font(theme.ui(TypeScale.body))
                .foregroundStyle(theme.text)
                .onExitCommand { query = "" }
            if !query.isEmpty {
                Button { query = "" } label: { Icon(.circleX, size: 13).foregroundStyle(theme.textTertiary) }
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(theme.controlShape.fill(theme.surface))
        .overlay(theme.controlShape.strokeBorder(theme.stroke))
    }

    private var folderFooter: some View {
        HStack(spacing: 6) {
            Icon(.folder, size: 13).foregroundStyle(theme.textTertiary)
            Text(library.displayPath)
                .font(theme.ui(TypeScale.caption))
                .foregroundStyle(theme.textTertiary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(library.root.path)
            Spacer(minLength: 4)
            Menu {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([library.root]) }
                Button("Choose Folder…") { library.chooseFolder(in: store.window) }
                if !library.isDefaultFolder {
                    Button("Use ~/Documents/Groyp Surfer Notes") { library.useDefaultFolder() }
                }
            } label: {
                Icon(.ellipsis, size: 14).foregroundStyle(theme.textSecondary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Notes folder")
        }
        .padding(.horizontal, 14)
        .frame(height: 34)
    }

    private func iconButton(_ icon: Lucide, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Icon(icon, size: 15)
                .foregroundStyle(theme.textSecondary)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(NoteRowButtonStyle())
        .help(help)
    }

    // MARK: Tree rows

    private func rows(_ node: NoteNode, depth: Int) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 0) {
            NoteTreeRow(
                node: node, depth: depth,
                isSelected: selected?.standardizedFileURL == node.url.standardizedFileURL,
                isExpanded: expanded.contains(node.id),
                isRenaming: renaming == node.id,
                isDropTarget: dropTarget == node.id,
                onSelect: {
                    if node.kind == .page { selected = node.url } else { toggle(node) }
                },
                onToggle: { toggle(node) },
                onAdd: { newPage(in: node) },
                onRename: { title in rename(node, to: title) },
                onCancelRename: { renaming = nil },
                onBeginRename: { renaming = node.id },
                menu: { AnyView(menu(for: node)) }
            )
            .draggable(node.url.path)
            .dropDestination(for: String.self) { items, _ in
                // Only folders hold other notes; pages don't nest.
                node.kind == .folder ? drop(items, into: node) : false
            } isTargeted: { on in
                if on && node.kind == .folder { dropTarget = node.id } else if dropTarget == node.id { dropTarget = nil }
            }
            if expanded.contains(node.id) {
                if node.children.isEmpty, node.kind == .folder {
                    Text("Empty")
                        .font(theme.ui(TypeScale.caption))
                        .foregroundStyle(theme.textTertiary)
                        .padding(.leading, CGFloat(depth + 1) * 14 + 30)
                        .frame(height: 24)
                }
                ForEach(node.children) { child in rows(child, depth: depth + 1) }
            }
        })
    }

    @ViewBuilder
    private func menu(for node: NoteNode) -> some View {
        if node.kind == .folder {
            Button("New Page Here") { newPage(in: node) }
            Button("New Folder Inside") { newFolder(in: node) }
            Divider()
        }
        Button("Rename") { renaming = node.id }
        if node.kind == .page {
            Button("Export…") {
                selected = node.url
                editor.open(node.url)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { editor.exportRequest += 1 }
            }
        }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([node.url]) }
        if node.kind == .page {
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(node.url.path, forType: .string)
            }
        }
        if node.url.deletingLastPathComponent().standardizedFileURL != library.root.standardizedFileURL {
            Button("Move to Top Level") { move(node, into: nil) }
        }
        Divider()
        Button("Move to Trash", role: .destructive) { trash(node) }
    }

    private func searchRow(_ hit: NotesLibrary.SearchHit) -> some View {
        Button {
            selected = hit.node.url
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Icon(.fileText, size: 14).foregroundStyle(theme.textSecondary)
                    Text(hit.node.name).font(theme.ui(TypeScale.body)).foregroundStyle(theme.text).lineLimit(1)
                }
                let path = library.relativePath(of: hit.node.url.deletingLastPathComponent())
                if !path.isEmpty, !path.hasPrefix("/") {
                    Text(path).font(theme.ui(TypeScale.caption)).foregroundStyle(theme.textTertiary).lineLimit(1).padding(.leading, 22)
                }
                if let snippet = hit.snippet {
                    Text(snippet).font(theme.ui(TypeScale.caption)).foregroundStyle(theme.textSecondary).lineLimit(2).padding(.leading, 22)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(NoteRowButtonStyle(selected: selected?.standardizedFileURL == hit.node.url.standardizedFileURL))
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Icon(.notebookPen, size: 36).foregroundStyle(theme.textTertiary)
            Text(library.problem ?? "Pick a note, or start a new one.")
                .font(theme.ui(TypeScale.callout))
                .foregroundStyle(theme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            HStack(spacing: 8) {
                Button { newPage(in: nil) } label: { Label { Text("New Page") } icon: { Icon(.squarePen, size: 14) } }
                    .buttonStyle(SettingsButtonStyle(kind: .primary))
                Button { library.chooseFolder(in: store.window) } label: { Label { Text("Choose Folder") } icon: { Icon(.folderOpen, size: 14) } }
                    .buttonStyle(SettingsButtonStyle())
            }
            .fixedSize()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.window)
    }

    // MARK: Actions

    private func toggle(_ node: NoteNode) {
        if expanded.contains(node.id) { expanded.remove(node.id) } else { expanded.insert(node.id) }
    }

    private func newPage(in parent: NoteNode?) {
        do {
            let url = try library.createPage(in: parent)
            if let parent { expanded.insert(parent.id) }
            selected = url
            editor.open(url, focus: "title")
        } catch {
            store.post(Notice(text: "Couldn’t create a page: \(error.localizedDescription)", symbol: .fileX, kind: .error))
        }
    }

    private func newFolder(in parent: NoteNode?) {
        do {
            let url = try library.createFolder(in: parent)
            if let parent { expanded.insert(parent.id) }
            renaming = url.path
        } catch {
            store.post(Notice(text: "Couldn’t create a folder: \(error.localizedDescription)", symbol: .fileX, kind: .error))
        }
    }

    private func rename(_ node: NoteNode, to title: String) {
        renaming = nil
        let wasOpen = selected?.standardizedFileURL == node.url.standardizedFileURL
        let isParentOfOpen = selected.map { $0.path.hasPrefix(node.childDirectory.path + "/") } ?? false
        editor.flush()
        do {
            let url = try library.rename(node, to: title)
            if expanded.remove(node.id) != nil { expanded.insert(url.path) }
            if wasOpen {
                editor.close()
                selected = url
            } else if isParentOfOpen, let old = selected {
                let rest = old.path.dropFirst(node.childDirectory.path.count)
                let newDir = node.kind == .folder ? url : url.deletingPathExtension()
                editor.close()
                selected = URL(fileURLWithPath: newDir.path + rest)
            }
        } catch {
            store.post(Notice(text: "Couldn’t rename: \(error.localizedDescription)", symbol: .fileX, kind: .error))
        }
    }

    private func drop(_ paths: [String], into parent: NoteNode?) -> Bool {
        dropTarget = nil
        var moved = false
        for path in paths {
            guard let node = library.node(for: URL(fileURLWithPath: path)) else { continue }
            move(node, into: parent)
            moved = true
        }
        return moved
    }

    private func move(_ node: NoteNode, into parent: NoteNode?) {
        let affectsOpen = selected.map { $0.standardizedFileURL == node.url.standardizedFileURL || $0.path.hasPrefix(node.childDirectory.path + "/") } ?? false
        editor.flush()
        do {
            let url = try library.move(node, into: parent)
            if let parent { expanded.insert(parent.id) }
            if affectsOpen, let old = selected {
                editor.close()
                if old.standardizedFileURL == node.url.standardizedFileURL { selected = url }
                else {
                    let newDir = node.kind == .folder ? url : url.deletingPathExtension()
                    selected = URL(fileURLWithPath: newDir.path + old.path.dropFirst(node.childDirectory.path.count))
                }
            }
        } catch {
            store.post(Notice(text: "Couldn’t move: \(error.localizedDescription)", symbol: .fileX, kind: .error))
        }
    }

    private func trash(_ node: NoteNode) {
        let affectsOpen = selected.map { $0.standardizedFileURL == node.url.standardizedFileURL || $0.path.hasPrefix(node.childDirectory.path + "/") } ?? false
        if affectsOpen { editor.flush(); editor.close() }
        do {
            let items = try library.trash(node)
            if affectsOpen { selected = library.allPages.first?.url }
            store.post(Notice(text: "Moved “\(node.name)” to the Trash", symbol: .trash, kind: .info, actionTitle: "Undo") {
                library.restore(items)
            })
        } catch {
            store.post(Notice(text: "Couldn’t move to the Trash: \(error.localizedDescription)", symbol: .fileX, kind: .error))
        }
    }
}

// MARK: - A Markdown file opened from Finder

/// A .md file from anywhere on the Mac, rendered and editable, saved back to the same file.
struct MarkdownFilePage: View {
    @Environment(\.theme) private var theme
    @ObservedObject var store: TabStore
    let tab: BrowserTab
    let url: URL
    @ObservedObject private var editor: NoteEditorController
    @ObservedObject private var library = NotesLibrary.shared

    init(store: TabStore, tab: BrowserTab, url: URL) {
        self.store = store
        self.tab = tab
        self.url = url
        _editor = ObservedObject(wrappedValue: NoteEditors.controller(for: tab, store: store))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Icon(.fileText, size: 14).foregroundStyle(theme.textSecondary)
                Text(displayPath)
                    .font(theme.ui(TypeScale.footnote))
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(url.path)
                Spacer()
                Text("Saved to this file as you type")
                    .font(theme.ui(TypeScale.caption))
                    .foregroundStyle(theme.textTertiary)
                Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
                    Label { Text("Show in Finder") } icon: { Icon(.folderOpen, size: 13) }
                }
                .buttonStyle(SettingsButtonStyle())
                .fixedSize()
                Button { copyToNotes() } label: {
                    Label { Text("Copy to Notes") } icon: { Icon(.notebookPen, size: 13) }
                }
                .buttonStyle(SettingsButtonStyle())
                .fixedSize()
                .help("Add a copy of this file to your notes folder")
            }
            .padding(.horizontal, 16)
            .frame(height: 44)
            Rectangle().fill(theme.stroke).frame(height: 1)
            ZStack {
                NoteEditorView(controller: editor)
                if let error = editor.error {
                    VStack {
                        Spacer()
                        Text(error)
                            .font(theme.ui(TypeScale.footnote))
                            .foregroundStyle(theme.window)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(theme.controlShape.fill(theme.danger))
                            .padding(16)
                    }
                }
            }
        }
        .background(theme.window)
        .modifier(NoteTheme(editor: editor))
        .modifier(NoteExportHost(editor: editor, store: store))
        .onAppear {
            editor.store = store
            editor.onOpenNote = { target in
                if library.contains(target) { store.openNote(target) } else { store.openMarkdownFile(target) }
            }
            editor.open(url)
        }
        .onChange(of: url) { _, url in editor.open(url) }
        .onDisappear { editor.flush() }
    }

    private var displayPath: String {
        let home = NotesLibrary.realHome.path
        return url.path.hasPrefix(home) ? "~" + url.path.dropFirst(home.count) : url.path
    }

    private func copyToNotes() {
        editor.flush()
        let text = library.read(url) ?? ""
        do {
            let copy = try library.createPage(title: url.deletingPathExtension().lastPathComponent, content: text)
            store.openNote(copy)
        } catch {
            store.post(Notice(text: "Couldn’t copy: \(error.localizedDescription)", symbol: .fileX, kind: .error))
        }
    }
}

// MARK: - Pieces

/// Passes the window's theme to the editor page, and again whenever it changes.
private struct NoteTheme: ViewModifier {
    @Environment(\.theme) private var theme
    let editor: NoteEditorController

    func body(content: Content) -> some View {
        content
            .onAppear { editor.applyTheme(theme, fonts: theme.spec.fonts) }
            .onChange(of: theme) { _, new in editor.applyTheme(new, fonts: new.spec.fonts) }
    }
}

private struct NoteTreeRow: View {
    @Environment(\.theme) private var theme
    let node: NoteNode
    let depth: Int
    let isSelected: Bool
    let isExpanded: Bool
    let isRenaming: Bool
    let isDropTarget: Bool
    let onSelect: () -> Void
    let onToggle: () -> Void
    let onAdd: () -> Void
    let onRename: (String) -> Void
    let onCancelRename: () -> Void
    let onBeginRename: () -> Void
    let menu: () -> AnyView
    @State private var hovering = false
    @State private var draft = ""
    @FocusState private var fieldFocused: Bool

    private var hasChildren: Bool { !node.children.isEmpty || node.kind == .folder }

    var body: some View {
        HStack(spacing: 4) {
            Color.clear.frame(width: CGFloat(depth) * 14, height: 1)
            Button(action: onToggle) {
                Icon(isExpanded ? .chevronDown : .chevronRight, size: 12)
                    .foregroundStyle(theme.textTertiary)
                    .frame(width: 18, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(hasChildren ? 1 : 0)
            .disabled(!hasChildren)
            Icon(node.kind == .folder ? (isExpanded ? .folderOpen : .folder) : .fileText, size: 14)
                .foregroundStyle(isSelected ? theme.text : theme.textSecondary)
            if isRenaming {
                TextField("Name", text: $draft)
                    .textFieldStyle(.plain)
                    .font(theme.ui(TypeScale.body))
                    .foregroundStyle(theme.text)
                    .focused($fieldFocused)
                    .onSubmit { onRename(draft) }
                    .onExitCommand { onCancelRename() }
                    .onAppear { draft = node.name; fieldFocused = true }
                    .onChange(of: fieldFocused) { _, focused in if !focused { onRename(draft) } }
                    .padding(.horizontal, 4)
                    .background(theme.controlShape.fill(theme.surface))
                    .overlay(theme.controlShape.strokeBorder(theme.text))
            } else {
                Text(node.name)
                    .font(theme.ui(TypeScale.body, isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? theme.text : theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 2)
            if hovering && !isRenaming {
                Menu { menu() } label: {
                    Icon(.ellipsis, size: 13).foregroundStyle(theme.textTertiary).frame(width: 20, height: 20)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("More")
                if node.kind == .folder {
                Button(action: onAdd) {
                    Icon(.plus, size: 13).foregroundStyle(theme.textTertiary).frame(width: 20, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Add a page to this folder")
                }
            }
        }
        .padding(.trailing, 6)
        .frame(height: 28)
        .background(
            theme.controlShape.fill(isSelected ? theme.surfaceHover : hovering ? theme.surface : .clear)
        )
        .overlay(isDropTarget ? theme.controlShape.strokeBorder(theme.text, lineWidth: 1.5) : nil)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { onBeginRename() }
        .onTapGesture(perform: onSelect)
        .onHover { hovering = $0 }
        .contextMenu { menu() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(node.name)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }
}

private struct NoteRowButtonStyle: ButtonStyle {
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        Styled(configuration: configuration, selected: selected)
    }

    private struct Styled: View {
        @Environment(\.theme) private var theme
        let configuration: Configuration
        let selected: Bool
        @State private var hovering = false
        var body: some View {
            configuration.label
                .background(theme.controlShape.fill(selected ? theme.surfaceHover : hovering ? theme.surface : .clear))
                .opacity(configuration.isPressed ? 0.7 : 1)
                .onHover { hovering = $0 }
        }
    }
}

/// The thin line between the tree and the editor; drag it to change the tree's width.
private struct SidebarResizer: View {
    @Environment(\.theme) private var theme
    @Binding var width: Double
    @State private var start: Double?

    var body: some View {
        Rectangle()
            .fill(theme.stroke)
            .frame(width: 1)
            .overlay(
                Color.clear
                    .frame(width: 8)
                    .contentShape(Rectangle())
                    .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                    .gesture(DragGesture(minimumDistance: 1)
                        .onChanged { value in
                            if start == nil { start = width }
                            width = min(460, max(190, (start ?? width) + value.translation.width))
                        }
                        .onEnded { _ in start = nil })
            )
    }
}
