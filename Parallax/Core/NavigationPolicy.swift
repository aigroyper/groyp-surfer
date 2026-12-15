import Foundation

/// Decides what to do with a navigation a *web page* initiates (links, redirects, window.open).
/// Address-bar input goes through `InputClassifier` first; this is the second gate.
enum NavigationPolicy {
    enum Decision: Equatable {
        /// Load inside the web view.
        case allow
        /// Hand off to another app, but only after the user approves.
        case askToOpenExternally(URL)
        /// Refuse silently.
        case block
    }

    /// Schemes WebKit handles in-page. `data:`/`blob:` here are page-created resources
    /// (WebKit itself blocks top-level data: navigations); they're never typed by the user.
    /// `javascript:` is not loaded. The address bar already rejects it, and so does a page.
    static let inWebViewSchemes: Set<String> = ["http", "https", "about", "data", "blob"]

    /// WebKit's scheme for extension pages (`webkit-extension://<id>/options.html`).
    static let extensionScheme = "webkit-extension"

    /// Schemes that must never be opened, either in-page or externally.
    static let blockedSchemes: Set<String> = ["file", "filesystem", "vbscript", "javascript", "x-apple-data-detectors"]

    /// Query names stripped from a main-frame click or an address-bar load.
    static let trackingNames: Set<String> = ["fbclid", "gclid", "mc_eid", "igshid", "dclid", "msclkid", "twclid", "gbraid", "wbraid"]

    static func decide(for url: URL) -> Decision {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { return .block }
        if inWebViewSchemes.contains(scheme) { return .allow }
        // Extension pages (options, popups, new-tab pages). WebKit only lets a site load the
        // files an extension marks web-accessible.
        if scheme == extensionScheme { return .allow }
        if blockedSchemes.contains(scheme) { return .block }
        return .askToOpenExternally(url)
    }

    /// HTTPS replacement for a public `http` URL. Local and IP hosts stay on HTTP.
    static func httpsUpgrade(of url: URL) -> URL? {
        guard url.scheme?.lowercased() == "http",
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = parts.host?.lowercased(), !host.isEmpty,
              !allowsPlainHTTP(host) else { return nil }
        parts.scheme = "https"
        return parts.url
    }

    /// localhost, `*.localhost`, `*.local`, and IP literals may stay on HTTP. So may onion
    /// services: Tor encrypts the whole way to them, and most don't offer HTTPS.
    static func allowsPlainHTTP(_ host: String) -> Bool {
        let host = host.lowercased()
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") { return true }
        if host.hasSuffix(".onion") { return true }
        if host.contains(":") { return true }
        let parts = host.split(separator: ".")
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard let n = Int(part), (0...255).contains(n), String(n) == part || part == "0" else { return false }
            return true
        }
    }

    /// True for loopback, link-local, private-range and `.local` hosts. Used to keep a public page
    /// from making the app process fetch something on this Mac or the LAN.
    static func isLocalNetworkHost(_ host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") { return true }
        if host.contains(":") {
            return host == "::1" || host.hasPrefix("fe80:") || host.hasPrefix("fc") || host.hasPrefix("fd")
        }
        let octets = host.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4, host.split(separator: ".").count == 4 else { return false }
        switch (octets[0], octets[1]) {
        case (127, _), (10, _), (0, _): return true
        case (169, 254), (192, 168): return true
        case (172, 16...31): return true
        case (100, 64...127): return true
        default: return false
        }
    }

    /// Drops known click-tracking parameters. Returns nil when nothing changed.
    static func droppingTrackers(from url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = parts.queryItems, !items.isEmpty else { return nil }
        let kept = items.filter { item in
            let name = item.name.lowercased()
            if name.hasPrefix("utm_") { return false }
            return !trackingNames.contains(name)
        }
        guard kept.count != items.count else { return nil }
        parts.queryItems = kept.isEmpty ? nil : kept
        return parts.url
    }
}

