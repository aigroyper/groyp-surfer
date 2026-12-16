import AppKit
import WebKit

/// The web view every tab uses. It exists to rewrite WebKit's right-click menu into Chrome's.
///
/// The isolated-world listener in `LinkContext` posts what is under the pointer during the
/// `contextmenu` event. That message reaches the app before WebKit asks to show its menu, so
/// `willOpenMenu` can read it. When no fresh hit is waiting, WebKit's own menu is left alone.
@MainActor
final class GroypWebView: WKWebView {
    /// The tab is held weakly: the tab owns this web view, and a page with its own context menu
    /// cancels WebKit's, so `willOpenMenu` may never come to clear the hit.
    private var pendingHit: (hit: LinkContext.Hit, tab: WeakTab, at: Date)?
    struct WeakTab { weak var tab: BrowserTab? }
    /// Files being dropped on the page. A page drop zone may take them; if it doesn't, WebKit
    /// navigates to the file and the tab opens it.
    var onFileDrop: (([URL]) -> Void)?

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let files = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                          options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !files.isEmpty { onFileDrop?(files) }
        return super.performDragOperation(sender)
    }

    /// Records the hit for the menu that is about to open.
    func noteContextHit(_ hit: LinkContext.Hit, tab: BrowserTab) {
        pendingHit = (hit, WeakTab(tab: tab), Date())
    }

    /// The assistant's right click: the page's own menu may open, the browser's must not (it would
    /// block the window, and it is the person's). Until this time, WebKit's menu is emptied.
    private var menusSuppressedUntil = Date.distantPast
    /// Whether a browser menu was closed during the last suppression.
    private(set) var closedMenu = false

    func suppressMenus(for seconds: TimeInterval) {
        menusSuppressedUntil = Date().addingTimeInterval(seconds)
        closedMenu = false
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        if Date() < menusSuppressedUntil {
            menu.removeAllItems()
            closedMenu = true
            pendingHit = nil
            return
        }
        super.willOpenMenu(menu, with: event)
        defer { pendingHit = nil }
        if let pending = pendingHit, let tab = pending.tab.tab, Date().timeIntervalSince(pending.at) < 2 {
            PageContextMenu.rebuild(menu, hit: pending.hit, tab: tab)
        }
        #if DEBUG
        Self.debugMenuObserver?(menu, pendingHit != nil)
        #endif
    }

    #if DEBUG
    /// Automation reads the finished menu here (`rightclick:` in DebugAutomation).
    static var debugMenuObserver: ((NSMenu, Bool) -> Void)?
    #endif
}

/// Builds Chrome's page, link, image, selection, and editable-field menus out of WebKit's menu.
@MainActor
enum PageContextMenu {
    /// WebKit items Groyp Surfer replaces with its own (they open windows, download outside the
    /// download manager, search with Safari's engine, or skip the tab's history rules).
    static let replacedIdentifiers: Set<String> = [
        "WKMenuItemIdentifierOpenLink", "WKMenuItemIdentifierOpenLinkInNewWindow",
        "WKMenuItemIdentifierDownloadLinkedFile", "WKMenuItemIdentifierCopyLink",
        "WKMenuItemIdentifierCopyLinkWithHighlight",
        "WKMenuItemIdentifierOpenImageInNewWindow", "WKMenuItemIdentifierDownloadImage",
        "WKMenuItemIdentifierCopyImage",
        "WKMenuItemIdentifierOpenMediaInNewWindow", "WKMenuItemIdentifierDownloadMedia",
        "WKMenuItemIdentifierCopyMediaLink", "WKMenuItemIdentifierTogglePictureInPicture",
        "WKMenuItemIdentifierOpenFrameInNewWindow",
        "WKMenuItemIdentifierSearchWeb",
        "WKMenuItemIdentifierGoBack", "WKMenuItemIdentifierGoForward", "WKMenuItemIdentifierReload",
    ]
    static let inspectIdentifier = "WKMenuItemIdentifierInspectElement"
    static let copyIdentifier = "WKMenuItemIdentifierCopy"

    /// Which of Groyp Surfer's own items a hit gets, in Chrome's order. Separators are `nil`.
    enum Entry: Equatable {
        case back, forward, reload, savePage, print, viewSource
        case openLinkInTab, openLinkInWindow, openLinkInPrivateWindow, saveLink, copyLink, copyLinkText
        case openImage, saveImage, copyImage, copyImageAddress
        case pictureInPicture
        case copy, searchSelection
    }

