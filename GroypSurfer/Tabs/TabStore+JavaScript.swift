import Foundation

extension TabStore {
    /// Reloads the open tabs on `host` so a per-site switch (JavaScript) takes effect.
    func reloadSite(_ host: String) {
        let site = SiteHost.stripWWW(host)
        for open in tabs where !open.isStartPage && SiteHost.key(for: open.displayURL) == site {
            open.reload()
        }
    }
}
