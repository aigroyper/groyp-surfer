import Foundation

/// One saved login. `site` is the normalized key from `LoginSite.key(for:)`.
struct SavedLogin: Codable, Identifiable, Equatable, Hashable {
    var id = UUID()
    var site: String
    var username: String
    var password: String
    var created = Date()
    var lastUsed: Date?
    /// Personal or Work. Missing on older vaults, which means Personal.
    var profile: String?

    init(id: UUID = UUID(), site: String, username: String, password: String,
         created: Date = Date(), lastUsed: Date? = nil, profile: String? = nil) {
        self.id = id
        self.site = site
        self.username = username
        self.password = password
        self.created = created
        self.lastUsed = lastUsed
        self.profile = profile
    }

    private enum CodingKeys: String, CodingKey {
        case id, site, username, password, created, lastUsed, profile
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        site = try c.decode(String.self, forKey: .site)
        username = try c.decode(String.self, forKey: .username)
        password = try c.decode(String.self, forKey: .password)
        created = try c.decodeIfPresent(Date.self, forKey: .created) ?? Date()
        lastUsed = try c.decodeIfPresent(Date.self, forKey: .lastUsed)
        profile = try c.decodeIfPresent(String.self, forKey: .profile)
    }

    var matchesPersonal: Bool { (profile ?? BrowserProfile.personal.rawValue) == BrowserProfile.personal.rawValue }

    func offered(in window: BrowserProfile) -> Bool {
        (profile ?? BrowserProfile.personal.rawValue) == window.rawValue
    }
}

/// Everything the encrypted vault holds.
struct VaultContents: Codable, Equatable {
    var version = 1
    var logins: [SavedLogin] = []
    /// Sites where the user chose "Never" for saving.
    var neverSave: [String] = []
}

/// A login the page just submitted, as seen by the capture script.
struct LoginCandidate: Equatable {
    var site: String
    var username: String
    var password: String
}

enum LoginSite {
    /// The key logins are stored and matched under: the lowercased host without a leading
    /// `www.`, plus `:port` when the port isn't the scheme's default. Only HTTPS pages, or
    /// plain HTTP on this machine, get a key. Credentials are never saved for or filled into
    /// other HTTP pages.
    static func key(scheme: String?, host: String?, port: Int?) -> String? {
        guard let scheme = scheme?.lowercased(), var host = host?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("[") && host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        let isLocal = host == "localhost" || host.hasSuffix(".localhost") || host == "127.0.0.1" || host == "::1"
        let defaultPort: Int
        switch scheme {
        case "https": defaultPort = 443
        case "http" where isLocal: defaultPort = 80
        default: return nil
        }
        if host.hasPrefix("www."), host.count > 4 { host.removeFirst(4) }
        if host.contains(":") { host = "[\(host)]" } // IPv6
        if let port, port != 0, port != defaultPort { return "\(host):\(port)" }
        return host
    }

    static func key(for url: URL?) -> String? {
        guard let url else { return nil }
        return key(scheme: url.scheme, host: url.host(), port: url.port)
    }
}

/// What to do with a submitted login (Chrome's rules).
enum CandidateDecision: Equatable {
    case ignore                         // nothing to offer
    case offerSave                      // new login for this site
    case offerUpdate(existing: SavedLogin) // same username, new password
    case alreadySaved(existing: SavedLogin) // identical: just bump lastUsed
}

extension VaultContents {
    func logins(forSite site: String, window: BrowserProfile? = nil) -> [SavedLogin] {
        logins.filter { $0.site == site && (window == nil || $0.offered(in: window!)) }
            .sorted { ($0.lastUsed ?? $0.created) > ($1.lastUsed ?? $1.created) }
    }

    func decide(_ c: LoginCandidate, window: BrowserProfile? = nil) -> CandidateDecision {
        guard !c.password.isEmpty else { return .ignore }
        let existing = logins.filter { $0.site == c.site && (window == nil || $0.offered(in: window!)) }
        if let same = existing.first(where: { $0.username == c.username }) {
            return same.password == c.password ? .alreadySaved(existing: same) : .offerUpdate(existing: same)
        }
        // Username-less submit whose password matches a saved login: already known.
        if c.username.isEmpty, let same = existing.first(where: { $0.password == c.password }) {
            return .alreadySaved(existing: same)
        }
        if neverSave.contains(c.site) { return .ignore }
        return .offerSave
    }

