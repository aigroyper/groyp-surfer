import Foundation

/// The registrable domain ("site") of a host: `news.bbc.co.uk` → `bbc.co.uk`, `a.github.io` stays
/// `a.github.io`. Two pages are on the same site when these match.
///
/// WebKit decides "third-party" this way internally, but macOS has no public API for the Public
/// Suffix List, and the full list is too big to ship for this. The built-in rule covers the last
/// two labels, plus the common multi-part suffixes below. A suffix it doesn't know only makes two
/// unrelated sites under it look like one site, which means a link between them keeps its
/// parameters: the safe direction to be wrong in.
enum RegistrableDomain {
    /// Public suffixes with more than one label: country second-level domains that are widely used,
    /// and shared hosting domains where every subdomain belongs to someone else.
    static let multiLabelSuffixes: Set<String> = [
        // United Kingdom
        "co.uk", "org.uk", "me.uk", "ltd.uk", "plc.uk", "net.uk", "ac.uk", "gov.uk", "sch.uk", "nhs.uk", "police.uk",
        // Australia and New Zealand
        "com.au", "net.au", "org.au", "edu.au", "gov.au", "asn.au", "id.au",
        "co.nz", "net.nz", "org.nz", "govt.nz", "ac.nz", "school.nz", "geek.nz",
        // Asia
        "co.jp", "ne.jp", "or.jp", "ac.jp", "go.jp", "ed.jp", "gr.jp", "lg.jp",
        "co.kr", "or.kr", "ne.kr", "go.kr", "ac.kr", "re.kr",
        "com.cn", "net.cn", "org.cn", "gov.cn", "edu.cn", "ac.cn",
        "com.hk", "org.hk", "net.hk", "edu.hk", "gov.hk", "com.tw", "org.tw", "net.tw", "edu.tw", "gov.tw",
        "com.sg", "org.sg", "net.sg", "edu.sg", "gov.sg", "com.my", "org.my", "net.my", "gov.my",
        "co.in", "net.in", "org.in", "firm.in", "gen.in", "ind.in", "ac.in", "gov.in", "edu.in",
        "co.id", "or.id", "ac.id", "go.id", "web.id", "co.th", "or.th", "ac.th", "go.th", "in.th",
        "com.vn", "net.vn", "org.vn", "gov.vn", "edu.vn", "com.ph", "net.ph", "org.ph", "gov.ph",
        "com.pk", "net.pk", "org.pk", "gov.pk", "com.bd", "com.np", "com.lk",
        // Middle East and Africa
        "co.il", "org.il", "ac.il", "gov.il", "com.tr", "net.tr", "org.tr", "gov.tr", "edu.tr",
        "com.sa", "net.sa", "org.sa", "gov.sa", "com.eg", "gov.eg", "com.qa", "com.kw", "com.bh", "co.ae", "gov.ae",
        "co.za", "org.za", "gov.za", "ac.za", "web.za", "com.ng", "gov.ng", "co.ke", "or.ke", "go.ke", "com.gh",
        // Americas
        "com.br", "net.br", "org.br", "gov.br", "edu.br", "art.br", "blog.br",
        "com.mx", "org.mx", "gob.mx", "edu.mx", "net.mx", "com.ar", "org.ar", "gob.ar", "net.ar",
        "com.co", "org.co", "gov.co", "net.co", "com.pe", "gob.pe", "com.ve", "com.uy", "com.ec", "com.bo",
        "com.py", "cl.cl", "gob.cl", "com.do", "com.gt", "com.pa", "com.pr", "co.cr",
        // Europe
        "com.ua", "org.ua", "net.ua", "gov.ua", "in.ua", "kiev.ua", "com.pl", "net.pl", "org.pl", "gov.pl",
        "co.at", "or.at", "gv.at", "ac.at", "com.ru", "org.ru", "net.ru", "com.gr", "com.cy", "com.mt",
        "co.hu", "com.es", "nom.es", "org.es", "com.pt", "co.no", "priv.no",
        // Shared hosting: each subdomain is someone else's site.
        "github.io", "gitlab.io", "blogspot.com", "wordpress.com", "tumblr.com", "herokuapp.com",
        "appspot.com", "web.app", "firebaseapp.com", "pages.dev", "workers.dev", "vercel.app",
        "netlify.app", "azurewebsites.net", "cloudfront.net", "s3.amazonaws.com", "fly.dev",
        "onrender.com", "glitch.me", "neocities.org", "weebly.com", "wixsite.com", "substack.com",
        "medium.com", "notion.site", "translate.goog",
    ]

