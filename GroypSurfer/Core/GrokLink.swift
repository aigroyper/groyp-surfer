import Foundation

/// Builds links into Grok's normal public website. No API, no key, no private endpoints.
///
/// `https://grok.com/?q=<prompt>` submits the prompt by itself, so the app does not load it.
/// `promptURL` remains for the encoder tests. xAI doesn't document `?q=`.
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
