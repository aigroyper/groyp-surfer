import Foundation

/// What survives a relaunch: tab URLs and which tab was selected. That's all.
/// No page state, form contents, history, or credentials.
struct SessionSnapshot: Codable, Equatable {
    struct Tab: Codable, Equatable {
        var url: URL
        var title: String
    }
    var tabs: [Tab]
    var selectedIndex: Int
}

struct SessionStore {
    let defaults: UserDefaults
    var key = "parallax.session.v1"

    static let standard = SessionStore(defaults: .standard)

    func save(_ snapshot: SessionSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: key)
    }

    func load() -> SessionSnapshot? {
        guard let data = defaults.data(forKey: key),
              let snap = try? JSONDecoder().decode(SessionSnapshot.self, from: data) else { return nil }
        let tabs = snap.tabs.compactMap { t in Self.sanitize(t.url).map { SessionSnapshot.Tab(url: $0, title: t.title) } }
        guard !tabs.isEmpty else { return nil }
        return SessionSnapshot(tabs: tabs, selectedIndex: min(max(0, snap.selectedIndex), tabs.count - 1))
    }

    func clear() { defaults.removeObject(forKey: key) }

    /// Only http(s) URLs are persisted, with any embedded `user:password@` credentials removed.
    static func sanitize(_ url: URL?) -> URL? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var c = URLComponents(url: url, resolvingAgainstBaseURL: false), c.host?.isEmpty == false
        else { return nil }
        c.user = nil
        c.password = nil
        return c.url
    }
}
