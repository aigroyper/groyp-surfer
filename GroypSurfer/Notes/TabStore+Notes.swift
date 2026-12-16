import AppKit

extension TabStore {
    /// Window ▸ Notes (⇧⌘O): the Notes tab.
    func showNotes() { open(.notes) }

    /// Shows a note from the notes folder in this window's Notes tab.
    func openNote(_ url: URL) {
        NotesLibrary.shared.request = NoteRequest(url: url, store: ObjectIdentifier(self))
        open(.notes)
    }

    /// A Markdown file from Finder, a drop or ⌘O. Notes in the notes folder open in Notes; any
    /// other file opens in a tab of its own, saved back to that file.
    func openMarkdownFile(_ url: URL) {
        if NotesLibrary.shared.contains(url) { openNote(url); return }
        open(.markdownFile(url.standardizedFileURL))
    }

    /// A Markdown file opened in a particular tab (⌘O or a drop on a blank tab).
    func showMarkdownFile(_ url: URL, in tab: BrowserTab) {
        let page: InternalPage
        if NotesLibrary.shared.contains(url) {
            NotesLibrary.shared.request = NoteRequest(url: url, store: ObjectIdentifier(self))
            page = .notes
        } else {
            page = .markdownFile(url.standardizedFileURL)
        }
        if let existing = tabs.first(where: { $0 !== tab && $0.internalPage == page }) {
            select(existing)
            if tab.isStartPage, tab.internalPage == nil, tabs.count > 1 { closeTab(tab) }
            return
        }
        objectWillChange.send()
        tab.internalPage = page
        if tab.id != selectedID { select(tab) }
    }

    /// ⌘F on a note opens the editor's own find and replace instead of the browser's find bar.
    func showNoteFind() -> Bool {
        guard let tab = selectedTab, let page = tab.internalPage else { return false }
        switch page {
        case .notes, .markdownFile:
            NoteEditors.controller(for: tab, store: self).openFind()
            return true
        default:
            return false
        }
    }

    /// Clip to Notes: the selected text (or the page itself) goes to the end of the Clippings note.
    func clipToNotes() {
        guard let tab = selectedTab, !tab.isStartPage, tab.internalPage == nil, let url = tab.url else { return }
        let title = tab.displayTitle
        tab.webView.evaluateJavaScript("String(window.getSelection ? window.getSelection() : '')") { [weak self] result, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let selection = (result as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                do {
                    let note = try NotesLibrary.shared.appendClipping(title: title, url: url, selection: selection)
                    self.post(Notice(text: selection.isEmpty ? "Saved the page to Clippings" : "Saved the selection to Clippings",
                                     symbol: .notebookPen, kind: .success, actionTitle: "Open") { [weak self] in
                        self?.openNote(note)
                    })
                } catch {
                    self.post(Notice(text: "Couldn’t save to Notes: \(error.localizedDescription)", symbol: .fileX, kind: .error))
                }
            }
        }
    }
}

extension NotesLibrary {
    static let clippingsName = "Clippings"

    /// Adds a clipping to Clippings.md (made on first use): the page's title as a link, the date,
    /// and the selected text as a quote.
    @discardableResult
    func appendClipping(title: String, url: URL, selection: String) throws -> URL {
        let note = root.appendingPathComponent(Self.clippingsName).appendingPathExtension("md")
        let existing = read(note) ?? ""
        let date = DateFormatter.localizedString(from: Date(), dateStyle: .medium, timeStyle: .short)
        let cleanTitle = (title.isEmpty ? url.host() ?? url.absoluteString : title)
            .replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
        var entry = "## [\(cleanTitle)](\(url.absoluteString))\n\n\(date)\n"
        if !selection.isEmpty {
            let quoted = selection.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .map { $0.isEmpty ? ">" : "> " + $0 }
                .joined(separator: "\n")
            entry += "\n" + quoted + "\n"
        }
        var text = existing
        if !text.isEmpty {
            if !text.hasSuffix("\n") { text += "\n" }
            if !text.hasSuffix("\n\n") { text += "\n" }
        }
        text += entry
        if FileManager.default.fileExists(atPath: note.path) {
            try write(text, to: note)
        } else {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try write(text, to: note)
            rescan()
        }
        return note
    }
}
