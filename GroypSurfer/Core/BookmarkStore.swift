import Foundation

struct Bookmark: Codable, Equatable, Identifiable {
    var id: String { url.absoluteString }
    var url: URL
    var title: String
    var added: Date
    /// The folder it sits in. `BookmarkFolder.barID` is the bookmarks bar.
    var folder: String = BookmarkFolder.barID
    /// Order among its folder's children (folders and bookmarks share one order).
    var index: Double = 0

    init(url: URL, title: String, added: Date, folder: String = BookmarkFolder.barID, index: Double = 0) {
        self.url = url
        self.title = title
        self.added = added
        self.folder = folder
        self.index = index
    }

    // Bookmarks saved before folders existed have no folder or index; they go on the bar in their saved order.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decode(URL.self, forKey: .url)
        title = try c.decode(String.self, forKey: .title)
        added = try c.decode(Date.self, forKey: .added)
        folder = try c.decodeIfPresent(String.self, forKey: .folder) ?? BookmarkFolder.barID
        index = try c.decodeIfPresent(Double.self, forKey: .index) ?? 0
    }
}

struct BookmarkFolder: Codable, Equatable, Identifiable {
    /// The two folders every profile has. They can't be renamed, moved or deleted.
    static let barID = "bar"
    static let otherID = "other"
    static let roots = [barID, otherID]

    var id: String
    var title: String
    var parent: String
    var added: Date
    var index: Double = 0

    var isRoot: Bool { Self.roots.contains(id) }

    static func rootTitle(_ id: String) -> String? {
        switch id {
        case barID: "Bookmarks bar"
        case otherID: "Other bookmarks"
        default: nil
        }
    }
}

/// One child of a folder, in display order.
enum BookmarkNode: Identifiable, Equatable {
    case folder(BookmarkFolder)
    case bookmark(Bookmark)

    var id: String {
        switch self {
        case .folder(let f): "folder:" + f.id
        case .bookmark(let b): "bookmark:" + b.id
        }
    }

    var title: String {
        switch self {
        case .folder(let f): f.title
        case .bookmark(let b): b.title.isEmpty ? (b.url.host() ?? b.url.absoluteString) : b.title
        }
    }

    fileprivate var index: Double {
        switch self {
        case .folder(let f): f.index
        case .bookmark(let b): b.index
        }
    }
}

/// Bookmarks for one profile, in folders as in Chrome: the bookmarks bar, Other bookmarks, and
/// folders of your own inside those. Private windows do not get one.
@MainActor
final class BookmarkStore: ObservableObject {
    static let saveDelay: TimeInterval = 0.3

    @Published private(set) var bookmarks: [Bookmark]
    /// Your own folders. The two roots are not stored here.
    @Published private(set) var folders: [BookmarkFolder]
    /// The folder the last bookmark was saved to. New bookmarks go there, as in Chrome.
    @Published private(set) var lastFolder = BookmarkFolder.barID
    private let fileURL: URL?
    private var saveWork: DispatchWorkItem?

    private struct Saved: Codable {
        var version = 2
        var bookmarks: [Bookmark]
        var folders: [BookmarkFolder]
        var lastFolder: String?
    }

    init(bookmarks: [Bookmark] = [], folders: [BookmarkFolder] = [], fileURL: URL? = nil) {
        var loadedBookmarks = bookmarks
        var loadedFolders = folders
        var last: String?
        if let fileURL, let data = try? Data(contentsOf: fileURL) {
            if let saved = try? JSONDecoder().decode(Saved.self, from: data) {
                loadedBookmarks = saved.bookmarks
                loadedFolders = saved.folders
                last = saved.lastFolder
            } else if let old = try? JSONDecoder().decode([Bookmark].self, from: data) {
                // Version 1 was a flat list, oldest first. It becomes the bookmarks bar.
                loadedBookmarks = old.enumerated().map { i, b in
                    var b = b
                    b.folder = BookmarkFolder.barID
                    b.index = Double(i)
                    return b
                }
            }
        }
        self.bookmarks = loadedBookmarks
        self.folders = loadedFolders
        self.fileURL = fileURL
        if let last, folderExists(last) { lastFolder = last }
    }

