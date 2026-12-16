import Foundation

/// Converts Adblock Plus and uBlock Origin filter lists into WebKit content-blocker rules.
///
/// WebKit's content blocker is declarative: a URL regex (a small subset of regex), a few
/// conditions, and an action. Filter lists are written for engines that run code, so a share of
/// their lines can't be expressed and are skipped, counted by reason in `stats`:
/// redirects, CSP and parameter rewriting, scriptlets, procedural cosmetics and HTML filters.
///
/// Exceptions (`@@`) become `ignore-previous-rules`, which only cancels rules earlier in the
/// same compiled list. So the output keeps every kind of rule in its own band, in an order where
/// each exception follows what it overrides, and `parts(…)` copies every exception band into
/// each list when the rules need more than one list:
///
/// 1. generic cosmetic rules, 2. `$generichide` exceptions, 3. site cosmetic rules,
/// 4. `$elemhide` exceptions, 5. network blocks, 6. network exceptions,
/// 7. `$document` exceptions, 8. `$important` blocks, 9. `$important` exceptions,
/// then the person's own allowed sites (`siteExceptions`).
struct FilterListConverter {
    struct Options: Hashable {
        var level: AdBlockLevel = .standard
        var cosmetic = true
    }

    /// What was converted and what was skipped, by reason.
    struct Stats {
        var networkBlocks = 0
        var networkExceptions = 0
        var genericSelectors = 0
        var siteSelectors = 0
        var cosmeticExceptions = 0
        var skipped: [String: Int] = [:]
        var skippedTotal: Int { skipped.values.reduce(0, +) }

        mutating func skip(_ reason: String) { skipped[reason, default: 0] += 1 }

        var summary: String {
            let reasons = skipped.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
            return "network blocks \(networkBlocks), network exceptions \(networkExceptions), "
                + "generic selectors \(genericSelectors), site selectors \(siteSelectors), "
                + "cosmetic exceptions \(cosmeticExceptions); skipped \(skippedTotal): \(reasons)"
        }
    }

    /// Finds a list's `!#include` file: the path as written and the including file's address.
    /// Returns the included file's address and text, or nil when it isn't available.
    typealias IncludeResolver = (_ path: String, _ base: URL) -> (url: URL, text: String)?

    /// Bumped whenever the output for the same input changes, so cached compiled lists are rebuilt.
    static let version = 1
    /// WebKit refuses a list with more rules than this.
    static let maxRulesPerList = 150_000
    /// `!#include` files are followed this deep, as uBlock Origin does.
    static let maxIncludeDepth = 2
    /// Selectors per `css-display-none` rule. WebKit drops a rule whose selector it can't parse,
    /// so small groups keep one bad selector from taking many good ones with it.
    static let selectorsPerRule = 20

    let options: Options
    private(set) var stats = Stats()
    /// Rules taken from each list, by list id (network rules and cosmetic selectors).
    private(set) var rulesPerList: [String: Int] = [:]

    private var lines: [(line: Substring, list: String)] = []

    init(options: Options = Options()) {
        self.options = options
    }

    // MARK: Input

    /// Adds a list's text. `url` is where it came from, for its `!#include` lines.
    mutating func add(_ text: String, listID: String, url: URL? = nil, include: IncludeResolver? = nil) {
        add(text, listID: listID, url: url, include: include, depth: 0)
    }

    private mutating func add(_ text: String, listID: String, url: URL?, include: IncludeResolver?, depth: Int) {
        // Each entry: whether lines are kept at this `!#if` depth.
        var conditions: [Bool] = []
        for raw in text.split(omittingEmptySubsequences: true, whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let line = raw.trimmingWhitespace()
            guard !line.isEmpty else { continue }
            if line.hasPrefix("!#") {
                if line.hasPrefix("!#if ") {
                    let outer = conditions.last ?? true
                    var parser = ConditionParser(line.dropFirst(5))
                    conditions.append(outer && parser.parse())
                } else if line.hasPrefix("!#else") {
                    if !conditions.isEmpty {
                        let outer = conditions.count < 2 || conditions[conditions.count - 2]
                        conditions[conditions.count - 1] = outer && !conditions[conditions.count - 1]
                    }
                } else if line.hasPrefix("!#endif") {
                    if !conditions.isEmpty { conditions.removeLast() }
                } else if line.hasPrefix("!#include "), conditions.last ?? true,
                          depth < Self.maxIncludeDepth, let url, let include {
                    let path = String(line.dropFirst(10)).trimmingCharacters(in: .whitespaces)
                    if let included = include(path, url) {
                        add(included.text, listID: listID, url: included.url, include: include, depth: depth + 1)
                    }
                }
                continue
            }
            if let last = conditions.last, !last { continue }
            if line.first == "!" || line.first == "[" { continue }
            lines.append((line, listID))
        }
    }

