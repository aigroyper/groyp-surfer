import Foundation

/// Address for “search the web for this text.” Opens a results page in a new tab.
enum WebSearch {
    static func url(for text: String) -> URL? {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        var parts = URLComponents(string: "https://www.google.com/search")
        parts?.queryItems = [URLQueryItem(name: "q", value: String(query.prefix(500)))]
        return parts?.url
    }
}