    /// Adds or replaces (same site + username) a login. Returns the stored login.
    @discardableResult
    mutating func upsert(site: String, username: String, password: String, now: Date = Date(), profile: String? = nil) -> SavedLogin {
        let window = profile ?? BrowserProfile.personal.rawValue
        if let i = logins.firstIndex(where: {
            $0.site == site && $0.username == username && $0.offered(in: BrowserProfile(rawValue: window) ?? .personal)
        }) {
            logins[i].password = password
            logins[i].lastUsed = now
            logins[i].profile = profile
            return logins[i]
        }
        let login = SavedLogin(site: site, username: username, password: password, created: now, lastUsed: now, profile: profile)
        logins.append(login)
        neverSave.removeAll { $0 == site }
        return login
    }
}

// MARK: - CSV import (Apple Passwords, Chrome, Firefox, Edge, Bitwarden-style exports)

struct LoginImportResult: Equatable {
    var added = 0
    var updated = 0
    var unchanged = 0
    var skipped = 0
}

enum LoginCSV {
    /// RFC 4180 parser: quoted fields, doubled quotes, commas/newlines inside quotes, CRLF.
    static func parse(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var it = Array(text.unicodeScalars)[...]
        if it.first == "\u{FEFF}" { it = it.dropFirst() }
        var i = it.startIndex
        while i < it.endIndex {
            let ch = it[i]
            if inQuotes {
                if ch == "\"" {
                    let next = it.index(after: i)
                    if next < it.endIndex && it[next] == "\"" { field.unicodeScalars.append("\""); i = next }
                    else { inQuotes = false }
                } else {
                    field.unicodeScalars.append(ch)
                }
            } else {
                switch ch {
                case "\"": inQuotes = true
                case ",": row.append(field); field = ""
                case "\r": break
                case "\n": row.append(field); rows.append(row); row = []; field = ""
                default: field.unicodeScalars.append(ch)
                }
            }
            i = it.index(after: i)
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows.filter { !($0.count == 1 && $0[0].isEmpty) }
    }

    struct Entry: Equatable { var site: String; var username: String; var password: String }

    /// Finds URL / username / password columns by header name and returns usable entries.
    /// Rows without a password, or for sites that can't hold logins (plain HTTP, apps), are skipped.
    static func entries(fromCSV text: String) throws -> (entries: [Entry], skipped: Int) {
        let rows = parse(text)
        guard let header = rows.first?.map({ $0.trimmingCharacters(in: .whitespaces).lowercased() }) else {
            throw ImportError.empty
        }
        func col(_ names: [String]) -> Int? { header.firstIndex { names.contains($0) } }
        guard let urlCol = col(["url", "login_uri", "website", "web site", "origin"]),
              let passCol = col(["password", "login_password"]) else { throw ImportError.unrecognizedHeader }
        let userCol = col(["username", "login_username", "user name", "login", "email", "user"])

        var out: [Entry] = []
        var skipped = 0
        for r in rows.dropFirst() {
            func val(_ c: Int?) -> String { c.flatMap { $0 < r.count ? r[$0] : nil } ?? "" }
            let rawURL = val(urlCol).trimmingCharacters(in: .whitespaces)
            let password = val(passCol)
            let url = URL(string: rawURL.contains("://") ? rawURL : "https://\(rawURL)")
            guard !password.isEmpty, let site = LoginSite.key(for: url) else { skipped += 1; continue }
            out.append(Entry(site: site, username: val(userCol).trimmingCharacters(in: .whitespaces), password: password))
        }
        return (out, skipped)
    }

    enum ImportError: LocalizedError {
        case empty, unrecognizedHeader
        var errorDescription: String? {
            switch self {
            case .empty: return "The file is empty."
            case .unrecognizedHeader: return "This doesn’t look like a passwords export: it needs “url” and “password” columns."
            }
        }
    }
}

extension VaultContents {
    mutating func importEntries(_ entries: [LoginCSV.Entry], skipped: Int, now: Date = Date(), profile: String? = nil) -> LoginImportResult {
        var result = LoginImportResult(skipped: skipped)
        let window = BrowserProfile(rawValue: profile ?? BrowserProfile.personal.rawValue) ?? .personal
        for e in entries {
            if let i = logins.firstIndex(where: {
                $0.site == e.site && $0.username == e.username && $0.offered(in: window)
            }) {
                if logins[i].password == e.password { result.unchanged += 1 }
                else { logins[i].password = e.password; result.updated += 1 }
            } else {
                logins.append(SavedLogin(site: e.site, username: e.username, password: e.password, created: now, profile: profile))
                result.added += 1
            }
        }
        return result
    }
}
