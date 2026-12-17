import Foundation

/// Search engine used for address-bar searches and “Search the Web for…”.
/// Declared in the order Settings lists them.
enum SearchEngine: String, CaseIterable, Identifiable {
    case duckDuckGo = "duckduckgo"
    case perplexity
    case brave
    case google

    /// What a profile searches with until the person picks an engine. The choice is stored only when
    /// it is picked (`BrowserSettings.searchEngine`), so a profile that never picked one follows this.
    static let `default`: SearchEngine = .duckDuckGo

    /// What Tor windows search with until the person picks an engine for them
    /// (`TorSettings.searchEngine`). Perplexity often blocks or challenges Tor exits; DuckDuckGo
    /// welcomes them and runs an onion service.
    static let torDefault: SearchEngine = .duckDuckGo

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

    /// The engine's own onion service, used in Tor windows: the search never leaves Tor (no exit
    /// relay sees it), and the engine can't treat it as suspicious exit traffic. Only engines
    /// that publish one have it. DuckDuckGo's address is listed on duckduckgo.com and serves HTTPS
    /// with a certificate for the onion name.
    fileprivate var onionEndpoint: String? {
        switch self {
        case .duckDuckGo: "https://duckduckgogg42xjoc72x3sjasowoarfbgcmvfimaftt6twagswzczad.onion/"
        case .perplexity, .brave, .google: nil
        }
    }
}

/// Address for “search the web for this text.”
enum WebSearch {
    /// - overTor: for a Tor window. The engine's onion service is used when it has one.
    static func url(for text: String, engine: SearchEngine = .default, overTor: Bool = false) -> URL? {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        let endpoint = overTor ? engine.onionEndpoint ?? engine.endpoint : engine.endpoint
        var parts = URLComponents(string: endpoint)
        parts?.queryItems = [URLQueryItem(name: "q", value: String(query.prefix(500)))]
        return parts?.url
    }
}