    // MARK: Output

    /// The converted rules, in bands (see the type's comment).
    struct Bands {
        var genericCosmetic: [ContentBlockerRule] = []
        var generichideExceptions: [ContentBlockerRule] = []
        var siteCosmetic: [ContentBlockerRule] = []
        var elemhideExceptions: [ContentBlockerRule] = []
        var blocks: [ContentBlockerRule] = []
        var exceptions: [ContentBlockerRule] = []
        var documentExceptions: [ContentBlockerRule] = []
        var important: [ContentBlockerRule] = []
        var importantExceptions: [ContentBlockerRule] = []

        /// In list order; `true` marks a band of exceptions, which every list needs a copy of.
        var ordered: [(rules: [ContentBlockerRule], exceptions: Bool)] {
            [(genericCosmetic, false), (generichideExceptions, true), (siteCosmetic, false),
             (elemhideExceptions, true), (blocks, false), (exceptions, true),
             (documentExceptions, true), (important, false), (importantExceptions, true)]
        }

        var count: Int { ordered.reduce(0) { $0 + $1.rules.count } }
        var exceptionCount: Int { ordered.filter(\.exceptions).reduce(0) { $0 + $1.rules.count } }
    }

    /// Converts everything added so far.
    mutating func convert() -> Bands {
        var collector = Collector(options: options)
        let badFilters = Set(lines.compactMap { Self.badFilterTarget($0.line) })
        for (line, list) in lines {
            if !badFilters.isEmpty, badFilters.contains(line) {
                collector.stats.skip("badfilter")
                continue
            }
            if collector.add(line) { rulesPerList[list, default: 0] += 1 }
        }
        lines = []
        let bands = collector.bands()
        stats = collector.stats
        return bands
    }

    /// The rules split into lists WebKit accepts, each ending with the person's allowed sites.
    /// Every list carries every exception band, because `ignore-previous-rules` only reaches
    /// earlier rules in its own list.
    static func parts(_ bands: Bands, siteExceptions: [String], maxRules: Int = maxRulesPerList) -> [[ContentBlockerRule]] {
        let trailer = siteExceptionRule(siteExceptions)
        let fixed = bands.exceptionCount + (trailer == nil ? 0 : 1)
        let body = bands.count - bands.exceptionCount
        let budget = max(maxRules - fixed, 1)
        let partCount = max(1, (body + budget - 1) / budget)
        // Even parts compile in about the same time.
        let perPart = max(1, (body + partCount - 1) / partCount)
        var parts: [[ContentBlockerRule]] = []
        for part in 0..<partCount {
            let start = part * perPart, end = min(body, start + perPart)
            var rules: [ContentBlockerRule] = []
            rules.reserveCapacity(end - start + fixed)
            var offset = 0
            for band in bands.ordered {
                if band.exceptions {
                    rules += band.rules
                } else {
                    let lower = max(start - offset, 0), upper = min(end - offset, band.rules.count)
                    if lower < upper { rules += band.rules[lower..<upper] }
                    offset += band.rules.count
                }
            }
            if let trailer { rules.append(trailer) }
            parts.append(rules)
        }
        return parts
    }

    /// The last rule of each list: nothing above it applies on the sites the person allowed.
    static func siteExceptionRule(_ sites: [String]) -> ContentBlockerRule? {
        let sites = WebAdBlock.normalizedExceptions(sites)
        guard !sites.isEmpty else { return nil }
        return ContentBlockerRule(urlFilter: ".*", ifTopURL: sites.map(WebAdBlock.filter(for:)), action: .ignorePreviousRules)
    }

    /// For a `$badfilter` line, the line it cancels: the same filter without that option.
    static func badFilterTarget(_ line: Substring) -> Substring? {
        guard line.contains("badfilter"), let dollar = line.lastIndex(of: "$") else { return nil }
        let options = line[line.index(after: dollar)...].split(separator: ",")
        guard options.contains("badfilter") else { return nil }
        let kept = options.filter { $0 != "badfilter" }
        return kept.isEmpty ? line[..<dollar] : Substring(line[..<dollar] + "$" + kept.joined(separator: ","))
    }
}

// MARK: - Conversion

private struct Collector {
    let options: FilterListConverter.Options
    var stats = FilterListConverter.Stats()

    var blocks = OrderedRules()
    var exceptions = OrderedRules()
    var documentExceptions = OrderedRules()
    var important = OrderedRules()
    var importantExceptions = OrderedRules()
    var generichideExceptions = OrderedRules()
    var elemhideExceptions = OrderedRules()

