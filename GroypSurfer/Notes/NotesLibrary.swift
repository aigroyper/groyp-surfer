import AppKit
import Combine
import CoreServices
import UniformTypeIdentifiers

/// One page or folder in the notes tree.
///
/// A page is a Markdown file. Its subpages live in a folder of the same name next to it, the way a
/// Notion export lays them out: `Projects.md` and `Projects/Ideas.md`. A folder with no Markdown file
/// of its own name is a plain folder.
struct NoteNode: Identifiable, Hashable {
    enum Kind: Hashable { case page, folder }
    let kind: Kind
    /// The Markdown file for a page, the directory for a folder.
    let url: URL
    let name: String
    var children: [NoteNode]

    var id: String { url.path }
    /// Where this node's children live (the page's same-name folder, or the folder itself).
    var childDirectory: URL {
        kind == .folder ? url : url.deletingPathExtension()
    }
}

/// The folder of plain Markdown files behind Notes. Nothing leaves the Mac: no account, no sync.
///
/// The default folder is ~/Documents/Groyp Surfer Notes, which the app's sandbox may use by name. Before
/// the rename it was ~/Documents/Parallax Notes; that folder is renamed to the new name at launch (see
/// `RenamedFolder`). Any other folder is one the person picked, kept with a security-scoped bookmark.
@MainActor
final class NotesLibrary: ObservableObject {
    static let shared: NotesLibrary = {
        // Scripted runs keep their own folder and their own remembered state.
        if argumentFolder != nil, let suite = UserDefaults(suiteName: "local.groyp.notes-test") {
            suite.removePersistentDomain(forName: "local.groyp.notes-test")
            return NotesLibrary(defaults: suite)
        }
        return NotesLibrary()
    }()

    nonisolated static let extensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn"]
    /// Pasted and dropped images go here, under the notes folder. The sidebar leaves it out.
    static let attachmentsFolder = "Attachments"
    private static let bookmarkKey = "notes.folderBookmark"
    private static let lastOpenedKey = "notes.lastOpened"

    @Published private(set) var root: URL
    @Published private(set) var tree: [NoteNode] = []
    /// Bumped when files change on disk, so open editors can check theirs.
    @Published private(set) var revision = 0
    @Published private(set) var problem: String?
    /// A note some window's Notes tab should show (opened from Finder or a link).
    @Published var request: NoteRequest?

    private var scoped: URL?
    private var stream: FSEventStreamRef?
    private var rescanWork: DispatchWorkItem?
    private let defaults: UserDefaults
    /// Paths Groyp Surfer wrote itself in the last moment, so their file events don't reload the editor.
    private var ownWrites: [String: Date] = [:]
    let changedPaths = PassthroughSubject<[String], Never>()

    init(defaults: UserDefaults = .standard, root override: URL? = nil) {
        self.defaults = defaults
        if let override {
            root = override
        } else if let path = Self.argumentFolder {
            root = URL(fileURLWithPath: path, isDirectory: true)
        } else if let data = defaults.data(forKey: Self.bookmarkKey),
                  let url = Self.resolveBookmark(data) {
            root = url
            if url.startAccessingSecurityScopedResource() { scoped = url }
        } else {
            // A bookmark that no longer resolves is still the person's own choice: the old folder stays put.
            root = Self.defaultFolderInUse(customFolderChosen: defaults.data(forKey: Self.bookmarkKey) != nil)
        }
        prepare()
    }

    /// `-NotesFolder <path>` points tests and scripted runs at a folder of their own.
    private static var argumentFolder: String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-NotesFolder"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    /// ~/Documents/Groyp Surfer Notes in the real home folder, not the sandbox container.
    static var defaultFolder: URL {
        realHome.appendingPathComponent("Documents/Groyp Surfer Notes", isDirectory: true)
    }

    /// The default folder before the app was renamed. The entitlements still name it, so it can be renamed.
    static var legacyDefaultFolder: URL {
        realHome.appendingPathComponent("Documents/Parallax Notes", isDirectory: true)
    }

