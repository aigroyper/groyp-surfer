import AppKit

/// Import history and bookmarks from Chrome (or another Chromium browser) on this Mac.
/// The app is sandboxed, so the person picks the browser's folder once in the open panel; that pick is
/// what lets Groyp Surfer read it. The files are read locally and nothing leaves the Mac.
extension TabStore {
    func importFromBrowser(_ browser: ChromiumImport.Browser = ChromiumImport.Browser.all[0]) {
        guard bookmarks != nil || history != nil else {
            post(Notice(text: "Private windows don’t keep history or bookmarks", symbol: .importFile, kind: .info))
            return
        }
        let panel = NSOpenPanel()
        panel.title = "Import from \(browser.name)"
        panel.message = "Choose \(browser.name)’s folder, then Import. Groyp Surfer reads its history and bookmarks on this Mac. Nothing is sent anywhere. Brave, Edge, Vivaldi, Arc and Opera folders work too."
        panel.prompt = "Import"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = browser.defaultURL.deletingLastPathComponent()
        panel.nameFieldStringValue = browser.defaultURL.lastPathComponent
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let folder = panel.url, let self else { return }
            self.importBrowserFolder(folder, fallbackName: browser.name)
        }
        if let window = window ?? NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: finish) } else { finish(panel.runModal()) }
    }

    /// Imports from a browser's user-data folder or one of its profile folders. More than one profile asks which.
    func importBrowserFolder(_ folder: URL, fallbackName: String = "Chrome", pick: Int? = nil) {
        let name = ChromiumImport.Browser.matching(folder)?.name ?? fallbackName
        let profiles = ChromiumImport.profiles(in: folder)
        guard !profiles.isEmpty else {
            post(Notice(text: "No \(name) history or bookmarks in that folder", symbol: .importFile, kind: .error))
            return
        }
        if profiles.count == 1 { importProfiles(profiles, browser: name); return }
        if let pick { importProfiles(pick < profiles.count ? [profiles[pick]] : profiles, browser: name); return }
        // The question has room for three buttons. With more than two profiles, offer all of them or the
        // first; a single other profile can be imported by picking its own folder ("Profile 2") in the panel.
        let choices: [[ChromiumImport.Profile]] = profiles.count == 2
            ? [[profiles[0]], [profiles[1]], profiles]
            : [profiles, [profiles[0]]]
        let options = profiles.count == 2
            ? [profiles[0].name, profiles[1].name, "All Profiles"]
            : ["All \(profiles.count) Profiles", "\(profiles[0].name) Only", "Cancel"]
        let message = profiles.count == 2
            ? "History and bookmarks from that profile are added to \(profile.label)."
            : "History and bookmarks are added to \(profile.label). To import one other profile, choose its folder (such as “Profile 2”) instead."
        prompter.choose(title: "Which \(name) profile?", message: message, options: options) { [weak self] index in
            guard let self, choices.indices.contains(index) else { return }
            self.importProfiles(choices[index], browser: name)
        }
    }

    private func importProfiles(_ profiles: [ChromiumImport.Profile], browser: String) {
        var pages = 0, marks = 0, read = 0
        for item in profiles {
            let result = ChromiumImport.read(item)
            read += result.history.count + result.bookmarkCount
            if let history { pages += history.importEntries(result.history) }
            if let bookmarks, !result.bookmarks.isEmpty {
                // Several profiles each get their own folder so their bars don't merge into one.
                let tree: [BookmarkHTML.Item] = profiles.count > 1
                    ? [.folder("\(browser) – \(item.name)", isToolbar: false, result.bookmarks.map(Self.demoteToolbar))]
                    : result.bookmarks
                marks += bookmarks.importItems(tree)
            }
        }
        if read == 0 {
            post(Notice(text: "Couldn’t read \(browser)’s history or bookmarks", symbol: .importFile, kind: .error))
            return
        }
        var parts: [String] = []
        if pages > 0 { parts.append("\(pages) page\(pages == 1 ? "" : "s") of history") }
        if marks > 0 { parts.append("\(marks) bookmark\(marks == 1 ? "" : "s")") }
        post(Notice(text: parts.isEmpty ? "Nothing new to import from \(browser)" : "Imported \(parts.joined(separator: " and ")) from \(browser)",
                    symbol: .importFile, kind: parts.isEmpty ? .info : .success))
    }

    /// A profile's bookmarks bar, inside its own folder, becomes a plain folder.
    private static func demoteToolbar(_ item: BookmarkHTML.Item) -> BookmarkHTML.Item {
        if case .folder(let title, true, let inner) = item { return .folder(title, isToolbar: false, inner) }
        return item
    }
}
