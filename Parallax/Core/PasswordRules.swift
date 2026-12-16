import Foundation

/// The rules of the built-in password manager: whose logins a page sees, when to offer saving,
/// and the generated passwords. No AppKit, WebKit or keychain here, so all of it is unit-tested.

// MARK: - Origins

/// Where a login belongs: scheme, host and port, as a browser compares pages. Only `http` and
/// `https`. The default port is left out, so `https://example.com:443` is `https://example.com`.
struct LoginOrigin: Hashable, CustomStringConvertible {
    let scheme: String
    /// Lowercased. An IPv6 address is kept without brackets.
    let host: String
    /// Nil for the scheme's default port.
    let port: Int?

    init?(scheme: String, host: String, port: Int?) {
        let scheme = scheme.lowercased()
        var host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        while host.hasSuffix(".") { host.removeLast() }
        guard scheme == "http" || scheme == "https", !host.isEmpty, !host.contains("/"), !host.contains(" ") else { return nil }
        self.scheme = scheme
        self.host = host
        let standard = scheme == "https" ? 443 : 80
        self.port = (port == nil || port == 0 || port == standard) ? nil : port
    }

    /// The origin of a page address. Nil for anything that isn't an http(s) page.
    init?(url: URL?) {
        guard let url, let scheme = url.scheme, let host = url.host(percentEncoded: false) else { return nil }
        self.init(scheme: scheme, host: host, port: url.port)
    }

    /// Parses a stored origin (`https://example.com:8443`), or a full address.
    init?(_ string: String) {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else { return nil }
        self.init(url: url)
    }

    var description: String {
        let shownHost = host.contains(":") ? "[\(host)]" : host
        return "\(scheme)://\(shownHost)" + (port.map { ":\($0)" } ?? "")
    }

    /// This machine: plain HTTP to it never crosses the network.
    var isLocal: Bool {
        host == "localhost" || host.hasSuffix(".localhost") || host == "127.0.0.1" || host == "::1"
    }

    /// HTTPS, or HTTP to this machine.
    var isSecure: Bool { scheme == "https" || isLocal }

    /// The registrable domain (`accounts.example.co.uk` → `example.co.uk`).
    var site: String { RegistrableDomain.site(of: host) }

    /// The host as shown to people: without a leading `www.`, with the port if there is one.
    var displayHost: String {
        var shown = host.hasPrefix("www.") && host.count > 4 ? String(host.dropFirst(4)) : host
        if shown.contains(":") { shown = "[\(shown)]" }
        return shown + (port.map { ":\($0)" } ?? "")
    }
}

// MARK: - Saved logins

/// One saved login. The password is not part of it: it stays in the keychain and is read only to
/// fill, reveal, copy, compare or export.
struct SavedLogin: Identifiable, Equatable, Codable {
    var id: UUID
    /// `LoginOrigin.description`, e.g. `https://example.com`.
    var origin: String
    var username: String
    var created: Date
    var lastUsed: Date?
    var timesUsed: Int

    init(id: UUID = UUID(), origin: String, username: String, created: Date = Date(),
         lastUsed: Date? = nil, timesUsed: Int = 0) {
        self.id = id
        self.origin = origin
        self.username = username
        self.created = created
        self.lastUsed = lastUsed
        self.timesUsed = timesUsed
    }

    var loginOrigin: LoginOrigin? { LoginOrigin(origin) }
    var displayHost: String { loginOrigin?.displayHost ?? origin }
}

/// How a saved login relates to the page asking for it.
enum LoginMatch: Equatable {
    /// Saved on this very origin.
    case exact
    /// Saved on another host of the same site (`login.example.com` for `www.example.com`). Shown
    /// with the saved host, so the person sees where it came from.
    case sameSite
}

struct LoginSuggestion: Equatable, Identifiable {
    var login: SavedLogin
    var match: LoginMatch
    var id: UUID { login.id }
}

/// What kind of window the page is in. Private windows never offer to save; Tor windows never
/// save or fill, since filling a login there would tie the Tor identity to the person.
enum PasswordWindowKind: Equatable {
    case normal, `private`, tor

    var mayOfferToSave: Bool { self == .normal }
    var mayFill: Bool { self != .tor }
    /// The list under a focused login field. A private window fills only on an explicit choice
    /// from the field's right-click menu or Edit ▸ Fill Password (⌥⌘P).
    var showsSuggestionsOnFocus: Bool { self == .normal }
    /// A generated password is saved when the form is sent, so only where saving is allowed.
    var mayGenerate: Bool { self == .normal }
}