    /// Run at launch: renames ~/Documents/Parallax Notes to ~/Documents/Groyp Surfer Notes when the old
    /// one exists, the new one doesn't, and the person hasn't picked a folder of their own.
    static func renameLegacyDefaultFolder(defaults: UserDefaults = .standard) {
        guard argumentFolder == nil else { return }
        _ = defaultFolderInUse(customFolderChosen: defaults.data(forKey: bookmarkKey) != nil)
    }

    /// The new default folder, or the old one while it couldn't be renamed (or may not be, in tests).
    private static func defaultFolderInUse(customFolderChosen: Bool) -> URL {
        RenamedFolder.resolve(legacy: legacyDefaultFolder, current: defaultFolder,
                              customFolderChosen: customFolderChosen, allowMove: RenamedFolder.mayMoveRealFolders)
    }

    static var realHome: URL {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: dir), isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    var isDefaultFolder: Bool {
        let path = root.standardizedFileURL.path
        return path == Self.defaultFolder.standardizedFileURL.path || path == Self.legacyDefaultFolder.standardizedFileURL.path
    }

    /// The folder as a person reads it: ~/Documents/Groyp Surfer Notes.
    var displayPath: String {
        let home = Self.realHome.path
        let path = root.path
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }

    private static func resolveBookmark(_ data: Data) -> URL? {
        var stale = false
        return try? URL(resolvingBookmarkData: data, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale)
    }