    /// The site of `host`. IP addresses and single-label hosts are their own site.
    static func site(of host: String) -> String {
        var host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        while host.hasSuffix(".") { host.removeLast() }
        if host.isEmpty || isIPAddress(host) { return host }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count > 2 else { return host }
        for count in [3, 2] where labels.count > count {
            if multiLabelSuffixes.contains(labels.suffix(count).joined(separator: ".")) {
                return labels.suffix(count + 1).joined(separator: ".")
            }
        }
        return labels.suffix(2).joined(separator: ".")
    }

    /// The site of a web address. Nil for anything without a host.
    static func site(of url: URL) -> String? {
        guard let host = url.host(), !host.isEmpty else { return nil }
        return site(of: host)
    }

    static func isIPAddress(_ host: String) -> Bool {
        if host.contains(":") { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    }
}

/// Link cleaning, ported from the Chromium build's navigation privacy throttle: tracking parameters
/// dropped from addresses, known tracking redirectors skipped ("debouncing"), and Google AMP
/// copies swapped for the publisher's own page. Pure functions on URLs; `TabWebController`
/// decides when they apply.
enum LinkCleaning {
    /// Which of the three cleanups apply to a load. All off on a site the person allowed.
    struct Options: Equatable {
        var stripParameters: Bool
        var debounce: Bool
        var deAmp: Bool

        static let all = Options(stripParameters: true, debounce: true, deAmp: true)
        static let none = Options(stripParameters: false, debounce: false, deAmp: false)

        var isEmpty: Bool { !stripParameters && !debounce && !deAmp }
    }

    /// Nested redirectors (a Google link to a Facebook link) unwrap in turn, up to this many.
    static let maxRedirectorDepth = 4

    /// Click and mail-campaign ids that identify the person who followed a link.
    ///
    /// Credit: the parameter names are adapted from Brave's query filter list in brave-core
    /// (https://github.com/brave/brave-core, components/query_filter), which is licensed under the
    /// Mozilla Public License 2.0 (https://mozilla.org/MPL/2.0/), plus a few newer click ids, as in
    /// the Chromium build. Compared in lowercase.
    static let trackingParameters: Set<String> = [
        "__hsfp", "__hssc", "__hstc", "__s", "_branch_match_id", "_branch_referrer",
        "_gl", "_hsenc", "_kx", "_openstat", "at_recipient_id", "at_recipient_list",
        "bbeml", "bsft_clkid", "bsft_uid", "dclid", "epik", "et_rid",
        "fb_action_ids", "fb_comment_id", "fbclid", "gbraid", "gclid", "guce_referrer",
        "guce_referrer_sig", "hsctatracking", "irclickid", "li_fat_id", "mc_eid", "ml_subscriber",
        "ml_subscriber_hash", "msclkid", "mtm_cid", "oft_c", "oft_ck", "oft_d",
        "oft_id", "oft_ids", "oft_k", "oft_lk", "oft_sk", "oly_anon_id",
        "oly_enc_id", "pk_cid", "rb_clickid", "s_cid", "sc_customer", "sc_eh",
        "sc_uid", "ss_email_id", "ttclid", "twclid", "unicorn_click_id", "vero_conv",
        "vero_id", "vgo_ee", "wbraid", "wickedid", "yclid", "ymclid", "ysclid",
    ]

    /// Groyp Surfer dropped Google Analytics' `utm_` campaign tags before this list arrived. They
    /// say which campaign a link came from rather than who clicked it, so Brave keeps them, but
    /// they are noise in a shared address and no page needs them to work.
    static let trackingPrefixes = ["utm_"]

    // MARK: Cleaning a navigation