    /// Chrome's sections for a hit. `private` (Private and Tor windows) hides Open Link in Private Window.
    static func sections(for hit: LinkContext.Hit, inPrivateWindow: Bool) -> [[Entry]] {
        var sections: [[Entry]] = []
        if hit.link != nil {
            var open: [Entry] = [.openLinkInTab, .openLinkInWindow]
            if !inPrivateWindow { open.append(.openLinkInPrivateWindow) }
            sections.append(open)
            var copy: [Entry] = [.saveLink, .copyLink]
            if !hit.linkText.isEmpty { copy.append(.copyLinkText) }
            sections.append(copy)
        }
        if hit.image != nil {
            sections.append([.openImage, .saveImage, .copyImage, .copyImageAddress])
        }
        if hit.video {
            sections.append([.pictureInPicture])
        }
        if !hit.selection.isEmpty && !hit.editable {
            sections.append([.copy, .searchSelection])
        }
        if hit.isPage {
            sections.append([.back, .forward, .reload])
            sections.append([.savePage, .print])
            sections.append([.viewSource])
        }
        return sections
    }

    /// The final item list: Groyp Surfer's sections, then WebKit's remaining items (Look Up, Translate,
    /// spelling, media controls…), then Inspect last, with single separators between groups.
    /// `replacesCopy` is true when Groyp Surfer's selection section already has Copy.
    static func compose(native: [NSMenuItem], ours: [[NSMenuItem]], editable: Bool,
                        replacesCopy: Bool) -> [NSMenuItem] {
        let identifier = { (item: NSMenuItem) in item.identifier?.rawValue ?? "" }
        let inspect = native.first { identifier($0) == inspectIdentifier }
        let kept = tidy(native.filter { item in
            let id = identifier(item)
            if replacedIdentifiers.contains(id) || id == inspectIdentifier { return false }
            return !(replacesCopy && id == copyIdentifier)
        })
        var groups: [[NSMenuItem]] = ours.filter { !$0.isEmpty }
        if editable {
            groups.insert(kept, at: 0)
        } else if !kept.isEmpty {
            groups.append(kept)
        }
        if let inspect { groups.append([inspect]) }
        var result: [NSMenuItem] = []
        for group in groups where !group.isEmpty {
            if !result.isEmpty { result.append(.separator()) }
            result.append(contentsOf: group)
        }
        return tidy(result)
    }

    /// Drops leading, trailing and repeated separators.
    static func tidy(_ items: [NSMenuItem]) -> [NSMenuItem] {
        var out: [NSMenuItem] = []
        for item in items {
            if item.isSeparatorItem && (out.isEmpty || out.last?.isSeparatorItem == true) { continue }
            out.append(item)
        }
        while out.last?.isSeparatorItem == true { out.removeLast() }
        return out
    }

