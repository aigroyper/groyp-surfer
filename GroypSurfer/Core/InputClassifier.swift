import Foundation
import Darwin

/// The result of interpreting text typed into the unified address/prompt bar.
enum AddressInput: Equatable {
    /// Navigate the active tab directly to this URL.
    case navigate(URL)
    /// Send this text to Grok as a prompt (already trimmed of outer whitespace).
    case prompt(String)
    /// A file on this Mac, typed as a path (`/Users/…`, `~/…`) or a `file://` address. The sandbox
    /// only lets the app read a file the person picked, so it is opened through the Open dialog.
    case localFile(URL)
    /// Refuse the input. The string is a short, user-facing reason.
    case rejected(String)
    /// Nothing meaningful was typed.
    case empty
}

/// Pure, deterministic classification of address-bar input.
///
/// Rules, applied in order (see README "Address bar rules" and `InputClassifierTests`):
///  1. Trim outer whitespace/newlines. Empty → `.empty`.
///  1a. A path on this Mac (`/Users/…`, `/Volumes/…`, `~/…`) or a `file:///…` address → `.localFile`.
///  2. Anything beginning with a dangerous scheme (`javascript:`, `vbscript:`, `data:`,
///     `file:`, `blob:`, `filesystem:`) → `.rejected`, even if it contains spaces.
///  3. `http://` / `https://` with a valid host → `.navigate` (spaces in the path are
///     percent-encoded). An invalid explicit http(s) URL → `.rejected`.
///  4. `groyp://settings[/<section>]` → `.navigate` (an `InternalPage`). The old
///     `parallax://` name of a page navigates to its `groyp://` address. Any other
///     `groyp://` address, or any other `scheme://…` → `.rejected`.
///  5. Input containing whitespace → `.prompt`.
///  6. Other well-known non-web schemes without `//` (`mailto:`, `tel:`, `about:` …) → `.rejected`.
///  7. A bare address → `.navigate`:
///       - `localhost` / `*.localhost`, IPv4, or bracketed IPv6 (optional port, path) → `http://`
///       - `*.onion` (an onion service, reached in Tor windows) → `http://`
///       - a dotted domain whose last label is a known TLD (optional port, path) → `https://`
///       - a single-label host *with an explicit port* (e.g. `devbox:8080`) → `http://`
///  8. Everything else → `.prompt`.
enum InputClassifier {

    /// Schemes that can execute script or reach local/opaque content. Always rejected.
    static let dangerousSchemes: Set<String> = [
        "javascript", "vbscript", "data", "file", "blob", "filesystem",
    ]

    /// Non-web schemes we recognise and refuse to open from the address bar.
    static let nonWebSchemes: Set<String> = [
        "about", "view-source", "mailto", "tel", "sms", "facetime", "facetime-audio",
        "ftp", "ftps", "ws", "wss", "chrome", "chrome-extension", "safari-extension",
        "webkit", "x-apple", "itms", "itms-apps", "macappstore", "intent", "content",
    ]

    static func classify(_ raw: String) -> AddressInput {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .empty }
        if let file = localFileURL(text) { return .localFile(file) }

        if let scheme = leadingScheme(of: text) {
            let lower = scheme.lowercased()
            if dangerousSchemes.contains(lower) {
                return .rejected("\(lower): addresses are blocked for your safety.")
            }
            let afterColon = text.index(text.startIndex, offsetBy: scheme.count + 1)
            let hasSlashes = text[afterColon...].hasPrefix("//")
            if hasSlashes {
                if lower == "http" || lower == "https" {
                    return explicitWebURL(text)
                }
                if InternalPage.isInternalScheme(lower) {
                    // An old parallax:// address opens the same page under its groyp:// name.
                    guard let url = URL(string: text), let page = InternalPage(url: url) else {
                        return .rejected("There’s no Groyp Surfer page at that address.")
                    }
                    return .navigate(lower == InternalPage.scheme ? url : page.url)
                }
                return .rejected("\(lower):// links aren’t supported.")
            }
        }

