import Foundation

/// The ad and tracker blocker's per-site switch (site info popup, Settings ▸ Ads).
/// Rules live in WebAdBlock (built in), the downloaded filter lists and SocialBlocking; the
/// exceptions are a profile setting that ends each of those lists. Changing one recompiles them,
/// then reloads that site's tabs once every new list is in place. The large filter lists can
/// take some seconds; the old ones stay in force meanwhile.
extension TabStore {
    /// Whether the general blocker runs on `tab`'s page: on, and the site isn't an exception.
    func blocksAds(on tab: BrowserTab) -> Bool {
        settings.blockTrackers && !WebAdBlock.isAllowed(tab.displayURL, exceptions: settings.adBlockExceptions)
    }

    /// Allows (or blocks again) ads and trackers on `tab`'s site and reloads its open tabs.
    func setAdsAllowed(_ allowed: Bool, for tab: BrowserTab) {
        guard let key = WebAdBlock.exceptionKey(for: tab.displayURL) else { return }
        if allowed {
            settings.allowAds(on: key)
        } else {
            for site in settings.adBlockExceptions where key == site || key.hasSuffix("." + site) {
                settings.blockAds(on: site)
            }
        }
        reloadAfterAdRulesChange(site: key)
    }

    /// Settings removed or added an exception: reload the tabs on that site once the lists are ready.
    func reloadAfterAdRulesChange(site: String) {
        pageScripts.whenAdRulesReady { [weak self] in
            guard let self else { return }
            for open in self.tabs where !open.isStartPage {
                guard let key = WebAdBlock.exceptionKey(for: open.displayURL),
                      key == site || key.hasSuffix("." + site) || site.hasSuffix("." + key) else { continue }
                open.reload()
            }
        }
    }
}
