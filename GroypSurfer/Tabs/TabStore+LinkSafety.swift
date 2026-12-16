import Foundation

/// Link cleaning and the dangerous-site check, as `TabHost` hands them to each tab's controller.
extension TabStore {
    /// Settings ▸ Privacy ▸ Link cleaning for a load from `page` to `destination`. A site the
    /// person allowed (ads and trackers ▸ allowed sites) has its shields down, as in the Chromium build:
    /// its own links are left as they are, and so are links into it, so a site that needs a
    /// parameter can be fixed by allowing it.
    func linkCleaning(from page: URL?, to destination: URL) -> LinkCleaning.Options {
        let options = LinkCleaning.Options(stripParameters: settings.stripTrackingParams,
                                           debounce: settings.debounceRedirects,
                                           deAmp: settings.deAmp)
        guard !options.isEmpty else { return options }
        let exceptions = settings.adBlockExceptions
        if let page, WebAdBlock.isAllowed(page, exceptions: exceptions) { return .none }
        if WebAdBlock.isAllowed(destination, exceptions: exceptions) { return .none }
        return options
    }

    /// Address-bar input, cleaned as if it came from no site at all.
    func cleanedTypedAddress(_ url: URL) -> URL {
        LinkCleaning.clean(url, from: nil, options: linkCleaning(from: nil, to: url)) ?? url
    }

    var blocksDangerousSites: Bool { settings.blockDangerousSites }
}
