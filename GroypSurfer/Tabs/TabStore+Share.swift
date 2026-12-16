import AppKit

/// Chrome's "Cast, save, and share" ▸ Copy link / Share, using the Mac's share services.
extension TabStore {
    /// The page address to share: a web page or an opened local file. Nil on browser pages.
    var shareableURL: URL? {
        guard let tab = selectedTab, tab.internalPage == nil, !tab.isStartPage,
              let url = tab.url ?? tab.displayURL else { return nil }
        if url.isFileURL { return url }
        return SessionStore.sanitize(url)
    }

    private var shareItems: [Any] {
        guard let url = shareableURL else { return [] }
        return [url]
    }

    /// Mail, Messages, AirDrop, Notes, Reminders and any share extensions installed.
    var shareServices: [NSSharingService] {
        guard !shareItems.isEmpty else { return [] }
        let all = Self.installedServices(for: shareItems)
        return all.isEmpty ? Self.fallbackServices(for: shareItems) : all
    }

    /// Every share service that takes these items, including extensions (Notes, Reminders…).
    /// AppKit marks the list call deprecated in favor of the picker, but menus still need it.
    @available(macOS, deprecated: 13.0)
    private static func installedServicesDeprecated(for items: [Any]) -> [NSSharingService] {
        NSSharingService.sharingServices(forItems: items)
    }

    private static func installedServices(for items: [Any]) -> [NSSharingService] {
        installedServicesDeprecated(for: items)
    }

    private static func fallbackServices(for items: [Any]) -> [NSSharingService] {
        [NSSharingService.Name.composeEmail, .composeMessage, .sendViaAirDrop, .addToSafariReadingList]
            .compactMap { NSSharingService(named: $0) }
            .filter { $0.canPerform(withItems: items) }
    }

    func share(using service: NSSharingService) {
        // Messages, Mail and the rest fetch a link preview themselves, outside Tor.
        guard !isTor else { TorWindow.noteUnavailable("Sharing", in: self); return }
        let items = shareItems
        guard !items.isEmpty else { return }
        if let title = selectedTab?.displayTitle, !title.isEmpty { service.subject = title }
        service.perform(withItems: items)
    }

    /// The system share sheet, under the toolbar's right end.
    func showSharePicker() {
        guard !isTor else { TorWindow.noteUnavailable("Sharing", in: self); return }
        let items = shareItems
        guard !items.isEmpty, let view = window?.contentView else { return }
        let picker = NSSharingServicePicker(items: items)
        let anchor = NSRect(x: view.bounds.maxX - 120, y: view.isFlipped ? 76 : view.bounds.maxY - 80, width: 1, height: 1)
        picker.show(relativeTo: anchor, of: view, preferredEdge: .minY)
    }

    /// Copies the page address, as Chrome's Copy Link (⇧⌘C).
    func copyPageLink() {
        guard let url = shareableURL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
        NSPasteboard.general.setString(url.absoluteString, forType: .URL)
        post(Notice(text: "Link copied", symbol: .link, kind: .success))
    }
}