        if text.rangeOfCharacter(from: .whitespacesAndNewlines) != nil {
            return .prompt(text)
        }

        if let scheme = leadingScheme(of: text), nonWebSchemes.contains(scheme.lowercased()) {
            return .rejected("\(scheme.lowercased()): links can’t be opened from the address bar.")
        }

        if let url = bareAddressURL(text) {
            return .navigate(url)
        }
        return .prompt(text)
    }

    // MARK: - Local files

    /// Top-level folders a typed path may start with. Anything else that starts with "/" stays a
    /// search, so "/r/politics" or "/imagine a cat" are not taken for files.
    static let localRoots: Set<String> = [
        "Users", "Volumes", "Applications", "Library", "System", "private", "tmp", "var", "opt", "etc", "usr", "Network",
    ]

    /// The file a typed path or `file://` address names, or nil. `~` is the person's home folder,
    /// not the app's sandbox container.
    static func localFileURL(_ text: String, home: String = realHomeDirectory) -> URL? {
        guard !text.contains("\n") else { return nil }
        if text.lowercased().hasPrefix("file://") {
            guard let url = URL(string: text, encodingInvalidCharacters: true), url.isFileURL,
                  url.host(percentEncoded: false).map({ $0.isEmpty || $0 == "localhost" }) ?? true,
                  url.path(percentEncoded: false).count > 1 else { return nil }
            return URL(fileURLWithPath: url.path(percentEncoded: false)).standardizedFileURL
        }
        var path = text
        if path == "~" || path.hasPrefix("~/") {
            path = home + path.dropFirst()
        } else {
            guard path.hasPrefix("/"),
                  let root = path.dropFirst().split(separator: "/", maxSplits: 1).first,
                  localRoots.contains(String(root)) else { return nil }
        }
        return URL(fileURLWithPath: path).standardizedFileURL
    }

    /// The person's home folder. In the sandbox `NSHomeDirectory()` is the app's container.
    static var realHomeDirectory: String {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir { return String(cString: dir) }
        return NSHomeDirectory()
    }

    // MARK: - Explicit http(s)

    private static func explicitWebURL(_ text: String) -> AddressInput {
        // The authority (between "//" and the first / ? #) must not contain whitespace;
        // otherwise this is prose that happens to start with a URL ("https://x.com is great").
        guard let slashes = text.range(of: "//") else { return .rejected("That address isn’t valid.") }
        let rest = text[slashes.upperBound...]
        let authority = rest.prefix { !"/?#".contains($0) }
        if authority.rangeOfCharacter(from: .whitespacesAndNewlines) != nil {
            return .prompt(text)
        }
        guard !authority.isEmpty,
              let url = URL(string: text, encodingInvalidCharacters: true),
              let host = url.host(percentEncoded: false), !host.isEmpty,
              isValidExplicitHost(host)
        else {
            return .rejected("That address isn’t valid.")
        }
        return .navigate(url)
    }

    private static func isValidExplicitHost(_ host: String) -> Bool {
        let h = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
        if isIPv6(h) || isIPv4(h) { return true }
        let labels = h.lowercased().trimmingSuffix(".").split(separator: ".", omittingEmptySubsequences: false)
        return !labels.isEmpty && labels.allSatisfy { isValidLabel($0) }
    }

    // MARK: - Bare addresses

    static func bareAddressURL(_ text: String) -> URL? {
        let splitIndex = text.firstIndex { "/?#".contains($0) } ?? text.endIndex
        let authority = String(text[..<splitIndex])
        let remainder = String(text[splitIndex...])
        guard !authority.isEmpty, !authority.contains("@") else { return nil }

        var host: String
        var portText: String? = nil
        let scheme: String

        if authority.hasPrefix("[") {
            guard let close = authority.firstIndex(of: "]") else { return nil }
            host = String(authority[authority.index(after: authority.startIndex)..<close])
            let after = authority[authority.index(after: close)...]
            if !after.isEmpty {
                guard after.hasPrefix(":"), parsePort(after.dropFirst()) != nil else { return nil }
                portText = String(after.dropFirst())
            }
            guard isIPv6(host) else { return nil }
            host = "[\(host.lowercased())]"
            scheme = "http"
        } else {
            let parts = authority.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count <= 2 else { return nil }
            host = String(parts[0]).lowercased().trimmingSuffix(".")
            if parts.count == 2 {
                guard parsePort(parts[1]) != nil else { return nil }
                portText = String(parts[1])
            }
            guard !host.isEmpty else { return nil }

            if host == "localhost" || (host.hasSuffix(".localhost") && isDomain(host, requireKnownTLD: false)) {
                scheme = "http"
            } else if isIPv4(host) {
                scheme = "http"
            } else if host.hasSuffix(".onion") && isDomain(host, requireKnownTLD: false) {
                scheme = "http" // onion services: Tor encrypts end to end; few offer HTTPS
            } else if isDomain(host, requireKnownTLD: true) {
                scheme = "https"
            } else if portText != nil, isValidLabel(Substring(host)), host.contains(where: \.isLetter) {
                scheme = "http" // single-label dev host with an explicit port, e.g. devbox:8080
            } else {
                return nil
            }
        }

        // Paths/queries must start with "/", "?" or "#" – anything else isn't a URL tail.
        let port = portText.map { ":\($0)" } ?? ""
        let tail = remainder.isEmpty ? "/" : (remainder.hasPrefix("/") ? remainder : "/" + remainder)
        return URL(string: "\(scheme)://\(host)\(port)\(tail)", encodingInvalidCharacters: true)
    }

    // MARK: - Helpers

    /// Returns the scheme token if the text starts with `scheme:` (RFC 3986 scheme syntax).
    static func leadingScheme(of text: String) -> String? {
        guard let colon = text.firstIndex(of: ":") else { return nil }
        let candidate = text[..<colon]
        guard let first = candidate.first, first.isASCII, first.isLetter else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789+.-")
        guard candidate.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return String(candidate)
    }

    static func parsePort<S: StringProtocol>(_ s: S) -> Int? {
        guard !s.isEmpty, s.count <= 5, s.allSatisfy({ $0.isASCII && $0.isNumber }),
              let n = Int(s), (1...65535).contains(n) else { return nil }
        return n
    }

    static func isIPv4(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { p in
            guard !p.isEmpty, p.count <= 3, p.allSatisfy({ $0.isASCII && $0.isNumber }) else { return false }
            if p.count > 1 && p.hasPrefix("0") { return false }
            return Int(p).map { $0 <= 255 } ?? false
        }
    }

    static func isIPv6(_ s: String) -> Bool {
        guard s.contains(":") else { return false }
        var addr = in6_addr()
        return s.withCString { inet_pton(AF_INET6, $0, &addr) } == 1
    }

    static func isValidLabel(_ label: Substring) -> Bool {
        guard (1...63).contains(label.count), label.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
            return false
        }
        return label.first != "-" && label.last != "-"
    }

    static func isDomain(_ host: String, requireKnownTLD: Bool) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ isValidLabel($0) }) else { return false }
        guard requireKnownTLD else { return true }
        return KnownTLDs.contains(String(labels.last!))
    }
}