    // MARK: Queries

    func contains(_ url: URL?) -> Bool { bookmark(for: url) != nil }

    func bookmark(for url: URL?) -> Bookmark? {
        guard let key = Self.key(url) else { return nil }
        return bookmarks.first { $0.url.absoluteString == key }
    }

    func folder(_ id: String) -> BookmarkFolder? {
        if let title = BookmarkFolder.rootTitle(id) {
            return BookmarkFolder(id: id, title: title, parent: "", added: .distantPast)
        }
        return folders.first { $0.id == id }
    }

    func folderExists(_ id: String) -> Bool { folder(id) != nil }

    func title(ofFolder id: String) -> String { folder(id)?.title ?? "Bookmarks" }

    /// Folders and bookmarks directly inside a folder, in their saved order.
    func children(of parent: String) -> [BookmarkNode] {
        let nodes = folders.filter { $0.parent == parent }.map(BookmarkNode.folder)
            + bookmarks.filter { $0.folder == parent }.map(BookmarkNode.bookmark)
        return nodes.sorted { $0.index < $1.index }
    }

    /// Every bookmark inside a folder and its subfolders.
    func allBookmarks(in parent: String) -> [Bookmark] {
        children(of: parent).flatMap { node -> [Bookmark] in
            switch node {
            case .bookmark(let b): [b]
            case .folder(let f): allBookmarks(in: f.id)
            }
        }
    }

    /// Every folder with its depth, roots first, for folder pickers and the manager's sidebar.
    func folderTree() -> [(folder: BookmarkFolder, depth: Int)] {
        var result: [(BookmarkFolder, Int)] = []
        func walk(_ id: String, _ depth: Int) {
            guard let f = folder(id) else { return }
            result.append((f, depth))
            for case .folder(let child) in children(of: id) { walk(child.id, depth + 1) }
        }
        BookmarkFolder.roots.forEach { walk($0, 0) }
        return result
    }

    /// True when `folder` is `ancestor` or sits inside it.
    func isFolder(_ folder: String, inside ancestor: String) -> Bool {
        var current: String? = folder
        while let id = current {
            if id == ancestor { return true }
            current = folders.first { $0.id == id }?.parent
        }
        return false
    }

    // MARK: Bookmarks

    /// Adds a bookmark, or refreshes the title of an existing one. Only http(s) pages qualify.
    /// New bookmarks go at the end of `folder`, or of the folder last saved to.
    @discardableResult
    func add(url: URL?, title: String, at date: Date = Date(), folder: String? = nil) -> Bool {
        guard let clean = SessionStore.sanitize(url) else { return false }
        let key = clean.absoluteString
        if let index = bookmarks.firstIndex(where: { $0.url.absoluteString == key }) {
            if !title.isEmpty { bookmarks[index].title = title }
        } else {
            let target = folder.flatMap { folderExists($0) ? $0 : nil } ?? lastFolder
            bookmarks.append(Bookmark(url: clean, title: title, added: date, folder: target, index: nextIndex(in: target)))
        }
        scheduleSave()
        return true
    }

    func remove(url: URL?) {
        guard let key = Self.key(url) else { return }
        bookmarks.removeAll { $0.url.absoluteString == key }
        scheduleSave()
    }

    /// Returns true when the page is bookmarked afterwards.
    @discardableResult
    func toggle(url: URL?, title: String) -> Bool {
        if contains(url) {
            remove(url: url)
            return false
        }
        return add(url: url, title: title)
    }