    static func rebuild(_ menu: NSMenu, hit: LinkContext.Hit, tab: BrowserTab) {
        let host = tab.controller.host
        let actions = LinkMenuActions(hit: hit, opener: tab, host: host)
        let isPrivate = host?.profile.isPrivate ?? false
        let entries = sections(for: hit, inPrivateWindow: isPrivate)
        let ours = entries.map { section in
            section.map { item(for: $0, hit: hit, tab: tab, actions: actions) }
        }
        let native = menu.items
        menu.removeAllItems()
        for item in compose(native: native, ours: ours, editable: hit.editable,
                            replacesCopy: entries.joined().contains(.copy)) {
            menu.addItem(item)
        }
        // Chrome puts Autofill first in a form field's menu: saved passwords, then addresses.
        if hit.editable, let store = host as? TabStore, !store.settings.autofillAddresses.isEmpty {
            let addresses = store.settings.autofillAddresses
            let fill = NSMenuItem(title: "Fill Address", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for address in addresses {
                sub.addItem(ClosureMenuItem(address.summary) { [weak store] in store?.fillAddress(address) })
            }
            fill.submenu = sub
            menu.insertItem(.separator(), at: 0)
            menu.insertItem(fill, at: 0)
        }
        if hit.editable, let store = host as? TabStore, let passwords = store.passwordMenuItem(for: tab) {
            menu.insertItem(.separator(), at: 0)
            menu.insertItem(passwords, at: 0)
        }
    }

    private static func item(for entry: Entry, hit: LinkContext.Hit, tab: BrowserTab,
                             actions: LinkMenuActions) -> NSMenuItem {
        let (title, action): (String, Selector) = {
            switch entry {
            case .back: return ("Back", #selector(LinkMenuActions.goBack(_:)))
            case .forward: return ("Forward", #selector(LinkMenuActions.goForward(_:)))
            case .reload: return ("Reload", #selector(LinkMenuActions.reloadPage(_:)))
            case .savePage: return ("Save As…", #selector(LinkMenuActions.savePage(_:)))
            case .print: return ("Print…", #selector(LinkMenuActions.printPage(_:)))
            case .viewSource: return ("View Page Source", #selector(LinkMenuActions.viewSource(_:)))
            case .openLinkInTab: return ("Open Link in New Tab", #selector(LinkMenuActions.openTab(_:)))
            case .openLinkInWindow: return ("Open Link in New Window", #selector(LinkMenuActions.openWindow(_:)))
            case .openLinkInPrivateWindow:
                return ("Open Link in Private Window", #selector(LinkMenuActions.openPrivateWindow(_:)))
            case .saveLink: return ("Save Link As…", #selector(LinkMenuActions.saveLink(_:)))
            case .copyLink: return ("Copy Link Address", #selector(LinkMenuActions.copyLink(_:)))
            case .copyLinkText: return ("Copy Link Text", #selector(LinkMenuActions.copyLinkText(_:)))
            case .openImage: return ("Open Image in New Tab", #selector(LinkMenuActions.openImage(_:)))
            case .saveImage: return ("Save Image As…", #selector(LinkMenuActions.saveImage(_:)))
            case .copyImage: return ("Copy Image", #selector(LinkMenuActions.copyImage(_:)))
            case .copyImageAddress: return ("Copy Image Address", #selector(LinkMenuActions.copyImageAddress(_:)))
            case .pictureInPicture: return ("Picture in Picture", #selector(LinkMenuActions.pictureInPicture(_:)))
            case .copy: return ("Copy", #selector(LinkMenuActions.copySelection(_:)))
            case .searchSelection: return (LinkContext.searchTitle(hit.selection), #selector(LinkMenuActions.search(_:)))
            }
        }()
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = actions
        // The menu item keeps the target alive; `target` alone is weak.
        item.representedObject = actions
        switch entry {
        case .back: item.isEnabled = tab.canGoBack
        case .forward: item.isEnabled = tab.canGoForward
        case .openImage, .copyImageAddress: item.isEnabled = hit.image?.scheme != "data"
        default: break
        }
        return item
    }
}

extension LinkMenuActions {
    private var store: TabStore? { host as? TabStore }

    @objc func goBack(_ sender: Any?) { opener.goBack() }
    @objc func goForward(_ sender: Any?) { opener.goForward() }
    @objc func reloadPage(_ sender: Any?) { opener.reload() }

    @objc func savePage(_ sender: Any?) { store?.savePageAs(opener) }

    @objc func printPage(_ sender: Any?) {
        guard let store else { return }
        if store.selectedTab !== opener { store.select(opener) }
        store.printPage()
    }

    @objc func viewSource(_ sender: Any?) { store?.viewSource(of: opener) }

    @objc func openPrivateWindow(_ sender: Any?) {
        guard let url = hit.link else { return }
        if let app = store?.app {
            app.openWindow(profile: .private, url: url)
        } else {
            host?.openInNewWindow(url)
        }
    }

    /// Chrome's Save Link As: the download manager asks where to save it.
    @objc func saveLink(_ sender: Any?) {
        guard let url = hit.link else { return }
        let host = self.host
        if let downloads = host?.downloads, downloads.blocksDownloads { downloads.noteBlocked(url); return }
        opener.webView.startDownload(using: URLRequest(url: url)) { download in
            host?.downloads.adopt(download)
        }
    }

    @objc func copyLinkText(_ sender: Any?) {
        guard !hit.linkText.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(hit.linkText, forType: .string)
    }

    /// Copies the page's selection with formatting, the way WebKit's own Copy does.
    @objc func copySelection(_ sender: Any?) {
        NSApp.sendAction(#selector(NSText.copy(_:)), to: opener.webView, from: sender)
    }
}

/// Opens Web Inspector for a web view. WKWebView has no public call for this, so it uses the
/// `_inspector` object Safari's Develop menu uses. Returns false when that is not available.
@MainActor
enum WebInspector {
    @discardableResult
    static func show(_ webView: WKWebView, console: Bool = false) -> Bool {
        let getter = NSSelectorFromString("_inspector")
        guard webView.responds(to: getter),
              let inspector = webView.perform(getter)?.takeUnretainedValue() as? NSObject else { return false }
        let selector = NSSelectorFromString(console ? "showConsole" : "show")
        guard inspector.responds(to: selector) else { return false }
        inspector.perform(selector)
        return true
    }
}

/// A menu item that runs a closure. It is its own target, so the menu keeps it alive.
final class ClosureMenuItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire(_:)), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire(_ sender: Any?) { run() }
}
