import Foundation

/// Builds links into Grok's normal public website. No API, no key, no private endpoints.
///
/// `https://grok.com/?q=<prompt>` is the form Grok's own site accepts for opening a new
/// conversation with a prompt. xAI doesn't document it officially, so the behavior was checked in the
/// running app (see README "Grok integration") rather than assumed.
enum GrokLink {
    static let home = URL(string: "https://grok.com/")!
    static let connectors = URL(string: "https://grok.com/connectors")!

    /// RFC 3986 "unreserved" characters. Everything else, including `+`, `&`, `=`, `#`, `%`,
    /// spaces and newlines, is percent-encoded so the prompt survives byte-for-byte.
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    static func encode(_ prompt: String) -> String {
        prompt.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    static func promptURL(_ prompt: String) -> URL {
        var c = URLComponents()
        c.scheme = "https"
        c.host = "grok.com"
        c.path = "/"
        c.percentEncodedQuery = "q=" + encode(prompt)
        return c.url ?? home
    }

    static func isGrok(_ url: URL?) -> Bool {
        guard let host = url?.host()?.lowercased() else { return false }
        return host == "grok.com" || host.hasSuffix(".grok.com")
    }
}