    private func prepare() {
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            problem = nil
        } catch {
            problem = "Groyp Surfer can’t use \(displayPath): \(error.localizedDescription)"
        }
        rescan()
        startWatching()
    }

    // MARK: Folder choice

    func chooseFolder(in window: NSWindow?) {
        let panel = NSOpenPanel()
        panel.title = "Notes Folder"
        panel.message = "Choose the folder that holds your notes. Groyp Surfer keeps every note there as a plain Markdown file."
        panel.prompt = "Use Folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = root.deletingLastPathComponent()
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.use(folder: url)
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: finish) } else { finish(panel.runModal()) }
    }

    func use(folder url: URL) {
        if let data = try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) {
            defaults.set(data, forKey: Self.bookmarkKey)
        }
        switchTo(url, scope: true)
    }

    func useDefaultFolder() {
        defaults.removeObject(forKey: Self.bookmarkKey)
        switchTo(Self.defaultFolderInUse(customFolderChosen: false), scope: false)
    }

    private func switchTo(_ url: URL, scope: Bool) {
        stopWatching()
        scoped?.stopAccessingSecurityScopedResource()
        scoped = nil
        if scope, url.startAccessingSecurityScopedResource() { scoped = url }
        root = url
        defaults.removeObject(forKey: Self.lastOpenedKey)
        prepare()
    }

    // MARK: Tree

    func rescan() {
        tree = Self.scan(root, isRoot: true)
        revision += 1
    }

    static func scan(_ dir: URL, isRoot: Bool = false) -> [NoteNode] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey],
                                                       options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var pages: [String: URL] = [:]
        var dirs: [String: URL] = [:]
        for item in items {
            let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if isDir {
                if isRoot && item.lastPathComponent == attachmentsFolder { continue }
                dirs[item.lastPathComponent] = item
            } else if extensions.contains(item.pathExtension.lowercased()) {
                pages[item.deletingPathExtension().lastPathComponent] = item
            }
        }
        var nodes: [NoteNode] = []
        for (name, url) in pages {
            let children = dirs[name].map { scan($0) } ?? []
            nodes.append(NoteNode(kind: .page, url: url, name: name, children: children))
        }
        for (name, url) in dirs where pages[name] == nil {
            nodes.append(NoteNode(kind: .folder, url: url, name: name, children: scan(url)))
        }
        return nodes.sorted { a, b in
            if a.kind != b.kind { return a.kind == .folder }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    func node(for url: URL) -> NoteNode? {
        let path = url.standardizedFileURL.path
        func find(_ nodes: [NoteNode]) -> NoteNode? {
            for n in nodes {
                if n.url.standardizedFileURL.path == path { return n }
                if let hit = find(n.children) { return hit }
            }
            return nil
        }
        return find(tree)
    }

    /// Every page, depth first, for search and the "last opened" fallback.
    var allPages: [NoteNode] {
        var out: [NoteNode] = []
        func walk(_ nodes: [NoteNode]) {
            for n in nodes {
                if n.kind == .page { out.append(n) }
                walk(n.children)
            }
        }
        walk(tree)
        return out
    }

    func contains(_ url: URL) -> Bool {
        let base = root.standardizedFileURL.resolvingSymlinksInPath().path
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        return path == base || path.hasPrefix(base.hasSuffix("/") ? base : base + "/")
    }

    // MARK: Last opened

    var lastOpened: URL? {
        get {
            guard let rel = defaults.string(forKey: Self.lastOpenedKey) else { return nil }
            let url = root.appendingPathComponent(rel)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
        set {
            guard let newValue, contains(newValue) else { defaults.removeObject(forKey: Self.lastOpenedKey); return }
            defaults.set(relativePath(of: newValue), forKey: Self.lastOpenedKey)
        }
    }

    func relativePath(of url: URL) -> String {
        let base = root.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(base) else { return path }
        return String(path.dropFirst(base.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    // MARK: First run

    private static let seededKey = "notes.seeded"

    /// The first time Notes opens on an empty folder, it starts with one page that shows the basics.
    func seedIfEmpty() {
        guard !defaults.bool(forKey: Self.seededKey) else { return }
        defaults.set(true, forKey: Self.seededKey)
        guard tree.isEmpty, problem == nil else { return }
        _ = try? createPage(title: "Getting Started", content: Self.welcome)
    }

    static let welcome = """
    Every page here is a plain Markdown file in your notes folder. Nothing is synced or uploaded.

    ## Writing

    - Write as in any document. The toolbar above has headings, lists, to-dos, quotes, code, tables, dividers and images.
    - Or type Markdown as you go: `# ` for a heading, `- ` for a list, `[] ` for a to-do, `> ` for a quote, ```` ``` ```` for code, `---` for a divider.
    - Make text **bold** with ⌘B, *italic* with ⌘I, `code` with ⌘E, or a [link](https://example.com) with ⌘K.

    ## Pages

    - [ ] Add a page with the pen at the top of the sidebar.
    - [ ] Make a folder with the folder button and hover it to add pages.
    - [ ] Drag pages onto a folder to move them there.

    > Open any .md file from Finder with Groyp Surfer and it opens here, saved back to that file.

    """

    // MARK: Changes

    /// A new page. `parent` nil puts it at the top level; a page parent puts it in that page's folder.
    @discardableResult
    func createPage(in parent: NoteNode? = nil, title: String = "Untitled", content: String = "") throws -> URL {
        let dir = parent?.childDirectory ?? root
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = uniqueURL(in: dir, name: Self.safeName(title), ext: "md")
        markOwnWrite(url)
        try Data(content.utf8).write(to: url, options: .atomic)
        rescan()
        return url
    }

    @discardableResult
    func createFolder(in parent: NoteNode? = nil, name: String = "New Folder") throws -> URL {
        let dir = parent?.childDirectory ?? root
        let url = uniqueURL(in: dir, name: Self.safeName(name), ext: nil)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        rescan()
        return url
    }

    /// Renames a page (with its subpage folder) or a folder. Returns the new URL.
    @discardableResult
    func rename(_ node: NoteNode, to title: String) throws -> URL {
        let name = Self.safeName(title)
        guard name != node.name else { return node.url }
        let parent = node.url.deletingLastPathComponent()
        let fm = FileManager.default
        if node.kind == .folder {
            let target = uniqueURL(in: parent, name: name, ext: nil, except: node.url)
            try fm.moveItem(at: node.url, to: target)
            rescan()
            return target
        }
        let ext = node.url.pathExtension.isEmpty ? "md" : node.url.pathExtension
        let target = uniqueURL(in: parent, name: name, ext: ext, except: node.url)
        let oldDir = node.url.deletingPathExtension()
        let newDir = target.deletingPathExtension()
        markOwnWrite(node.url); markOwnWrite(target)
        try fm.moveItem(at: node.url, to: target)
        if fm.fileExists(atPath: oldDir.path), !fm.fileExists(atPath: newDir.path) {
            try? fm.moveItem(at: oldDir, to: newDir)
        }
        rescan()
        return target
    }

    /// Moves a page (and its subpages) or folder into another page's folder, a folder, or the top level.
    @discardableResult
    func move(_ node: NoteNode, into parent: NoteNode?) throws -> URL {
        let dir = parent?.childDirectory ?? root
        if node.kind == .folder || node.kind == .page {
            let own = node.childDirectory.standardizedFileURL.path
            if dir.standardizedFileURL.path == own || dir.standardizedFileURL.path.hasPrefix(own + "/") { return node.url }
        }
        guard dir.standardizedFileURL.path != node.url.deletingLastPathComponent().standardizedFileURL.path else { return node.url }
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = uniqueURL(in: dir, name: node.name, ext: node.kind == .page ? node.url.pathExtension : nil)
        markOwnWrite(node.url); markOwnWrite(target)
        try fm.moveItem(at: node.url, to: target)
        if node.kind == .page {
            let oldDir = node.url.deletingPathExtension()
            if fm.fileExists(atPath: oldDir.path) { try? fm.moveItem(at: oldDir, to: target.deletingPathExtension()) }
        }
        pruneEmptyFolder(node.url.deletingLastPathComponent())
        rescan()
        return target
    }

    /// Moves a page with its subpages, or a folder, to the Trash. Returns what `restore` needs to put it back.
    @discardableResult
    func trash(_ node: NoteNode) throws -> [(original: URL, trashed: URL)] {
        let fm = FileManager.default
        var moved: [(URL, URL)] = []
        var out: NSURL?
        try fm.trashItem(at: node.url, resultingItemURL: &out)
        if let out { moved.append((node.url, out as URL)) }
        if node.kind == .page {
            let dir = node.url.deletingPathExtension()
            var dirOut: NSURL?
            if fm.fileExists(atPath: dir.path), (try? fm.trashItem(at: dir, resultingItemURL: &dirOut)) != nil, let dirOut {
                moved.append((dir, dirOut as URL))
            }
        }
        pruneEmptyFolder(node.url.deletingLastPathComponent())
        rescan()
        return moved
    }

    /// Puts trashed items back where they were.
    func restore(_ items: [(original: URL, trashed: URL)]) {
        let fm = FileManager.default
        for item in items where !fm.fileExists(atPath: item.original.path) {
            try? fm.createDirectory(at: item.original.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.moveItem(at: item.trashed, to: item.original)
        }
        rescan()
    }

    /// A page's subpage folder goes away with its last subpage, so the tree doesn't grow empty folders.
    private func pruneEmptyFolder(_ dir: URL) {
        guard dir.standardizedFileURL.path != root.standardizedFileURL.path else { return }
        let siblingPage = Self.extensions.contains { ext in
            FileManager.default.fileExists(atPath: dir.appendingPathExtension(ext).path)
        }
        guard siblingPage,
              let items = try? FileManager.default.contentsOfDirectory(atPath: dir.path),
              items.filter({ !$0.hasPrefix(".") }).isEmpty else { return }
        try? FileManager.default.removeItem(at: dir)
    }

    func read(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    /// Writes a note. Files in the notes folder are replaced atomically; a file opened from
    /// elsewhere is written in place, since the sandbox only lets Groyp Surfer touch that one file.
    func write(_ text: String, to url: URL) throws {
        markOwnWrite(url)
        try Data(text.utf8).write(to: url, options: contains(url) ? .atomic : [])
    }

    /// Saves image data under Attachments and returns the path the note should link to.
    func saveAttachment(_ data: Data, name: String, for note: URL) throws -> String {
        let dir = root.appendingPathComponent(Self.attachmentsFolder, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let base = (name as NSString).deletingPathExtension
        var ext = (name as NSString).pathExtension.lowercased()
        if ext.isEmpty { ext = "png" }
        let stem = base.isEmpty || base == "image" ? "Image \(Self.stamp())" : Self.safeName(base)
        let url = uniqueURL(in: dir, name: stem, ext: ext)
        try data.write(to: url, options: .atomic)
        return Self.relativeLink(from: note.deletingLastPathComponent(), to: url)
    }

    /// A Markdown link from a note's folder to a file, with spaces escaped.
    static func relativeLink(from dir: URL, to file: URL) -> String {
        let a = dir.standardizedFileURL.pathComponents
        let b = file.standardizedFileURL.pathComponents
        var i = 0
        while i < a.count, i < b.count, a[i] == b[i] { i += 1 }
        let parts = Array(repeating: "..", count: a.count - i) + b[i...]
        return parts.map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "?#"))) ?? $0 }
            .joined(separator: "/")
    }

    private static func stamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return f.string(from: Date())
    }

    /// File names can't hold "/" or ":", and a leading dot would hide the note.
    static func safeName(_ title: String) -> String {
        var name = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        while name.hasPrefix(".") { name.removeFirst() }
        if name.count > 120 { name = String(name.prefix(120)) }
        return name.isEmpty ? "Untitled" : name
    }

    private func uniqueURL(in dir: URL, name: String, ext: String?, except: URL? = nil) -> URL {
        let fm = FileManager.default
        func make(_ n: String) -> URL {
            ext.map { dir.appendingPathComponent(n).appendingPathExtension($0) } ?? dir.appendingPathComponent(n, isDirectory: true)
        }
        var candidate = make(name)
        var k = 2
        while fm.fileExists(atPath: candidate.path),
              candidate.standardizedFileURL.path.lowercased() != except?.standardizedFileURL.path.lowercased() {
            candidate = make("\(name) \(k)")
            k += 1
        }
        // A page and a folder with one name are a page and its subpages; don't collide with either.
        if ext != nil, except == nil {
            while fm.fileExists(atPath: candidate.deletingPathExtension().path) && !fm.fileExists(atPath: candidate.path) {
                candidate = make("\(name) \(k)")
                k += 1
            }
        }
        return candidate
    }

    // MARK: Search

    struct SearchHit: Identifiable {
        let node: NoteNode
        let snippet: String?
        var id: String { node.id }
    }

    func search(_ query: String) -> [SearchHit] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        var titleHits: [SearchHit] = [], bodyHits: [SearchHit] = []
        for page in allPages {
            if page.name.localizedCaseInsensitiveContains(needle) {
                titleHits.append(SearchHit(node: page, snippet: nil))
            } else if let text = read(page.url), let range = text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) {
                let start = text.index(range.lowerBound, offsetBy: -40, limitedBy: text.startIndex) ?? text.startIndex
                let end = text.index(range.upperBound, offsetBy: 60, limitedBy: text.endIndex) ?? text.endIndex
                let snippet = text[start..<end].replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
                bodyHits.append(SearchHit(node: page, snippet: (start > text.startIndex ? "…" : "") + snippet))
            }
        }
        return titleHits + bodyHits
    }

    // MARK: Watching

    private func markOwnWrite(_ url: URL) {
        ownWrites[url.standardizedFileURL.path] = Date()
    }

    func isOwnRecentWrite(_ path: String) -> Bool {
        guard let at = ownWrites[path] else { return false }
        return Date().timeIntervalSince(at) < 1.5
    }

    private func startWatching() {
        stopWatching()
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let library = Unmanaged<NotesLibrary>.fromOpaque(info).takeUnretainedValue()
            let list = (Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String]) ?? []
            MainActor.assumeIsolated { library.filesChanged(Array(list.prefix(count))) }
        }
        guard let stream = FSEventStreamCreate(nil, callback, &context, [root.path] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.25,
                                               FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    private func stopWatching() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    private func filesChanged(_ paths: [String]) {
        changedPaths.send(paths)
        rescanWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.rescan() } }
        rescanWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }
}

enum NoteFiles {
    static func isMarkdown(_ url: URL) -> Bool {
        url.isFileURL && NotesLibrary.extensions.contains(url.pathExtension.lowercased())
    }

    /// The type Launch Services knows Markdown by.
    static var markdownType: UTType {
        UTType("net.daringfireball.markdown") ?? UTType(filenameExtension: "md") ?? .plainText
    }
}