    var genericSelectors: [String] = []
    var genericSeen = Set<String>()
    /// Selectors with a `#@#` exception anywhere. WebKit can't take one selector out of the
    /// generic set for one site, so the generic rule is dropped.
    var genericExcepted = Set<String>()
    var siteSelectors: [SiteKey: [String]] = [:]
    var siteOrder: [SiteKey] = []
    var siteSeen = Set<String>()
    /// `site#@#selector`: the sites where that selector's site rules don't apply.
    var siteExcepted: [String: Set<String>] = [:]

    struct SiteKey: Hashable { var include: [String]; var exclude: [String] }

    init(options: FilterListConverter.Options) {
        self.options = options
    }

    /// Converts one line. False when it was skipped.
    mutating func add(_ line: Substring) -> Bool {
        if let marker = Self.cosmeticMarker(in: line) {
            return cosmetic(line, marker: marker)
        }
        if line.first == "#" { return false }  // A hosts-file comment.
        if let host = Self.hostsFileHost(line) {
            return network(Substring("||" + host + "^"))
        }
        return network(line)
    }

    // MARK: Cosmetic

    /// Cosmetic separators: the marker, whether it's an exception, and whether WebKit can apply it.
    /// The others are AdGuard's extended CSS, scriptlets and style injection.
    static let cosmeticMarkers: [(String, Bool, Bool)] = [
        ("##", false, true), ("#@#", true, true), ("#?#", false, false), ("#@?#", true, false),
        ("#$#", false, false), ("#@$#", true, false), ("#%#", false, false), ("#@%#", true, false),
    ]

    /// Where `##`, `#@#` or an extended marker starts, and how long it is.
    static func cosmeticMarker(in line: Substring) -> (range: Range<Substring.Index>, exception: Bool, supported: Bool)? {
        var index = line.startIndex
        while let hash = line[index...].firstIndex(of: "#") {
            let rest = line[hash...]
            for (marker, exception, supported) in cosmeticMarkers where rest.hasPrefix(marker) {
                let prefix = line[..<hash]
                // A network rule can contain "#" in its pattern; a domain list can't contain these.
                if prefix.contains(where: { $0 == "/" || $0 == "|" || $0 == "^" || $0 == "$" || $0 == "?" }),
                   !prefix.hasPrefix("/") {
                    return nil
                }
                return (hash..<line.index(hash, offsetBy: marker.count), exception, supported)
            }
            index = line.index(after: hash)
        }
        // AdGuard's HTML filters use "$$"; checked after "#" markers so a URL fragment isn't one.
        if let range = line.range(of: "$$"), !line[..<range.lowerBound].contains("/") {
            return (range, false, false)
        }
        return nil
    }

    /// Selector syntax only uBlock Origin's or AdGuard's own engines run.
    static let proceduralMarkers = [
        ":has-text(", ":-abp-", ":xpath(", ":upward(", ":style(", ":remove(", ":remove-attr(",
        ":remove-class(", ":matches-css", ":matches-path(", ":matches-attr(", ":matches-prop(",
        ":matches-media(", ":min-text-length(", ":watch-attr(", ":others(", ":nth-ancestor(",
        ":contains(", ":if(", ":if-not(", ":shadow-root", "{", "}",
    ]

    mutating func cosmetic(_ line: Substring, marker: (range: Range<Substring.Index>, exception: Bool, supported: Bool)) -> Bool {
        guard marker.supported else { stats.skip("AdGuard extended cosmetic or HTML filter"); return false }
        let selector = line[marker.range.upperBound...].trimmingWhitespace()
        if selector.hasPrefix("+js(") { stats.skip("scriptlet (##+js)"); return false }
        if selector.hasPrefix("^") { stats.skip("HTML filter (##^)"); return false }
        guard !selector.isEmpty else { stats.skip("empty selector"); return false }
        if Self.proceduralMarkers.contains(where: { selector.contains($0) }) {
            stats.skip("procedural cosmetic")
            return false
        }
        guard options.cosmetic else { stats.skip("cosmetic filtering off"); return false }
        let selectorText = String(selector)
        let domainText = line[..<marker.range.lowerBound]
        var include: [String] = [], exclude: [String] = []
        var unusable = false
        for raw in domainText.split(separator: ",") {
            var domain = raw.trimmingWhitespace()
            let negated = domain.hasPrefix("~")
            if negated { domain = domain.dropFirst() }
            if domain == "*" || domain.isEmpty { continue }
            guard let clean = Self.conditionDomain(domain) else { unusable = true; continue }
            if negated { exclude.append(clean) } else { include.append(clean) }
        }
        if marker.exception {
            stats.cosmeticExceptions += 1
            genericExcepted.insert(selectorText)
            for domain in include { siteExcepted[selectorText, default: []].insert(domain) }
            return true
        }
        if unusable && (include.isEmpty || !exclude.isEmpty) {
            // An entity (`google.*`) or regex domain WebKit can't name, and nothing else to go on.
            stats.skip("cosmetic domain WebKit can't match")
            return false
        }
        if include.isEmpty && exclude.isEmpty {
            guard genericSeen.insert(selectorText).inserted else { return true }
            genericSelectors.append(selectorText)
            stats.genericSelectors += 1
            return true
        }
        if !include.isEmpty && !exclude.isEmpty {
            // WebKit takes if-domain or unless-domain, not both. Keep the sites with no excluded
            // subdomain; an exclusion outside every included site changes nothing.
            include = include.filter { site in !exclude.contains { $0 == site || $0.hasSuffix("." + site) } }
            exclude = []
            guard !include.isEmpty else { stats.skip("mixed include and exclude domains"); return false }
        }
        let key = SiteKey(include: include.sorted(), exclude: exclude.sorted())
        guard siteSeen.insert(key.include.joined(separator: ",") + "|" + key.exclude.joined(separator: ",") + "|" + selectorText).inserted else {
            return true
        }
        if siteSelectors[key] == nil { siteOrder.append(key) }
        siteSelectors[key, default: []].append(selectorText)
        stats.siteSelectors += 1
        return true
    }