    /// The cleaned address for a main-frame load of `url`, or nil when nothing changes.
    ///
    /// `sourceHost` is whoever sent the person here: the host of the frame that started the
    /// navigation, or for a server redirect the address that redirected. Nil means the address bar,
    /// a bookmark, another app, or an opaque origin. Parameters are only dropped on the way in from
    /// another site (a site's own links keep theirs), or after a redirector or AMP copy was skipped.
    static func clean(_ url: URL, from sourceHost: String?, options: Options) -> URL? {
        guard isWeb(url) else { return nil }
        var current = url
        var changed = false
        if options.debounce {
            for _ in 0..<maxRedirectorDepth {
                guard let next = debounced(current) else { break }
                current = next
                changed = true
            }
        }
        if options.deAmp, let next = deAmped(current) {
            current = next
            changed = true
        }
        let crossSite = sourceHost.map { $0.isEmpty || RegistrableDomain.site(of: $0) != RegistrableDomain.site(of: current) } ?? true
        if options.stripParameters, crossSite || changed, let next = strippingTrackingParameters(from: current) {
            current = next
            changed = true
        }
        return changed && current != url ? current : nil
    }

    // MARK: Tracking parameters

    /// Whether `name` tracks the person on `url`: the shared list, or a parameter that only
    /// tracks on its own site.
    static func isTrackingParameter(_ name: String, in url: URL) -> Bool {
        let name = name.lowercased()
        if trackingParameters.contains(name) { return true }
        if trackingPrefixes.contains(where: { name.hasPrefix($0) }) { return true }
        let host = url.host()?.lowercased() ?? ""
        switch name {
        case "igshid", "igsh":
            return hostIs(host, "instagram.com")
        case "ref_src", "ref_url":
            return hostIs(host, "twitter.com") || hostIs(host, "x.com")
        case "mkt_tok":
            // Marketo puts it on unsubscribe links too, where it's needed.
            return !url.path().lowercased().contains("unsubscribe")
        default:
            return false
        }
    }

    /// `url` without tracking parameters, or nil when it has none. The rest of the query is kept
    /// exactly as written, encoding and order included.
    static func strippingTrackingParameters(from url: URL) -> URL? {
        guard isWeb(url), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let query = parts.percentEncodedQuery, !query.isEmpty else { return nil }
        let pairs = query.split(separator: "&", omittingEmptySubsequences: false)
        let kept = pairs.filter { !isTrackingParameter(key(of: $0), in: url) }
        guard kept.count != pairs.count else { return nil }
        parts.percentEncodedQuery = kept.isEmpty ? nil : kept.joined(separator: "&")
        return parts.url
    }

    // MARK: Redirectors

    /// The destination of a known tracking redirector, when it is on another site. A redirector
    /// that sends you somewhere on its own site isn't tracking you out of it.
    static func debounced(_ url: URL) -> URL? {
        guard isWeb(url), let target = redirectorTarget(of: url),
              let from = RegistrableDomain.site(of: url), let to = RegistrableDomain.site(of: target),
              from != to else { return nil }
        return target
    }

    /// Where a known tracking redirector sends `url`, wherever that is.
    static func redirectorTarget(of url: URL) -> URL? {
        guard let host = url.host()?.lowercased(), let site = RegistrableDomain.site(of: url) else { return nil }
        let path = url.path(percentEncoded: true)

        if site.hasPrefix("google."), ["/url", "/imgres", "/aclk"].contains(path) {
            return path == "/imgres" ? queryTarget(url, ["imgrefurl"]) : queryTarget(url, ["q", "url", "adurl"])
        }
        if ["l.facebook.com", "lm.facebook.com", "l.messenger.com"].contains(host), path == "/l.php" {
            return queryTarget(url, ["u"])
        }
        if ["l.instagram.com", "l.threads.net", "l.threads.com"].contains(host) {
            return queryTarget(url, ["u"])
        }
        if host == "out.reddit.com" { return queryTarget(url, ["url"]) }
        if hostIs(host, "youtube.com"), path == "/redirect" { return queryTarget(url, ["q"]) }
        if host == "steamcommunity.com", path.hasPrefix("/linkfilter") { return queryTarget(url, ["url", "u"]) }
        if host == "slack-redir.net", path == "/link" { return queryTarget(url, ["url"]) }
        if host == "t.umblr.com", path == "/redirect" { return queryTarget(url, ["z"]) }
        if host == "away.vk.com" || hostIs(host, "vk.com"), path == "/away.php" { return queryTarget(url, ["to"]) }
        if host == "www.linkedin.com", path == "/redir/redirect" { return queryTarget(url, ["url"]) }
        if hostIs(host, "safelinks.protection.outlook.com") { return queryTarget(url, ["url"]) }
        if host == "duckduckgo.com", path == "/l/" { return queryTarget(url, ["uddg"]) }
        if host == "go.redirectingat.com" || host == "go.skimresources.com" { return queryTarget(url, ["url"]) }
        if host == "click.linksynergy.com" { return queryTarget(url, ["murl", "RD_PARM1"]) }
        if hostIs(host, "awin1.com"), path == "/cread.php" { return queryTarget(url, ["ued", "p"]) }
        if hostIs(host, "shareasale.com"), path == "/r.cfm" { return queryTarget(url, ["urllink"], addScheme: true) }
        if host == "exit.sc" { return queryTarget(url, ["url"]) }
        if host == "href.li" || (hostIs(host, "deviantart.com") && path == "/users/outgoing") {
            // The whole query is the destination: href.li/?https://example.com/
            return URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery.flatMap { target($0) }
        }
        if hostIs(host, "r.search.yahoo.com"), let start = path.range(of: "/RU=") {
            // …/RU=<escaped destination>/RK=…
            var rest = path[start.upperBound...]
            if let end = rest.range(of: "/R") { rest = rest[..<end.lowerBound] }
            return String(rest).removingPercentEncoding.flatMap { target($0) }
        }
        return nil
    }

