import Foundation
import Security

/// Where saved logins live. The app uses the keychain; tests use memory.
protocol PasswordBackend: AnyObject {
    /// Every login of the backend's profile, without passwords.
    func list() throws -> [SavedLogin]
    func password(for id: UUID) throws -> String?
    func add(_ login: SavedLogin, password: String) throws
    /// Saves the login's details, and the password unless it is nil.
    func update(_ login: SavedLogin, password: String?) throws
    func delete(_ id: UUID) throws
}

struct PasswordStoreError: Error, Equatable {
    let status: OSStatus
    var message: String {
        let text = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
        return "The keychain refused: \(text)"
    }
}

/// Saved logins kept in memory. Tests use it, so they never touch the person's keychain.
final class InMemoryPasswordBackend: PasswordBackend {
    private var items: [UUID: (login: SavedLogin, password: String)] = [:]
    private var order: [UUID] = []

    init() {}

    func list() throws -> [SavedLogin] { order.compactMap { items[$0]?.login } }
    func password(for id: UUID) throws -> String? { items[id]?.password }

    func add(_ login: SavedLogin, password: String) throws {
        if items[login.id] == nil { order.append(login.id) }
        items[login.id] = (login, password)
    }

    func update(_ login: SavedLogin, password: String?) throws {
        guard let old = items[login.id] else { throw PasswordStoreError(status: errSecItemNotFound) }
        items[login.id] = (login, password ?? old.password)
    }

    func delete(_ id: UUID) throws {
        items[id] = nil
        order.removeAll { $0 == id }
    }
}

/// The login keychain: one generic-password item per saved login.
///
/// - Service: `PasswordKeychain.service`, the one name to change if the app is renamed.
/// - Account: `<profile id>/<login id>`, so each browser profile keeps its own logins.
/// - Label: `<service>: <host>`, what Keychain Access lists.
/// - Generic attribute: the login's details as JSON (origin, username, dates, times used).
/// - Data: the password, read only when it is filled, revealed, copied, compared or exported.
///
/// Listing reads attributes only, so it never asks for keychain access. After an ad-hoc signed
/// rebuild macOS may ask once per login whether the new build may read its password; builds signed
/// with a certificate (Config/Signing.local.xcconfig, see the README) keep access.
final class KeychainPasswordBackend: PasswordBackend {
    let profile: BrowserProfile

    init(profile: BrowserProfile) { self.profile = profile }

    private struct Details: Codable {
        var profile: String
        var login: SavedLogin
    }

    private func account(_ id: UUID) -> String { "\(profile.rawValue)/\(id.uuidString)" }

    private func base(_ id: UUID? = nil) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: PasswordKeychain.service,
        ]
        if let id { query[kSecAttrAccount as String] = account(id) }
        return query
    }

    private func attributes(for login: SavedLogin) throws -> [String: Any] {
        let details = try JSONEncoder().encode(Details(profile: profile.rawValue, login: login))
        return [
            kSecAttrGeneric as String: details,
            kSecAttrLabel as String: "\(PasswordKeychain.service): \(login.displayHost)",
            kSecAttrDescription as String: PasswordKeychain.itemKind,
        ]
    }

    func list() throws -> [SavedLogin] {
        var query = base()
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw PasswordStoreError(status: status) }
        let items = result as? [[String: Any]] ?? []
        let prefix = "\(profile.rawValue)/"
        return items.compactMap { item in
            guard let account = item[kSecAttrAccount as String] as? String, account.hasPrefix(prefix),
                  let data = item[kSecAttrGeneric as String] as? Data,
                  let details = try? JSONDecoder().decode(Details.self, from: data),
                  details.profile == profile.rawValue,
                  account == self.account(details.login.id) else { return nil }
            return details.login
        }
        .sorted { $0.created < $1.created }
    }

    func password(for id: UUID) throws -> String? {
        var query = base(id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw PasswordStoreError(status: status) }
        return String(data: data, encoding: .utf8)
    }

    func add(_ login: SavedLogin, password: String) throws {
        var item = base(login.id)
        for (key, value) in try attributes(for: login) { item[key] = value }
        item[kSecValueData as String] = Data(password.utf8)
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw PasswordStoreError(status: status) }
    }

    func update(_ login: SavedLogin, password: String?) throws {
        var changes = try attributes(for: login)
        if let password { changes[kSecValueData as String] = Data(password.utf8) }
        let status = SecItemUpdate(base(login.id) as CFDictionary, changes as CFDictionary)
        guard status == errSecSuccess else { throw PasswordStoreError(status: status) }
    }

    func delete(_ id: UUID) throws {
        let status = SecItemDelete(base(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw PasswordStoreError(status: status) }
    }
}

/// Names the keychain items carry. One place, so a rename of the app changes them together.
enum PasswordKeychain {
    static let service = "Groyp Surfer Saved Passwords"
    static let itemKind = "Web form password"
}

/// One profile's saved logins. Shared by every window of the profile; private windows use the
/// logins of the profile they were opened from (to fill only), Tor windows none at all.
@MainActor
final class PasswordStore: ObservableObject {
    let profile: BrowserProfile
    private let backend: PasswordBackend
    /// Every login, without passwords.
    @Published private(set) var logins: [SavedLogin] = []
    /// The last keychain failure, for Settings.
    @Published private(set) var lastError: String?