    // MARK: Network

    /// "0.0.0.0 example.com" and "127.0.0.1 example.com" lines of a hosts file.
    static func hostsFileHost(_ line: Substring) -> Substring? {
        for prefix in ["0.0.0.0", "127.0.0.1"] where line.hasPrefix(prefix) {
            let rest = line.dropFirst(prefix.count)
            guard let first = rest.first, first == " " || first == "\t" else { return nil }
            var host = rest.trimmingWhitespace()
            if let comment = host.firstIndex(of: "#") { host = host[..<comment].trimmingWhitespace() }
            guard !host.isEmpty, host != "0.0.0.0", host != "localhost",
                  host.allSatisfy(isHostCharacter) else { return nil }
            return host
        }
        return nil
    }

    static func isHostCharacter(_ c: Character) -> Bool {
        c.isASCII && (c.isLetter || c.isNumber || c == "-" || c == "." || c == "_")
    }

    /// A bare hostname is that host, as in uBlock Origin; as a plain pattern it would match any
    /// address that merely contains it.
    /// File names like `_chartbeat.js` are patterns, not hosts.
    static func isBareHostname(_ line: Substring) -> Bool {
        guard line.contains("."), let first = line.first, first.isLetter || first.isNumber, line.last != ".",
              line.allSatisfy({ isHostCharacter($0) && $0 != "_" }),
              let tld = line.split(separator: ".").last, tld.count >= 2, tld.allSatisfy(\.isLetter) else { return false }
        return !fileExtensions.contains(tld.lowercased())
    }

    static let fileExtensions: Set<String> = [
        "js", "mjs", "css", "gif", "png", "jpg", "jpeg", "webp", "svg", "ico", "php", "html", "htm", "cgi",
        "asp", "aspx", "jsp", "json", "xml", "txt", "swf", "mp4", "webm", "woff", "woff2",
    ]

    enum Party { case first, third }

    /// WebKit's resource types for an option, or nil when it isn't a type option.
    static func resourceTypes(_ option: Substring) -> [String]? {
        switch option {
        case "script": ["script"]
        case "image": ["image"]
        case "stylesheet", "css": ["style-sheet"]
        case "font": ["font"]
        case "media": ["media"]
        case "subdocument", "frame": ["document"]
        case "xmlhttprequest", "xhr", "websocket", "other", "webrtc": ["raw"]
        case "ping", "beacon": ["ping"]
        case "popup": ["popup"]
        case "document", "doc": ["document"]
        case "object", "object-subrequest": []
        case "all": allTypes
        default: nil
        }
    }

    /// Every type WebKit names. "raw" covers fetch, XHR, WebSocket and the rest.
    static let allTypes = ["document", "image", "style-sheet", "script", "font", "raw", "svg-document", "media", "popup", "ping"]
    /// A rule with no type option: everything but pop-ups (ABP's default). "document" is there for
    /// frames; a page you open yourself is first-party, so at Standard it can't match.
    static let defaultTypes = ["document", "image", "style-sheet", "script", "font", "raw", "svg-document", "media", "ping"]

