import Foundation

/// A site search shortcut, as in Chrome's Settings ▸ Search engine ▸ Site search:
/// typing `yt cats` in the address bar searches YouTube for "cats".
struct SiteSearch: Codable, Identifiable, Equatable, Hashable {
    /// What you type before the space, such as `yt`. Lowercased, no spaces.
    var keyword: String
    var name: String
    /// The search address with `%s` where the query goes.
    var template: String

    var id: String { keyword }

    static let defaults: [SiteSearch] = [
        SiteSearch(keyword: "yt", name: "YouTube", template: "https://www.youtube.com/results?search_query=%s"),
        SiteSearch(keyword: "wiki", name: "Wikipedia", template: "https://en.wikipedia.org/wiki/Special:Search?search=%s"),
        SiteSearch(keyword: "ddg", name: "DuckDuckGo", template: "https://duckduckgo.com/?q=%s"),
        SiteSearch(keyword: "gh", name: "GitHub", template: "https://github.com/search?q=%s"),
        SiteSearch(keyword: "amz", name: "Amazon", template: "https://www.amazon.com/s?k=%s"),
        SiteSearch(keyword: "maps", name: "Apple Maps", template: "https://maps.apple.com/?q=%s"),
    ]

    /// The address for `query`, or nil when the template is not an http(s) address.
    func url(for query: String) -> URL? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, template.contains("%s"),
              let encoded = String(trimmed.prefix(500)).addingPercentEncoding(withAllowedCharacters: Self.queryAllowed)
        else { return nil }
        let address = template.replacingOccurrences(of: "%s", with: encoded)
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host() != nil else { return nil }
        return url
    }

    /// Query characters that pass through unencoded. `&`, `=`, `+`, `#` and `?` are encoded.
    private static let queryAllowed: CharacterSet = {
        var set = CharacterSet.urlQueryAllowed
        set.remove(charactersIn: "&=+#?/")
        return set
    }()

    /// `yt cats` → (YouTube, "cats"). The keyword must be followed by a space and some text.
    static func match(_ text: String, in list: [SiteSearch]) -> (search: SiteSearch, query: String)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let space = trimmed.firstIndex(where: { $0 == " " || $0 == "\t" }) else { return nil }
        let keyword = trimmed[..<space].lowercased()
        let query = trimmed[space...].trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty, let search = list.first(where: { $0.keyword == keyword }) else { return nil }
        return (search, query)
    }

    /// Builds an entry from Settings fields. Nil when the keyword or address can't work.
    static func make(keyword: String, name: String, template: String) -> SiteSearch? {
        let key = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let address = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !key.contains(where: \.isWhitespace), address.contains("%s") else { return nil }
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let entry = SiteSearch(keyword: key, name: title.isEmpty ? key : title, template: address)
        return entry.url(for: "test") == nil ? nil : entry
    }
}