enum PasswordRules {
    /// The logins a page may be offered, exact origin first, then the same site.
    ///
    /// - A login saved on HTTPS is never offered to an HTTP page.
    /// - An HTTP page (other than this machine) sees only logins saved on that same origin.
    /// - Same-site logins need the same port and scheme, or HTTP saved and HTTPS now.
    /// - IP addresses and single-label hosts match only themselves.
    static func suggestions(for page: LoginOrigin, among logins: [SavedLogin]) -> [LoginSuggestion] {
        var exact: [SavedLogin] = []
        var sameSite: [SavedLogin] = []
        for login in logins {
            guard let saved = login.loginOrigin else { continue }
            if saved.scheme == "https" && page.scheme == "http" { continue }
            if saved == page { exact.append(login); continue }
            guard page.scheme == "https" || page.isLocal else { continue }
            guard saved.port == page.port,
                  saved.scheme == page.scheme || (saved.scheme == "http" && page.scheme == "https"),
                  !RegistrableDomain.isIPAddress(saved.host), !RegistrableDomain.isIPAddress(page.host),
                  page.site.contains("."), saved.site == page.site else { continue }
            sameSite.append(login)
        }
        let order: (SavedLogin, SavedLogin) -> Bool = { a, b in
            let ua = a.lastUsed ?? a.created, ub = b.lastUsed ?? b.created
            if ua != ub { return ua > ub }
            return a.username.localizedCaseInsensitiveCompare(b.username) == .orderedAscending
        }
        return exact.sorted(by: order).map { LoginSuggestion(login: $0, match: .exact) }
            + sameSite.sorted(by: order).map { LoginSuggestion(login: $0, match: .sameSite) }
    }

    /// Whether a login may be filled into a page at all (the suggestions above, as one check).
    static func mayFill(_ login: SavedLogin, into page: LoginOrigin) -> Bool {
        suggestions(for: page, among: [login]).isEmpty == false
    }
}

// MARK: - Offering to save

/// What the person sent in a sign-in, sign-up or change-password form.
struct PasswordCandidate: Equatable {
    enum Kind: String, Equatable { case login, signup, change }

    var origin: LoginOrigin
    var username: String
    /// The password to keep: the new one on a sign-up or change-password form.
    var password: String
    /// The current password on a change-password form.
    var previousPassword: String?
    var kind: Kind
}

enum PasswordSaveDecision: Equatable {
    case none
    case save
    /// The username is saved here with another password.
    case update(SavedLogin)
}

extension PasswordRules {
    /// Whether to offer saving `candidate`, given the logins already saved.
    /// `passwordOf` reads a saved login's password; it is called only for logins on the same origin.
    static func decide(_ candidate: PasswordCandidate, existing: [SavedLogin], passwordOf: (SavedLogin) -> String?,
                       neverSave: [String], offerToSave: Bool, window: PasswordWindowKind) -> PasswordSaveDecision {
        guard window.mayOfferToSave, offerToSave, !candidate.password.isEmpty,
              !neverSave.contains(candidate.origin.description) else { return .none }
        let here = existing.filter { $0.origin == candidate.origin.description }
        if !candidate.username.isEmpty {
            if let same = here.first(where: { $0.username == candidate.username }) {
                return passwordOf(same) == candidate.password ? .none : .update(same)
            }
            return .save
        }
        // No username on the form (a password-only step or a change-password page).
        if here.contains(where: { passwordOf($0) == candidate.password }) { return .none }
        if candidate.kind == .change {
            if let previous = candidate.previousPassword, !previous.isEmpty {
                let owners = here.filter { passwordOf($0) == previous }
                if owners.count == 1 { return .update(owners[0]) }
            }
            if here.count == 1 { return .update(here[0]) }
        }
        return .save
    }
}

// MARK: - Generated passwords

/// Strong passwords for new-password fields: 20 characters from lower and upper case letters,
/// digits and symbols, at least one of each, from the system's secure random source. Letters and
/// digits that are easy to mix up (l, I, O, 0, 1) are left out.
enum PasswordGenerator {
    static let lower = Array("abcdefghijkmnopqrstuvwxyz")
    static let upper = Array("ABCDEFGHJKLMNPQRSTUVWXYZ")
    static let digits = Array("23456789")
    static let symbols = Array("-_.!@#$%*+=?")
    static let defaultLength = 20

    /// The length to make for a field's `minlength` and `maxlength` (0 or less means none).
    static func length(minLength: Int? = nil, maxLength: Int? = nil) -> Int {
        var length = defaultLength
        if let low = minLength, low > length { length = Swift.min(low, 128) }
        if let high = maxLength, high > 0, high < length { length = high }
        return length
    }

    static func generate(minLength: Int? = nil, maxLength: Int? = nil) -> String {
        var rng = SystemRandomNumberGenerator()
        return generate(length: length(minLength: minLength, maxLength: maxLength), using: &rng)
    }

    static func generate<R: RandomNumberGenerator>(length: Int, using rng: inout R) -> String {
        guard length > 0 else { return "" }
        let sets = [lower, upper, digits, symbols]
        let all = sets.flatMap { $0 }
        var chars: [Character] = []
        for set in sets.prefix(length) { chars.append(set.randomElement(using: &rng)!) }
        while chars.count < length { chars.append(all.randomElement(using: &rng)!) }
        chars.shuffle(using: &rng)
        return String(chars)
    }
}