    /// Options that ask for something WebKit can't do, and the reason the rule is skipped.
    static func unsupportedReason(_ name: Substring) -> String? {
        switch name {
        case "badfilter": "badfilter"
        case "redirect", "redirect-rule", "rewrite", "empty", "mp4": "$redirect"
        case "csp", "inline-script", "inline-font": "$csp"
        case "removeparam", "queryprune": "$removeparam"
        case "replace": "$replace"
        case "urlskip", "uritransform", "urltransform": "$urlskip or $uritransform"
        case "denyallow": "$denyallow"
        case "to": "$to"
        case "header", "method", "ipaddress", "permissions", "cname", "genericblock", "popunder",
             "cookie", "stealth", "content", "jsinject", "extension", "network", "app", "hls",
             "jsonprune", "xmlprune", "referrerpolicy", "specificblock", "urlblock", "elemhide-css":
            "$" + name
        default: nil
        }
    }

    mutating func network(_ input: Substring) -> Bool {
        var line = input
        let exception = line.hasPrefix("@@")
        if exception { line = line.dropFirst(2) }

        // Split off the options. A regex rule's options follow its closing slash.
        var pattern = line
        var optionText: Substring = ""
        if line.hasPrefix("/"), let range = line.range(of: "/$", options: .backwards), range.lowerBound > line.startIndex {
            pattern = line[..<line.index(after: range.lowerBound)]
            optionText = line[range.upperBound...]
        } else if !(line.count > 2 && line.hasPrefix("/") && line.hasSuffix("/")),
                  let dollar = line.lastIndex(of: "$"), dollar != line.index(before: line.endIndex) {
            pattern = line[..<dollar]
            optionText = line[line.index(after: dollar)...]
        }

        var party: Party?
        var types: Set<String>?
        var negatedTypes = Set<String>()
        var include: [String] = [], exclude: [String] = []
        var caseSensitive = false, isImportant = false
        var elemhide = false, generichide = false
        var hasDocumentType = false
        for option in optionText.split(separator: ",") {
            let option = option.trimmingWhitespace()
            let name = option.split(separator: "=", maxSplits: 1).first ?? option
            let negated = name.hasPrefix("~")
            let bare = negated ? name.dropFirst() : name
            guard !bare.isEmpty, bare.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
                stats.skip("options WebKit can't read")
                return false
            }
            if bare.allSatisfy({ $0 == "_" }) || bare == "reason" { continue }  // uBlock no-op and label.
            if let reason = Self.unsupportedReason(bare) { stats.skip(reason); return false }
            switch bare {
            case "third-party", "3p", "strict3p":
                party = negated ? .first : .third
            case "first-party", "1p", "strict1p":
                party = negated ? .third : .first
            case "match-case":
                caseSensitive = true
            case "important":
                isImportant = true
            case "elemhide", "ehide", "specifichide", "shide":
                elemhide = true
            case "generichide", "ghide":
                generichide = true
            case "domain", "from":
                let value = option.dropFirst(name.count + 1)
                for raw in value.split(separator: "|") {
                    let isNegated = raw.hasPrefix("~")
                    guard let domain = Self.conditionDomain(isNegated ? raw.dropFirst() : raw) else {
                        stats.skip("$domain WebKit can't match (entity or regex)")
                        return false
                    }
                    if isNegated { exclude.append(domain) } else { include.append(domain) }
                }
            default:
                guard let mapped = Self.resourceTypes(bare) else {
                    stats.skip("unknown option $" + bare)
                    return false
                }
                if negated {
                    negatedTypes.formUnion(mapped)
                } else {
                    if bare == "document" || bare == "doc" || bare == "all" { hasDocumentType = true }
                    types = (types ?? []).union(mapped)
                }
            }
        }
        if let explicit = types, explicit.isEmpty, negatedTypes.isEmpty {
            stats.skip("$object (WebKit has no plug-ins)")
            return false
        }

        if pattern.contains(where: { $0 == " " || $0 == "\t" }) {
            // Not a filter: a hosts-file line for a non-host, or prose.
            stats.skip("pattern WebKit can't match")
            return false
        }
        if pattern.isEmpty || pattern == "*" {
            if include.isEmpty && !exception && !hasDocumentType {
                // A filter that blocks every address on every site is a list mistake.
                stats.skip("pattern matches everything")
                return false
            }
        } else if !exception, !pattern.hasPrefix("|"), !pattern.hasPrefix("/"), Self.isBareHostname(pattern) {
            pattern = Substring("||" + pattern + "^")
        }
        guard let converted = Self.urlFilters(pattern) else {
            stats.skip(pattern.hasPrefix("/") ? "regex WebKit can't run" : "pattern WebKit can't match")
            return false
        }