/// A compact top-level-domain allow-list used to decide whether `word.word` is an address.
/// Country-code TLDs are accepted, plus punycode (`xn--`) and
/// the common generic TLDs below. Uncommon gTLDs can still be reached by typing `https://`.
enum KnownTLDs {
    static let generic: Set<String> = [
        "com", "net", "org", "edu", "gov", "mil", "int", "info", "biz", "name", "pro", "mobi",
        "aero", "asia", "coop", "jobs", "museum", "travel", "xxx", "tel", "cat", "post",
        "app", "dev", "page", "new", "blog", "shop", "store", "online", "site", "website", "web",
        "tech", "cloud", "xyz", "top", "icu", "vip", "club", "fun", "space", "live", "life",
        "world", "today", "news", "media", "studio", "design", "art", "wiki", "link", "click",
        "email", "agency", "company", "solutions", "services", "systems", "network", "digital",
        "social", "team", "zone", "run", "game", "games", "software", "tools", "codes", "host",
        "law", "bank", "health", "tv", "fm", "ai", "io", "gg", "me", "co", "cc", "ly", "so",
        "mozilla", "google", "apple", "amazon", "microsoft", "youtube", "local", "test",
        "academy", "center", "city", "community", "events", "finance", "help", "ink", "land",
        "love", "money", "one", "photo", "photos", "plus", "press", "rocks", "school", "science",
        "support", "work", "works", "chat", "bot", "inc", "llc", "ltd", "eco", "earth", "gay",
    ]