/// What the address bar shows for a host. Mixed-script labels are punycode, and so is a label
/// written entirely in Cyrillic, Greek or Armenian letters that look like Latin ones (`аррӏе`).
enum HostDisplay {
    static func string(for url: URL) -> String {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = (parts.host ?? url.host)?.lowercased(), !host.isEmpty else {
            return url.absoluteString
        }
        let ascii = punycode(host)
        if shouldShowPunycode(host) {
            parts.percentEncodedHost = ascii
            return parts.string ?? url.absoluteString
        }
        // `URL.absoluteString` is punycode even for one script. The address bar keeps Unicode.
        parts.host = host
        var display = parts.string ?? url.absoluteString
        if ascii != host {
            display = display.replacingOccurrences(of: ascii, with: host)
        }
        return display
    }

    static func shouldShowPunycode(_ host: String) -> Bool {
        host.split(separator: ".").contains { labelIsMixed(String($0)) || labelIsLatinLookalike(String($0)) }
    }

    /// Lowercase Cyrillic, Greek and Armenian letters that render like Latin letters in common fonts.
    /// Hosts are lowercased before this check, so uppercase lookalikes don't matter.
    static let latinConfusables: Set<Unicode.Scalar> = Set(
        "аеорсухіјѕԁһӏԛԝҽѵѡցոսοινρϲϳ".unicodeScalars
    )

    /// A label made only of non-Latin letters that all look Latin, so the whole label could pass
    /// for an ASCII name. Digits and hyphens are ignored. A label with any other letter is left alone,
    /// so ordinary Russian or Greek names stay in Unicode.
    static func labelIsLatinLookalike(_ label: String) -> Bool {
        if label.hasPrefix("xn--") { return false }
        var letters = 0
        for scalar in label.unicodeScalars {
            if scalar.isASCII {
                if CharacterSet.letters.contains(scalar) { return false }
                continue
            }
            guard CharacterSet.letters.contains(scalar) else { continue }
            guard latinConfusables.contains(scalar) else { return false }
            letters += 1
        }
        return letters > 0
    }

    static func labelIsMixed(_ label: String) -> Bool {
        if label.hasPrefix("xn--") { return false }
        var scripts: Set<Int> = []
        for scalar in label.unicodeScalars {
            guard let script = scriptID(scalar) else { continue }
            scripts.insert(script)
            if scripts.count > 1 { return true }
        }
        return false
    }

    /// A coarse script id. Digits and marks are ignored. This SDK has no `Unicode.Script`.
    private static func scriptID(_ scalar: Unicode.Scalar) -> Int? {
        guard CharacterSet.letters.contains(scalar) else { return nil }
        let v = scalar.value
        switch v {
        case 0x0041...0x024F, 0x1E00...0x1EFF, 0x2C60...0x2C7F, 0xA720...0xA7FF:
            return 1 // Latin
        case 0x0370...0x03FF, 0x1F00...0x1FFF:
            return 2 // Greek
        case 0x0400...0x052F, 0x2DE0...0x2DFF, 0xA640...0xA69F:
            return 3 // Cyrillic
        case 0x0590...0x05FF:
            return 4 // Hebrew
        case 0x0600...0x06FF, 0x0750...0x077F, 0x08A0...0x08FF:
            return 5 // Arabic
        case 0x0900...0x097F:
            return 6 // Devanagari
        case 0x3040...0x30FF, 0x31F0...0x31FF:
            return 7 // Kana
        case 0x4E00...0x9FFF, 0x3400...0x4DBF:
            return 8 // Han
        case 0xAC00...0xD7AF, 0x1100...0x11FF:
            return 9 // Hangul
        default:
            return 100 + Int(v >> 8)
        }
    }

    static func punycode(_ host: String) -> String {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = host
        guard let absolute = parts.url?.absoluteString else { return host }
        let rest = absolute.dropFirst("https://".count)
        let end = rest.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? rest.endIndex
        let encoded = rest[..<end]
        // Drop a port if URLComponents kept one. Hosts we pass have none.
        if let colon = encoded.lastIndex(of: ":"), encoded[encoded.startIndex] != "[" {
            return String(encoded[..<colon])
        }
        return String(encoded)
    }
}