        // WebKit takes if-domain or unless-domain, not both. Keep the sites with no excluded
        // subdomain; an exclusion outside every included site changes nothing.
        if !include.isEmpty && !exclude.isEmpty {
            include = include.filter { site in !exclude.contains { $0 == site || $0.hasSuffix("." + site) } }
            exclude = []
            if include.isEmpty { stats.skip("mixed include and exclude domains"); return false }
        }
        var base = ContentBlockerRule(urlFilter: "", caseSensitive: caseSensitive, action: exception ? .ignorePreviousRules : .block)
        if !include.isEmpty { base.ifDomain = include.map { "*" + $0 } }
        if !exclude.isEmpty { base.unlessDomain = exclude.map { "*" + $0 } }
        switch party {
        case .first: base.loadType = "first-party"
        case .third: base.loadType = "third-party"
        case nil: break
        }

        if exception {
            return addException(base, converted: converted, types: types, negatedTypes: negatedTypes,
                                document: hasDocumentType, elemhide: elemhide, generichide: generichide,
                                important: isImportant)
        }
        if elemhide || generichide {
            stats.skip("hiding option on a block rule")
            return false
        }

        // Standard: third-party loads only, like Brave's Standard. A $document rule still stops
        // the page itself (the badware lists), and a first-party-only rule has nothing left.
        if options.level == .standard {
            if party == .first { stats.skip("first-party only (Standard)"); return false }
            if !hasDocumentType { base.loadType = "third-party" }
        }
        var resolved = types ?? Set(Self.defaultTypes)
        resolved.subtract(negatedTypes)
        guard !resolved.isEmpty else { stats.skip("no resource types left"); return false }
        // Aggressive, no type given, and more than a bare host: don't stop the page you open,
        // but still block it as a third-party frame.
        var frameRule: ContentBlockerRule?
        if options.level == .aggressive, types == nil, base.loadType == nil, !converted.hostOnly,
           resolved.contains("document") {
            resolved.remove("document")
            frameRule = base
            frameRule?.resourceTypes = ["document"]
            frameRule?.loadType = "third-party"
        }
        base.resourceTypes = Self.allTypes.filter(resolved.contains)
        for filter in converted.filters {
            var rule = base
            rule.urlFilter = filter
            if isImportant { important.append(rule) } else { blocks.append(rule) }
            if var frame = frameRule {
                frame.urlFilter = filter
                blocks.append(frame)
            }
        }
        stats.networkBlocks += 1
        return true
    }

    private mutating func addException(_ base: ContentBlockerRule, converted: URLFilters, types: Set<String>?,
                                       negatedTypes: Set<String>, document: Bool, elemhide: Bool,
                                       generichide: Bool, important: Bool) -> Bool {
        stats.networkExceptions += 1
        // Page-wide exceptions: the page's address decides, not each request's.
        if document || elemhide || generichide {
            var page = base
            page.urlFilter = ".*"
            page.loadType = nil
            page.resourceTypes = nil
            page.caseSensitive = false
            if page.ifDomain == nil && page.unlessDomain == nil {
                if let host = converted.host {
                    page.ifDomain = ["*" + host]
                } else if converted.filters != [".*"] {
                    page.ifTopURL = converted.filters
                }
            } else if converted.filters != [".*"] {
                // `@@||a.com^$document,domain=b.com`: WebKit can't take both; rare, and skipped.
                stats.skip("page exception with $domain and a pattern")
                return false
            }
            if page.ifDomain == nil && page.unlessDomain == nil && page.ifTopURL == nil {
                stats.skip("page exception for every site")
                return false
            }
            if document {
                documentExceptions.append(page)
            } else if elemhide {
                guard options.cosmetic else { return true }
                elemhideExceptions.append(page)
            } else {
                guard options.cosmetic else { return true }
                generichideExceptions.append(page)
            }
            // `$document` and the hiding options apply to the page only.
            let others = (types ?? []).subtracting(["document"])
            guard !others.isEmpty else { return true }
            return addRequestException(base, converted: converted, types: others, negatedTypes: [], important: important)
        }
        return addRequestException(base, converted: converted, types: types, negatedTypes: negatedTypes, important: important)
    }

    private mutating func addRequestException(_ base: ContentBlockerRule, converted: URLFilters, types: Set<String>?,
                                              negatedTypes: Set<String>, important: Bool) -> Bool {
        var resolved = types ?? Set(Self.allTypes)
        resolved.subtract(negatedTypes)
        guard !resolved.isEmpty else { return false }
        var rule = base
        rule.resourceTypes = resolved.count == Self.allTypes.count ? nil : Self.allTypes.filter(resolved.contains)
        for filter in converted.filters {
            rule.urlFilter = filter
            if important { importantExceptions.append(rule) } else { exceptions.append(rule) }
        }
        return true
    }

    /// A domain for if-domain or unless-domain: lowercase ASCII, without a leading dot. Nil for
    /// uBlock's entity (`google.*`) and regex domains, which WebKit can't name.
    static func conditionDomain(_ raw: Substring) -> String? {
        var domain = raw.trimmingWhitespace()
        if domain.hasPrefix(".") { domain = domain.dropFirst() }
        guard !domain.isEmpty, !domain.hasSuffix(".*"), !domain.hasPrefix("/"), !domain.contains("*"),
              domain.allSatisfy(isHostCharacter) else { return nil }
        return domain.lowercased()
    }

    // MARK: Patterns

    struct URLFilters {
        var filters: [String]
        /// The host when the pattern is exactly `||host^`.
        var host: String?
        var hostOnly: Bool { host != nil }
    }

    /// The WebKit url-filter regexes for a filter pattern, or nil when WebKit can't match it.
    static func urlFilters(_ pattern: Substring) -> URLFilters? {
        if pattern.isEmpty || pattern == "*" { return URLFilters(filters: [".*"]) }
        if pattern.count > 2, pattern.hasPrefix("/"), pattern.hasSuffix("/") {
            let body = pattern.dropFirst().dropLast()
            return isWebKitRegex(body) ? URLFilters(filters: [String(body)]) : nil
        }
        return patternFilters(pattern)
    }

    /// Characters a separator (`^`) never is: letters, digits, and `_ - . %`.
    static let separatorClass = "[^a-zA-Z0-9_.%-]"
    /// `||`: the scheme, then the host or one of its subdomains.
    static let hostAnchor = "^[^:]+://+([^:/]+\\.)?"

    static func patternFilters(_ input: Substring) -> URLFilters? {
        guard input.allSatisfy(\.isASCII) else { return nil }
        var pattern = input
        var out = ""
        var inHost = false
        if pattern.hasPrefix("||") {
            out = hostAnchor
            pattern = pattern.dropFirst(2)
            inHost = true
        } else if pattern.hasPrefix("|") {
            out = "^"
            pattern = pattern.dropFirst()
        } else {
            while pattern.hasPrefix("*") { pattern = pattern.dropFirst() }
        }
        var endAnchor = false
        if pattern.hasSuffix("|") {
            endAnchor = true
            pattern = pattern.dropLast()
        }
        var trailingSeparator = false
        if pattern.hasSuffix("^") {
            trailingSeparator = true
            pattern = pattern.dropLast()
        }
        if !endAnchor && !trailingSeparator {
            while pattern.hasSuffix("*") { pattern = pattern.dropLast() }
        }
        guard !pattern.contains("|") else { return nil }
        // `||host^` exactly, so a page exception can use if-domain.
        var host: String?
        if inHost, trailingSeparator, !endAnchor, !pattern.isEmpty, pattern.allSatisfy(isHostCharacter) {
            host = pattern.lowercased()
        }
        var lastWasStar = false
        for c in pattern {
            switch c {
            case "*":
                if !lastWasStar { out += ".*" }
                lastWasStar = true
                inHost = false
                continue
            case "^":
                out += inHost ? "[/:]" : separatorClass
                inHost = false
            case ".", "+", "?", "(", ")", "[", "]", "{", "}", "\\", "$":
                out += "\\" + String(c)
                if c != "." { inHost = false }
            default:
                if !isHostCharacter(c) { inHost = false }
                out.append(c)
            }
            lastWasStar = false
        }
        if trailingSeparator {
            if inHost {
                // An address always has "/" or ":" after the host.
                out += "[/:]"
            } else if endAnchor {
                out += separatorClass
            } else {
                // A separator or the end of the address. WebKit has no alternation, so two rules.
                return URLFilters(filters: [out + separatorClass, out + "$"], host: host)
            }
        }
        if endAnchor { out += "$" }
        if out.isEmpty || out == "^" { return URLFilters(filters: [".*"], host: host) }
        return URLFilters(filters: [out], host: host)
    }

    /// WebKit's url-filter is a small regex subset: no alternation, no counted repetition, no
    /// character class escapes, no lookaround or backreferences, ASCII only, and `^` and `$`
    /// only at the ends.
    static func isWebKitRegex(_ regex: Substring) -> Bool {
        guard regex.allSatisfy(\.isASCII) else { return false }
        if regex.contains("|") || regex.contains("{") { return false }
        // Non-capturing groups are fine; lookarounds aren't.
        if regex.contains("(?=") || regex.contains("(?!") || regex.contains("(?<") { return false }
        if regex.contains("*?") || regex.contains("+?") || regex.contains("??") { return false }
        var escaped = false
        var previous: Character = " "
        for (offset, c) in regex.enumerated() {
            if escaped {
                // \d \w \s \b and backreferences have no WebKit equivalent.
                if c.isLetter || c.isNumber { return false }
                escaped = false
                previous = c
                continue
            }
            switch c {
            case "\\": escaped = true
            case "^": if offset != 0 && previous != "[" { return false }
            case "$": if offset != regex.count - 1 { return false }
            default: break
            }
            previous = c
        }
        return !escaped
    }

    // MARK: Output

    func bands() -> FilterListConverter.Bands {
        var bands = FilterListConverter.Bands()
        let size = FilterListConverter.selectorsPerRule
        let generic = genericSelectors.filter { !genericExcepted.contains($0) }
        for start in stride(from: 0, to: generic.count, by: size) {
            let chunk = generic[start..<min(start + size, generic.count)]
            bands.genericCosmetic.append(ContentBlockerRule(urlFilter: ".*", action: .cssDisplayNone(chunk.joined(separator: ", "))))
        }
        for key in siteOrder {
            guard let selectors = siteSelectors[key] else { continue }
            // Each selector's own exceptions narrow its sites. Group again by what's left.
            var groups: [[String]: [String]] = [:]
            var order: [[String]] = []
            for selector in selectors {
                var include = key.include
                if let excepted = siteExcepted[selector] {
                    include.removeAll { excepted.contains($0) }
                    if include.isEmpty && !key.include.isEmpty { continue }
                }
                if groups[include] == nil { order.append(include) }
                groups[include, default: []].append(selector)
            }
            for include in order {
                let selectors = groups[include] ?? []
                for start in stride(from: 0, to: selectors.count, by: size) {
                    let chunk = selectors[start..<min(start + size, selectors.count)]
                    var rule = ContentBlockerRule(urlFilter: ".*", action: .cssDisplayNone(chunk.joined(separator: ", ")))
                    if !include.isEmpty { rule.ifDomain = include.map { "*" + $0 } }
                    if !key.exclude.isEmpty { rule.unlessDomain = key.exclude.map { "*" + $0 } }
                    bands.siteCosmetic.append(rule)
                }
            }
        }
        bands.generichideExceptions = generichideExceptions.rules
        bands.elemhideExceptions = elemhideExceptions.rules
        bands.blocks = blocks.rules
        bands.exceptions = exceptions.rules
        bands.documentExceptions = documentExceptions.rules
        bands.important = important.rules
        bands.importantExceptions = importantExceptions.rules
        return bands
    }
}

