import Foundation

/// Search engine used for address-bar searches and “Search the Web for…”.
enum SearchEngine: String, CaseIterable, Identifiable {
    case duckDuckGo = "duckduckgo"
    case brave
    case google
    case perplexity

    static let `default`: SearchEngine = .duckDuckGo

    var id: String { rawValue }

    var label: String {
        switch self {
        case .duckDuckGo: "DuckDuckGo"
        case .brave: "Brave"
        case .google: "Google"
        case .perplexity: "Perplexity"
        }
    }

    fileprivate var endpoint: String {
        switch self {
        case .duckDuckGo: "https://duckduckgo.com/"
        case .brave: "https://search.brave.com/search"
        case .google: "https://www.google.com/search"
        case .perplexity: "https://www.perplexity.ai/search"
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
