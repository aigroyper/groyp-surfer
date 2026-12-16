import Foundation

/// One downloadable ad or tracker filter list (Settings ▸ General ▸ Ads and trackers ▸ Filter lists).
struct FilterList: Identifiable, Hashable {
    let id: String
    let title: String
    let description: String
    let url: URL
    /// On until the person turns it off.
    let defaultOn: Bool
}

/// The lists Groyp Surfer offers: Brave's defaults plus the opt-in ones it lists, each from its own
/// publisher. The same ids, titles and defaults as the Chromium build, so the two browsers describe a
/// list the same way.
enum FilterListCatalog {
    static let lists: [FilterList] = [
        list("easylist", "EasyList", "The main list of ads.",
             "https://easylist.to/easylist/easylist.txt", on: true),
        list("easyprivacy", "EasyPrivacy", "Trackers, analytics and web beacons.",
             "https://easylist.to/easylist/easyprivacy.txt", on: true),
        list("ublock-filters", "uBlock filters", "uBlock Origin's own ad and tracker rules.",
             "https://ublockorigin.github.io/uAssets/filters/filters.txt", on: true),
        list("ublock-privacy", "uBlock filters – Privacy", "More trackers, including ones EasyPrivacy misses.",
             "https://ublockorigin.github.io/uAssets/filters/privacy.txt", on: true),
        list("ublock-badware", "uBlock filters – Badware risks", "Sites known for scams, fake downloads and malware.",
             "https://ublockorigin.github.io/uAssets/filters/badware.txt", on: true),
        list("ublock-unbreak", "uBlock filters – Unbreak", "Exceptions that keep sites working with the other lists on.",
             "https://ublockorigin.github.io/uAssets/filters/unbreak.txt", on: true),
        list("peter-lowe", "Peter Lowe's Ad and tracking server list", "A short list of ad and tracking servers.",
             "https://pgl.yoyo.org/adservers/serverlist.php?hostformat=adblockplus&showintro=1&mimetype=plaintext",
             on: true),
        list("easylist-cookie", "EasyList Cookie List", "Hides cookie consent notices.",
             "https://secure.fanboy.co.nz/fanboy-cookiemonster.txt", on: true),
        list("adguard-app-banners", "AdGuard Mobile App Banners",
             "Hides \"Open in the app\" and \"Get the app\" notices.",
             "https://filters.adtidy.org/extension/ublock/filters/20.txt", on: false),
        list("fanboy-social", "Fanboy's Social Blocking List", "Share buttons, like boxes and social widgets.",
             "https://easylist.to/easylist/fanboy-social.txt", on: false),
        list("fanboy-annoyances", "Fanboy's Annoyance List",
             "Pop-overs, newsletter boxes, chat widgets and other clutter. Includes the cookie and social lists.",
             "https://secure.fanboy.co.nz/fanboy-annoyance.txt", on: false),
        list("ublock-annoyances", "uBlock filters – Annoyances", "uBlock Origin's clutter rules.",
             "https://ublockorigin.github.io/uAssets/filters/annoyances.txt", on: false),
        list("adguard-base", "AdGuard Base filter", "AdGuard's main list. Overlaps EasyList and is large.",
             "https://filters.adtidy.org/extension/ublock/filters/2.txt", on: false),
        list("adguard-tracking", "AdGuard Tracking Protection", "AdGuard's tracker list. Very large.",
             "https://filters.adtidy.org/extension/ublock/filters/3.txt", on: false),
        list("urlhaus", "Online Malicious URL Blocklist", "Addresses that currently spread malware (URLhaus).",
             "https://malware-filter.gitlab.io/malware-filter/urlhaus-filter-online.txt", on: false),
        list("phishing", "Phishing URL Blocklist", "Known phishing pages (OpenPhish, PhishTank).",
             "https://malware-filter.gitlab.io/malware-filter/phishing-filter.txt", on: false),
    ]

    static let defaultIDs: [String] = lists.filter(\.defaultOn).map(\.id)

    static func list(id: String) -> FilterList? { lists.first { $0.id == id } }

    /// The lists turned on, in catalog order. `saved == nil` (never changed) means the defaults.
    /// Ids no longer in the catalog are ignored.
    static func enabled(_ saved: [String]?) -> [FilterList] {
        let ids = Set(saved ?? defaultIDs)
        return lists.filter { ids.contains($0.id) }
    }

    /// The saved setting after turning `id` on or off, starting from the defaults if it was never changed.
    static func setting(_ saved: [String]?, turning id: String, on: Bool) -> [String] {
        var ids = enabled(saved).map(\.id)
        if on, !ids.contains(id) { ids.append(id) }
        if !on { ids.removeAll { $0 == id } }
        return lists.map(\.id).filter(ids.contains)
    }

    private static func list(_ id: String, _ title: String, _ description: String, _ url: String, on: Bool) -> FilterList {
        FilterList(id: id, title: title, description: description, url: URL(string: url)!, defaultOn: on)
    }
}