/// Rules in the order first seen, each once: the lists overlap a lot.
private struct OrderedRules {
    private(set) var rules: [ContentBlockerRule] = []
    private var seen = Set<ContentBlockerRule>()

    mutating func append(_ rule: ContentBlockerRule) {
        if seen.insert(rule).inserted { rules.append(rule) }
    }
}

/// Evaluates a uBlock Origin `!#if` condition for WebKit: Safari's tokens are true.
private struct ConditionParser {
    static let trueTokens: Set<Substring> = ["env_safari", "cap_user_stylesheet"]
    let text: [Character]
    var position = 0

    init(_ text: Substring) { self.text = Array(text) }

    mutating func parse() -> Bool { parseOr() }

    private mutating func skipSpace() {
        while position < text.count, text[position].isWhitespace { position += 1 }
    }

    private func next(_ token: String) -> Bool {
        let chars = Array(token)
        guard position + chars.count <= text.count else { return false }
        return Array(text[position..<position + chars.count]) == chars
    }

    private mutating func parseOr() -> Bool {
        var value = parseAnd()
        skipSpace()
        while next("||") {
            position += 2
            value = parseAnd() || value
            skipSpace()
        }
        return value
    }

    private mutating func parseAnd() -> Bool {
        var value = parseUnary()
        skipSpace()
        while next("&&") {
            position += 2
            value = parseUnary() && value
            skipSpace()
        }
        return value
    }

    private mutating func parseUnary() -> Bool {
        skipSpace()
        if position < text.count, text[position] == "!" {
            position += 1
            return !parseUnary()
        }
        if position < text.count, text[position] == "(" {
            position += 1
            let value = parseOr()
            skipSpace()
            if position < text.count, text[position] == ")" { position += 1 }
            return value
        }
        let start = position
        while position < text.count, text[position].isLetter || text[position].isNumber || text[position] == "_" {
            position += 1
        }
        guard position > start else {
            position += 1  // Skip a stray character rather than loop.
            return false
        }
        return Self.trueTokens.contains(Substring(String(text[start..<position])))
    }
}

extension Substring {
    func trimmingWhitespace() -> Substring {
        var s = self
        while let f = s.first, f == " " || f == "\t" || f == "\r" { s = s.dropFirst() }
        while let l = s.last, l == " " || l == "\t" || l == "\r" { s = s.dropLast() }
        return s
    }
}