    /// Edits a bookmark from the edit bubble or the manager. Returns false if the new address isn't a web page.
    @discardableResult
    func update(_ url: URL, title: String, newURL: URL? = nil, folder: String? = nil) -> Bool {
        guard let index = bookmarks.firstIndex(where: { $0.url.absoluteString == url.absoluteString }) else { return false }
        if let newURL {
            guard let clean = SessionStore.sanitize(newURL) else { return false }
            if clean.absoluteString != url.absoluteString {
                // One bookmark per address: the edited one replaces any other for the new address.
                bookmarks.removeAll { $0.url.absoluteString == clean.absoluteString }
                guard let again = bookmarks.firstIndex(where: { $0.url.absoluteString == url.absoluteString }) else { return false }
                bookmarks[again].url = clean
                return update(clean, title: title, folder: folder)
            }
        }
        bookmarks[index].title = title
        if let folder, folderExists(folder), bookmarks[index].folder != folder {
            bookmarks[index].folder = folder
            bookmarks[index].index = nextIndex(in: folder)
            lastFolder = folder
        }
        scheduleSave()
        return true
    }

    // MARK: Folders

    @discardableResult
    func addFolder(title: String, in parent: String = BookmarkFolder.barID, at date: Date = Date()) -> String {
        let id = UUID().uuidString
        let parent = folderExists(parent) ? parent : BookmarkFolder.barID
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        folders.append(BookmarkFolder(id: id, title: name.isEmpty ? "New folder" : name, parent: parent,
                                      added: date, index: nextIndex(in: parent)))
        scheduleSave()
        return id
    }

    func renameFolder(_ id: String, to title: String) {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let i = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[i].title = name
        scheduleSave()
    }

    /// Deletes a folder with everything inside it.
    func deleteFolder(_ id: String) {
        guard !BookmarkFolder.roots.contains(id) else { return }
        let doomed = Set(folders.map(\.id).filter { isFolder($0, inside: id) })
        folders.removeAll { doomed.contains($0.id) }
        bookmarks.removeAll { doomed.contains($0.folder) }
        if doomed.contains(lastFolder) { lastFolder = BookmarkFolder.barID }
        scheduleSave()
    }

    // MARK: Moving

    /// Moves a node into `parent` before the child at `position` (the end when nil).
    /// A folder can't move into itself or its own subfolders.
    func move(_ node: BookmarkNode, to parent: String, at position: Int? = nil) {
        guard folderExists(parent) else { return }
        if case .folder(let f) = node, f.isRoot || isFolder(parent, inside: f.id) { return }
        var siblings = children(of: parent).filter { $0.id != node.id }
        let at = min(max(0, position ?? siblings.count), siblings.count)
        siblings.insert(node, at: at)
        for (i, sibling) in siblings.enumerated() {
            switch sibling {
            case .folder(let f):
                if let k = folders.firstIndex(where: { $0.id == f.id }) {
                    folders[k].parent = parent
                    folders[k].index = Double(i)
                }
            case .bookmark(let b):
                if let k = bookmarks.firstIndex(where: { $0.id == b.id }) {
                    bookmarks[k].folder = parent
                    bookmarks[k].index = Double(i)
                }
            }
        }
        scheduleSave()
    }

    /// ⇧⌘D: a new folder holding every open page. Returns the folder, or nil if no tab is a web page.
    @discardableResult
    func bookmarkAll(_ pages: [(url: URL?, title: String)], folderTitle: String, in parent: String = BookmarkFolder.barID) -> String? {
        let clean = pages.compactMap { page in SessionStore.sanitize(page.url).map { ($0, page.title) } }
        guard !clean.isEmpty else { return nil }
        let id = addFolder(title: folderTitle, in: parent)
        for (url, title) in clean {
            if let existing = bookmark(for: url) {
                move(.bookmark(existing), to: id)
            } else {
                bookmarks.append(Bookmark(url: url, title: title, added: Date(), folder: id, index: nextIndex(in: id)))
            }
        }
        scheduleSave()
        return id
    }

    // MARK: Import and export

