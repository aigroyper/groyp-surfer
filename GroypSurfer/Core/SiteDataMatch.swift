import Foundation

/// Whether a cookie domain or website-data record belongs to a site.
/// `www.` is ignored. `mail.google.com` matches a record named `google.com`.
enum SiteDataMatch {
    static func sameSite(_ name: String, host: String) -> Bool {
        let name = name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let host = SiteHost.stripWWW(host.lowercased())
        guard !name.isEmpty, !host.isEmpty else { return false }
        return name == host || host.hasSuffix("." + name) || name.hasSuffix("." + host)
    }
}