    /// ISO 3166 country-code TLDs delegated in the root zone (plus .eu, .su, .ac, .uk).
    static let countryCodes: Set<String> = [
        "ac", "ad", "ae", "af", "ag", "ai", "al", "am", "ao", "aq", "ar", "as", "at", "au", "aw", "ax", "az", "ba", "bb", "bd",
        "be", "bf", "bg", "bh", "bi", "bj", "bm", "bn", "bo", "br", "bs", "bt", "bw", "by", "bz", "ca", "cc", "cd", "cf", "cg",
        "ch", "ci", "ck", "cl", "cm", "cn", "co", "cr", "cu", "cv", "cw", "cx", "cy", "cz", "de", "dj", "dk", "dm", "do", "dz",
        "ec", "ee", "eg", "er", "es", "et", "eu", "fi", "fj", "fk", "fm", "fo", "fr", "ga", "gd", "ge", "gf", "gg", "gh", "gi",
        "gl", "gm", "gn", "gp", "gq", "gr", "gs", "gt", "gu", "gw", "gy", "hk", "hm", "hn", "hr", "ht", "hu", "id", "ie", "il",
        "im", "in", "io", "iq", "ir", "is", "it", "je", "jm", "jo", "jp", "ke", "kg", "kh", "ki", "km", "kn", "kp", "kr", "kw",
        "ky", "kz", "la", "lb", "lc", "li", "lk", "lr", "ls", "lt", "lu", "lv", "ly", "ma", "mc", "md", "me", "mg", "mh", "mk",
        "ml", "mm", "mn", "mo", "mp", "mq", "mr", "ms", "mt", "mu", "mv", "mw", "mx", "my", "mz", "na", "nc", "ne", "nf", "ng",
        "ni", "nl", "no", "np", "nr", "nu", "nz", "om", "pa", "pe", "pf", "pg", "ph", "pk", "pl", "pm", "pn", "pr", "ps", "pt",
        "pw", "py", "qa", "re", "ro", "rs", "ru", "rw", "sa", "sb", "sc", "sd", "se", "sg", "sh", "si", "sk", "sl", "sm", "sn",
        "so", "sr", "ss", "st", "su", "sv", "sx", "sy", "sz", "tc", "td", "tf", "tg", "th", "tj", "tk", "tl", "tm", "tn", "to",
        "tr", "tt", "tv", "tw", "tz", "ua", "ug", "uk", "us", "uy", "uz", "va", "vc", "ve", "vg", "vi", "vn", "vu", "wf", "ws",
        "ye", "yt", "za", "zm", "zw",
    ]

    static func contains(_ tld: String) -> Bool {
        let t = tld.lowercased()
        if t.hasPrefix("xn--") && t.count > 4 { return true }
        if countryCodes.contains(t) { return true }
        return generic.contains(t)
    }
}

private extension String {
    func trimmingSuffix(_ suffix: String) -> String {
        hasSuffix(suffix) && count > suffix.count ? String(dropLast(suffix.count)) : self
    }
}
