import Foundation

/// Search engine used for address-bar searches and “Search the Web for…”.
/// Declared in the order Settings lists them.
enum SearchEngine: String, CaseIterable, Identifiable {
    case perplexity
    case duckDuckGo = "duckduckgo"
    case brave
    case google

    /// What a profile searches with until the person picks an engine. The choice is stored only when
    /// it is picked (`BrowserSettings.searchEngine`), so a profile that never picked one follows this.
    static let `default`: SearchEngine = .perplexity

    var id: String { rawValue }

    var label: String {
        switch self {
        case .perplexity: "Perplexity"
        case .duckDuckGo: "DuckDuckGo"
        case .brave: "Brave"
        case .google: "Google"
        }
    }

    fileprivate var endpoint: String {
        switch self {
        case .perplexity: "https://www.perplexity.ai/search"
        case .duckDuckGo: "https://duckduckgo.com/"
        case .brave: "https://search.brave.com/search"
        case .google: "https://www.google.com/search"
        }
    }
}

/// Address for “search the web for this text.”
enum WebSearch {
    static func url(for text: String, engine: SearchEngine = .default) -> URL? {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        var parts = URLComponents(string: engine.endpoint)
        parts?.queryItems = [URLQueryItem(name: "q", value: String(query.prefix(500)))]
        return parts?.url
    }
}