    /// Adds bookmarks from a Chrome, Safari or Firefox export (Netscape bookmark HTML).
    /// The exported bookmarks bar fills this bookmarks bar; everything else goes to Other bookmarks.
    /// Addresses already saved are skipped. Returns how many bookmarks were added.
    @discardableResult
    func importHTML(_ html: String) -> Int {
        importItems(BookmarkHTML.parse(html))
    }

    /// Adds a bookmark tree (from an HTML export or another browser's own file). Same rules as `importHTML`.
    @discardableResult
    func importItems(_ tree: [BookmarkHTML.Item]) -> Int {
        var added = 0
        func place(_ items: [BookmarkHTML.Item], in parent: String) {
            for item in items {
                switch item {
                case .link(let url, let title, let date):
                    guard !contains(url), let clean = SessionStore.sanitize(url) else { continue }
                    bookmarks.append(Bookmark(url: clean, title: title, added: date ?? Date(),
                                              folder: parent, index: nextIndex(in: parent)))
                    added += 1
                case .folder(let title, let isToolbar, let children):
                    if isToolbar {
                        place(children, in: BookmarkFolder.barID)
                    } else if parent == BookmarkFolder.otherID,
                              title.caseInsensitiveCompare(BookmarkFolder.rootTitle(BookmarkFolder.otherID)!) == .orderedSame {
                        place(children, in: BookmarkFolder.otherID) // Safari and Firefox export it as a folder
                    } else {
                        let existing = folders.first { $0.parent == parent && $0.title == title }?.id
                        place(children, in: existing ?? addFolder(title: title, in: parent))
                    }
                }
            }
        }
        place(tree, in: BookmarkFolder.otherID)
        scheduleSave()
        return added
    }

    /// Netscape bookmark HTML that Chrome, Safari and Firefox can import.
    func exportHTML() -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        var out = """
        <!DOCTYPE NETSCAPE-Bookmark-file-1>
        <!-- This is an automatically generated file. It will be read and overwritten. DO NOT EDIT! -->
        <META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
        <TITLE>Bookmarks</TITLE>
        <H1>Bookmarks</H1>
        <DL><p>

        """
        func write(_ parent: String, _ indent: String) {
            for node in children(of: parent) {
                switch node {
                case .bookmark(let b):
                    out += "\(indent)<DT><A HREF=\"\(esc(b.url.absoluteString))\" ADD_DATE=\"\(Int(b.added.timeIntervalSince1970))\">\(esc(b.title))</A>\n"
                case .folder(let f):
                    out += "\(indent)<DT><H3 ADD_DATE=\"\(Int(f.added.timeIntervalSince1970))\">\(esc(f.title))</H3>\n\(indent)<DL><p>\n"
                    write(f.id, indent + "    ")
                    out += "\(indent)</DL><p>\n"
                }
            }
        }
        // Chrome's layout: the bar is a marked folder; Other bookmarks sit at the top level.
        out += "    <DT><H3 PERSONAL_TOOLBAR_FOLDER=\"true\">\(esc(title(ofFolder: BookmarkFolder.barID)))</H3>\n    <DL><p>\n"
        write(BookmarkFolder.barID, "        ")
        out += "    </DL><p>\n"
        write(BookmarkFolder.otherID, "    ")
        out += "</DL><p>\n"
        return out
    }

    // MARK: Search

    /// Newest first for an empty query; otherwise ranked like address-bar suggestions.
    func browse(matching query: String) -> [Bookmark] {
        BookmarkRank.browse(bookmarks, matching: query)
    }

    func suggestions(matching query: String, limit: Int = 3) -> [Bookmark] {
        BookmarkRank.suggestions(bookmarks, matching: query, limit: limit)
    }

    // MARK: Private

    private func nextIndex(in parent: String) -> Double {
        (children(of: parent).map(\.index).max() ?? -1) + 1
    }

    private static func key(_ url: URL?) -> String? {
        SessionStore.sanitize(url)?.absoluteString
    }

    private func scheduleSave() {
        guard fileURL != nil else { return }
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveNow() }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.saveDelay, execute: work)
    }

    func saveNow() {
        let saved = Saved(bookmarks: bookmarks, folders: folders, lastFolder: lastFolder)
        guard let fileURL, let data = try? JSONEncoder().encode(saved) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}

