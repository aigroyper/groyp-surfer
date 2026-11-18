import Foundation
import WebKit

/// One window's tabs. Each tab keeps the addresses you can go back and forward to.
/// Credentials are stripped. An optional WebKit interaction blob restores that list
/// in the web view; it stays inside the app sandbox and is dropped when it is large.
struct SessionSnapshot: Codable, Equatable {
    struct Entry: Codable, Equatable {
        var url: URL
        var title: String
    }

    struct Tab: Codable, Equatable {
        var url: URL
        var title: String
        var pinned: Bool
        var trail: [Entry]
        var trailIndex: Int
        /// Opaque WebKit session (back-forward list and scroll). Nil when the trail alone is enough.
        var interaction: Data?
        /// The tab's group, repeated on each of its tabs. Nil for an ungrouped tab.
        var group: TabGroup?
        /// Hidden from the strip. It comes back hidden, and loads when it is shown again.
        var hidden: Bool
        /// The split view the tab is a pane of, repeated on each pane. Nil outside a split.
        var split: Split?

        struct Split: Codable, Equatable {
            var id: UUID
            /// This pane's share of the width.
            var width: Double
        }

        init(url: URL, title: String, pinned: Bool = false, trail: [Entry] = [], trailIndex: Int = 0,
             interaction: Data? = nil, hidden: Bool = false) {
            self.url = url
            self.hidden = hidden
            self.title = title
            self.pinned = pinned
            self.trail = trail
            self.trailIndex = trailIndex
            self.interaction = interaction
        }

        private enum CodingKeys: String, CodingKey {
            case url, title, pinned, trail, trailIndex, interaction, group, hidden, split
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            url = try c.decode(URL.self, forKey: .url)
            title = try c.decode(String.self, forKey: .title)
            pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
            trail = try c.decodeIfPresent([Entry].self, forKey: .trail) ?? []
            trailIndex = try c.decodeIfPresent(Int.self, forKey: .trailIndex) ?? 0
            interaction = try c.decodeIfPresent(Data.self, forKey: .interaction)
            group = try? c.decodeIfPresent(TabGroup.self, forKey: .group)
            hidden = try c.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
            split = try? c.decodeIfPresent(Split.self, forKey: .split)
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(url, forKey: .url)
            try c.encode(title, forKey: .title)
            try c.encode(pinned, forKey: .pinned)
            try c.encode(trail, forKey: .trail)
            try c.encode(trailIndex, forKey: .trailIndex)
            try c.encodeIfPresent(interaction, forKey: .interaction)
            try c.encodeIfPresent(group, forKey: .group)
            if hidden { try c.encode(hidden, forKey: .hidden) }
            try c.encodeIfPresent(split, forKey: .split)
        }
    }

    var tabs: [Tab]
    var selectedIndex: Int
}

/// Every open window, except private ones. Private windows are not written.
struct SessionDocument: Codable, Equatable {
    struct Window: Codable, Equatable {
        var profile: String
        var tabs: [SessionSnapshot.Tab]
        var selectedIndex: Int
    }

    var windows: [Window]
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
        return Self.cleaned(snap)
    }

    func clear() { defaults.removeObject(forKey: key) }

    /// Drops non-web URLs, strips `user:password@`, and clamps the selection and trail index.
    static func cleaned(_ snap: SessionSnapshot) -> SessionSnapshot? {
        let tabs = snap.tabs.compactMap { sanitize($0) }
        guard !tabs.isEmpty else { return nil }
        return SessionSnapshot(tabs: tabs, selectedIndex: min(max(0, snap.selectedIndex), tabs.count - 1))
    }

    static func sanitize(_ tab: SessionSnapshot.Tab) -> SessionSnapshot.Tab? {
        guard let url = sanitize(tab.url) else { return nil }
        let trail = tab.trail.compactMap { entry -> SessionSnapshot.Entry? in
            guard let url = sanitize(entry.url) else { return nil }
            return SessionSnapshot.Entry(url: url, title: entry.title)
        }
        let index = trail.indices.contains(tab.trailIndex) ? tab.trailIndex : max(0, trail.count - 1)
        var clean = SessionSnapshot.Tab(url: url, title: tab.title, pinned: tab.pinned, trail: trail,
                                        trailIndex: trail.isEmpty ? 0 : index, interaction: tab.interaction,
                                        hidden: tab.hidden)
        clean.group = tab.pinned ? nil : tab.group
        clean.split = tab.hidden ? nil : tab.split
        return clean
    }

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

enum TrailStep {
    /// Moves along a restored address list. `delta` is -1 for back and +1 for forward.
    static func destination(entries: [SessionSnapshot.Entry], index: Int, delta: Int) -> (index: Int, url: URL)? {
        let next = index + delta
        guard entries.indices.contains(next) else { return nil }
        return (next, entries[next].url)
    }
}

enum InteractionArchive {
    /// Blobs larger than this are dropped. The address trail is still saved.
    static let maxBytes = 512 * 1024

    /// WebKit's `interactionState` is an opaque `NSData` on macOS. It is archived with secure
    /// coding, so restoring a session file can only ever produce `NSData`, never another class.
    /// Any other state type is not saved.
    static func capture(_ webView: WKWebView) -> Data? {
        guard webView.backForwardList.currentItem != nil,
              let state = webView.interactionState as? NSData,
              let data = try? NSKeyedArchiver.archivedData(withRootObject: state, requiringSecureCoding: true),
              data.count <= maxBytes else { return nil }
        return data
    }

    /// The `NSData` inside a saved blob, or nil when the blob is oversized or holds anything else.
    static func decode(_ data: Data) -> NSData? {
        guard data.count <= maxBytes else { return nil }
        return try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSData.self, from: data)
    }

    @discardableResult
    static func restore(_ data: Data, into webView: WKWebView) -> Bool {
        guard let state = decode(data) else { return false }
        webView.interactionState = state
        return true
    }
}
