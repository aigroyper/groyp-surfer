import Foundation

/// Blocks Google, Facebook, X and LinkedIn sign-in buttons, like boxes and embeds on other
/// sites (Settings ▸ General ▸ Ads and trackers). These load from the service and tell it
/// which pages you read, signed in or not. Each service is its own switch, and nothing is
/// blocked on the service's own sites, so signing in to Gmail or posting on X still works.
///
/// The same requests as the Chromium build's `ClassifySocialRequest`.
enum SocialBlocking {
    enum Service: String, CaseIterable {
        case google, facebook, twitter, linkedIn

        /// Request addresses that count as this service's widgets, as WebKit url-filters.
        var filters: [String] {
            var filters: [String] = []
            switch self {
            case .google:
                filters.append(SocialBlocking.url("accounts.google.com", path: "/gsi/"))
                filters.append(SocialBlocking.url("accounts.google.com", path: "/o/oauth2/iframe"))
                filters.append(SocialBlocking.url("smartlock.google.com", path: "/"))
                filters.append(SocialBlocking.url("apis.google.com", path: "/js/platform.js"))
            case .facebook:
                filters.append(SocialBlocking.url("connect.facebook.net", path: "/"))
                filters.append(SocialBlocking.url("staticxx.facebook.com", path: "/x/connect/"))
                for host in ["www.facebook.com", "facebook.com", "web.facebook.com"] {
                    // /plugins/…, /dialog/…, and versioned /v18.0/plugins/…
                    filters.append(SocialBlocking.url(host, path: "/plugins/"))
                    filters.append(SocialBlocking.url(host, path: "/dialog/"))
                    filters.append(SocialBlocking.exactHost(host) + "/v[^/]*/plugins/")
                }
            case .twitter:
                for host in ["platform.twitter.com", "platform.x.com", "cdn.syndication.twimg.com",
                             "syndication.x.com", "publish.twitter.com", "publish.x.com"] {
                    filters.append(SocialBlocking.url(host, path: "/"))
                }
                // syndication.twitter.com and its subdomains.
                filters.append(WebAdBlock.filter(for: "syndication.twitter.com"))
            case .linkedIn:
                filters.append(SocialBlocking.url("platform.linkedin.com", path: "/"))
                for path in ["/embed/", "/pages-extensions/", "/countserv/"] {
                    filters.append(SocialBlocking.url("www.linkedin.com", path: path))
                }
            }
            return filters
        }

        /// The service's own sites, and their subdomains, where nothing is blocked. As top-URL
        /// patterns, because Google's are every country domain (google.co.uk, google.de, …).
        var ownSites: [String] {
            let sites: [String]
            switch self {
            case .google:
                sites = ["youtube.com", "gmail.com", "blogger.com", "googleusercontent.com", "withgoogle.com"]
            case .facebook:
                sites = ["facebook.com", "messenger.com", "instagram.com", "fb.com", "meta.com", "threads.net", "threads.com"]
            case .twitter:
                sites = ["twitter.com", "x.com", "twimg.com"]
            case .linkedIn:
                sites = ["linkedin.com", "licdn.com"]
            }
            var patterns = sites.map { WebAdBlock.filter(for: $0) }
            if self == .google { patterns.insert("^[^:]+://+([^:/]+\\.)?google\\.[^:/]+[:/]", at: 0) }
            return patterns
        }
    }

    static let identifierPrefix = "parallax.social"

    /// The services switched on in `settings`.
    @MainActor
    static func services(_ settings: BrowserSettings) -> [Service] {
        var services: [Service] = []
        if settings.blockSocialGoogle { services.append(.google) }
        if settings.blockSocialFacebook { services.append(.facebook) }
        if settings.blockSocialTwitter { services.append(.twitter) }
        if settings.blockSocialLinkedIn { services.append(.linkedIn) }
        return services
    }

    /// The rule list's name: one per combination of services and allowed sites.
    static func identifier(_ services: [Service], exceptions: [String]) -> String {
        let names = services.map(\.rawValue).joined(separator: "+")
        let exceptionsID = WebAdBlock.identifier(exceptions: exceptions).dropFirst(WebAdBlock.ruleIdentifier.count)
        return identifierPrefix + "." + names + exceptionsID
    }

    /// The rules for `services`, ending with the person's allowed sites. Nil when none is on.
    static func rulesJSON(_ services: [Service], exceptions: [String]) -> String? {
        guard !services.isEmpty else { return nil }
        var rules: [ContentBlockerRule] = []
        for service in services {
            for filter in service.filters {
                rules.append(ContentBlockerRule(urlFilter: filter, unlessTopURL: service.ownSites, action: .block))
            }
        }
        if let trailer = FilterListConverter.siteExceptionRule(exceptions) { rules.append(trailer) }
        return ContentBlockerRule.json(rules)
    }

    /// `host` exactly (no subdomains), then `path`.
    static func url(_ host: String, path: String) -> String {
        exactHost(host) + ContentRules.literal(path)
    }

    static func exactHost(_ host: String) -> String {
        "^[^:]+://+" + ContentRules.literal(host) + "(:[0-9]+)?"
    }
}