/// Reads the Netscape bookmark HTML that browsers export.
enum BookmarkHTML {
    indirect enum Item: Equatable {
        case link(URL, String, Date?)
        case folder(String, isToolbar: Bool, [Item])
    }

    static func parse(_ html: String) -> [Item] {
        let pattern = #"<DT>\s*<H3([^>]*)>(.*?)</H3>|<DT>\s*<A\s([^>]*)>(.*?)</A>|<DL>|</DL>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return [] }
        let ns = html as NSString
        // Each open list collects its items; a folder heading waits for the <DL> that opens it.
        var stack: [(title: String, toolbar: Bool, items: [Item])] = [("", false, [])]
        var pendingFolder: (title: String, toolbar: Bool)?
        var sawRootList = false
        for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            func group(_ i: Int) -> String? {
                let r = match.range(at: i)
                return r.location == NSNotFound ? nil : ns.substring(with: r)
            }
            let token = ns.substring(with: match.range).uppercased()
            if let attrs = group(1), let title = group(2) {
                pendingFolder = (decode(title), attrs.uppercased().contains("PERSONAL_TOOLBAR_FOLDER=\"TRUE\""))
            } else if let attrs = group(3), let title = group(4) {
                guard let href = attribute("HREF", in: attrs), let url = URL(string: href) else { continue }
                let date = attribute("ADD_DATE", in: attrs).flatMap(Double.init).map { Date(timeIntervalSince1970: $0) }
                stack[stack.count - 1].items.append(.link(url, decode(title), date))
            } else if token == "<DL>" {
                if let folder = pendingFolder {
                    stack.append((folder.title, folder.toolbar, []))
                    pendingFolder = nil
                } else if sawRootList {
                    stack.append(("", false, [])) // a stray list: keep its items in the parent
                } else {
                    sawRootList = true
                }
            } else if token == "</DL>", stack.count > 1 {
                let done = stack.removeLast()
                if done.title.isEmpty && !done.toolbar {
                    stack[stack.count - 1].items += done.items
                } else {
                    stack[stack.count - 1].items.append(.folder(done.title, isToolbar: done.toolbar, done.items))
                }
            }
        }
        while stack.count > 1 {
            let done = stack.removeLast()
            stack[stack.count - 1].items.append(.folder(done.title, isToolbar: done.toolbar, done.items))
        }
        return stack[0].items
    }

    private static func attribute(_ name: String, in attrs: String) -> String? {
        let pattern = name + #"\s*=\s*"([^"]*)""#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: attrs, range: NSRange(attrs.startIndex..., in: attrs)),
              let range = Range(match.range(at: 1), in: attrs) else { return nil }
        return decode(String(attrs[range]))
    }

    private static func decode(_ s: String) -> String {
        var out = s
        for (entity, char) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"), ("&amp;", "&")] {
            out = out.replacingOccurrences(of: entity, with: char)
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Bookmarks reuse the history ranking so both kinds of match feel the same in the address bar.
enum BookmarkRank {
    static func suggestions(_ bookmarks: [Bookmark], matching query: String, limit: Int = 3, now: Date = Date()) -> [Bookmark] {
        let byURL = Dictionary(bookmarks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let entries = bookmarks.map { HistoryEntry(url: $0.url, title: $0.title, visitCount: 0, lastVisit: $0.added) }
        return HistoryRank.suggestions(entries, matching: query, limit: limit, now: now).compactMap { byURL[$0.id] }
    }

    static func browse(_ bookmarks: [Bookmark], matching query: String, limit: Int = 500) -> [Bookmark] {
        if HistoryRank.normalize(query).isEmpty {
            return bookmarks.sorted { $0.added > $1.added }.prefix(limit).map { $0 }
        }
        return suggestions(bookmarks, matching: query, limit: limit)
    }
}