    // MARK: AMP

    /// The publisher's page for a Google AMP copy (`google.com/amp/s/example.com/story`,
    /// `example-com.cdn.ampproject.org/c/s/example.com/story`), or nil.
    static func deAmped(_ url: URL) -> URL? {
        guard url.scheme?.lowercased() == "https", let host = url.host()?.lowercased(),
              let site = RegistrableDomain.site(of: url) else { return nil }
        let path = url.path(percentEncoded: true)
        var tail: Substring
        if site.hasPrefix("google."), path.hasPrefix("/amp/") {
            tail = path.dropFirst("/amp/".count)
        } else if hostIs(host, "cdn.ampproject.org"), path.hasPrefix("/c/") || path.hasPrefix("/v/") {
            tail = path.dropFirst("/c/".count)
        } else {
            return nil
        }
        var secure = false
        if tail.hasPrefix("s/") {
            tail = tail.dropFirst(2)
            secure = true
        }
        guard !tail.isEmpty, var parts = URLComponents(string: (secure ? "https://" : "http://") + tail),
              let targetHost = parts.host, targetHost.contains(".") else { return nil }
        // Keep the article's own query, minus the AMP viewer's.
        if let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery {
            let kept = query.split(separator: "&", omittingEmptySubsequences: false).filter { pair in
                let name = key(of: pair)
                return !name.hasPrefix("amp_") && name != "usqp" && name != "outputType"
            }
            if !kept.isEmpty { parts.percentEncodedQuery = kept.joined(separator: "&") }
        }
        return parts.url
    }

    /// The page an AMP document names as its original (`<link rel="canonical">`), when the page
    /// is one and the original is a different address on another host. Brave follows it after the
    /// AMP page loads; `TabWebController` does the same.
    static func ampCanonicalTarget(page: URL, canonical: String?) -> URL? {
        guard let canonical, let target = URL(string: canonical), isWeb(target),
              let from = page.host()?.lowercased(), let to = target.host()?.lowercased(),
              from != to, target != page else { return nil }
        return target
    }

    // MARK: Helpers

    static func isWeb(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
        return !(url.host() ?? "").isEmpty
    }

    /// `host` is `domain` or a subdomain of it.
    static func hostIs(_ host: String, _ domain: String) -> Bool {
        host == domain || host.hasSuffix("." + domain)
    }

    /// The decoded name of one `name=value` query pair.
    private static func key(of pair: Substring) -> String {
        let raw = String(pair.prefix { $0 != "=" })
        return raw.removingPercentEncoding ?? raw
    }

    /// The first of `names` in the query, read as a web address.
    private static func queryTarget(_ url: URL, _ names: [String], addScheme: Bool = false) -> URL? {
        guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        for item in items where names.contains(item.name) {
            return item.value.flatMap { target($0, addScheme: addScheme) }
        }
        return nil
    }

    /// `value` as an http(s) address, or nil. With `addScheme`, a bare `example.com/page` counts.
    private static func target(_ value: String, addScheme: Bool = false) -> URL? {
        if let url = URL(string: value), isWeb(url) { return url }
        if addScheme, let url = URL(string: "https://" + value), isWeb(url) { return url }
        return nil
    }
}
