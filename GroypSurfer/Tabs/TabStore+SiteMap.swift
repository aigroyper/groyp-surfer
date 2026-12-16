import Foundation

/// The Site Map column (SiteMap/SiteMapController.swift). Per window: opening it here leaves other
/// windows alone, like the assistant column.
extension TabStore {
    /// This window's Site Map, made the first time it is asked for.
    var siteMap: SiteMapController { SiteMapController.controller(for: self) }

    /// The Site Map column is open in this window. False until it was first opened, without making one.
    var isSiteMapOpen: Bool { SiteMapController.existing(for: self)?.isOpen ?? false }

    /// The column is on screen: open, and not hidden by a page that takes the whole window
    /// (Settings, the assistant page), the same rule as the assistant and Grok columns.
    var isSiteMapShown: Bool { isSiteMapOpen && !isSettingsVisible && !isAssistantPageVisible }

    /// View ▸ Site Map (⌥⌘S) and ⋮ ▸ More Tools ▸ Site Map.
    func toggleSiteMap() { siteMap.toggle() }

    func showSiteMap() { siteMap.open() }

    func hideSiteMap() { SiteMapController.existing(for: self)?.close() }
}