    init(profile: BrowserProfile, backend: PasswordBackend) {
        self.profile = profile
        self.backend = backend
        reload()
    }

    // MARK: Shared stores

    /// Under XCTest the app's logins live in memory, so no test reads or writes the real keychain.
    static var isRunningTests: Bool { NSClassFromString("XCTestCase") != nil }

    /// Makes the backend for a profile's store. Tests and automation may replace it.
    static var makeBackend: (BrowserProfile) -> PasswordBackend = { profile in
        isRunningTests ? InMemoryPasswordBackend() : KeychainPasswordBackend(profile: profile)
    }

    private static var shared: [BrowserProfile: PasswordStore] = [:]

    /// The store of a profile. Nil for private and Tor windows' own profiles: they have none.
    static func forProfile(_ profile: BrowserProfile) -> PasswordStore? {
        guard !profile.isPrivate else { return nil }
        if let store = shared[profile] { return store }
        let store = PasswordStore(profile: profile, backend: makeBackend(profile))
        shared[profile] = store
        return store
    }

    /// Forgets the shared stores (tests).
    static func resetShared() { shared = [:] }

    /// Deletes every login of a profile that is being deleted.
    static func eraseProfile(_ profile: BrowserProfile) {
        guard let store = forProfile(profile) else { return }
        for login in store.logins { store.delete(login) }
        shared[profile] = nil
    }

    // MARK: Reading

    func reload() {
        do {
            logins = try backend.list()
        } catch let error as PasswordStoreError {
            lastError = error.message
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Reads a login's password from the keychain.
    func password(for login: SavedLogin) -> String? {
        do { return try backend.password(for: login.id) } catch let error as PasswordStoreError {
            lastError = error.message
            return nil
        } catch { return nil }
    }

    func suggestions(for page: LoginOrigin) -> [LoginSuggestion] {
        PasswordRules.suggestions(for: page, among: logins)
    }

    // MARK: Writing

    @discardableResult
    func add(origin: LoginOrigin, username: String, password: String) -> SavedLogin? {
        let login = SavedLogin(origin: origin.description, username: username)
        guard perform({ try backend.add(login, password: password) }) else { return nil }
        logins.append(login)
        return login
    }

    @discardableResult
    func update(_ login: SavedLogin, username: String? = nil, password: String?) -> Bool {
        var changed = login
        if let username { changed.username = username }
        guard perform({ try backend.update(changed, password: password) }) else { return false }
        if let i = logins.firstIndex(where: { $0.id == login.id }) { logins[i] = changed }
        return true
    }

    func delete(_ login: SavedLogin) {
        guard perform({ try backend.delete(login.id) }) else { return }
        logins.removeAll { $0.id == login.id }
    }

    /// A login was filled into a page.
    func noteUsed(_ login: SavedLogin) {
        guard var current = logins.first(where: { $0.id == login.id }) else { return }
        current.lastUsed = Date()
        current.timesUsed += 1
        update(current, password: nil)
    }

    private func perform(_ body: () throws -> Void) -> Bool {
        do {
            try body()
            lastError = nil
            return true
        } catch let error as PasswordStoreError {
            lastError = error.message
        } catch {
            lastError = error.localizedDescription
        }
        return false
    }

    // MARK: Import and export

    struct ImportSummary: Equatable {
        var added = 0
        var updated = 0
        var unchanged = 0
        /// Rows without a web address that can be saved (app links, bad addresses).
        var skipped = 0

        var message: String {
            var parts: [String] = []
            parts.append("\(added) added")
            if updated > 0 { parts.append("\(updated) updated") }
            if unchanged > 0 { parts.append("\(unchanged) already saved") }
            if skipped > 0 { parts.append("\(skipped) skipped") }
            return "Imported passwords: " + parts.joined(separator: ", ") + "."
        }
    }

    /// Adds the rows of a passwords file. A login already saved for the same site and username
    /// takes the file's password.
    func importRows(_ rows: [PasswordCSV.Row]) -> ImportSummary {
        var summary = ImportSummary()
        for row in rows {
            guard let origin = PasswordCSV.origin(of: row.url) else { summary.skipped += 1; continue }
            if let existing = logins.first(where: { $0.origin == origin.description && $0.username == row.username }) {
                if password(for: existing) == row.password {
                    summary.unchanged += 1
                } else if update(existing, password: row.password) {
                    summary.updated += 1
                } else {
                    summary.skipped += 1
                }
            } else if add(origin: origin, username: row.username, password: row.password) != nil {
                summary.added += 1
            } else {
                summary.skipped += 1
            }
        }
        return summary
    }

    /// Every login with its password, for a CSV export.
    func exportRows() -> [PasswordCSV.Row] {
        logins.sorted { $0.displayHost < $1.displayHost }.map { login in
            PasswordCSV.Row(name: login.displayHost, url: login.origin, username: login.username,
                            password: password(for: login) ?? "", note: "")
        }
    }
}
