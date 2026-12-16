import Foundation

/// Where saved logins live. The app uses an encrypted file (`EncryptedPasswordBackend`); tests use memory.
protocol PasswordBackend: AnyObject {
    /// Every login of the backend's profile, without passwords.
    func list() throws -> [SavedLogin]
    func password(for id: UUID) throws -> String?
    func add(_ login: SavedLogin, password: String) throws
    /// Saves the login's details, and the password unless it is nil.
    func update(_ login: SavedLogin, password: String?) throws
    func delete(_ id: UUID) throws
    /// Deletes everything of the profile (the profile is being deleted). Needs no key.
    func eraseAll() throws
    /// Something the person should hear once, such as a damaged file moved aside.
    func takeNotice() -> String?
    /// Asks for the key again after a denied keychain prompt.
    func retryUnlock()
    /// When the key is gone: moves the encrypted files aside (kept) so new passwords can be saved.
    func startOver() throws -> [URL]
}

extension PasswordBackend {
    func takeNotice() -> String? { nil }
    func retryUnlock() {}
    func startOver() throws -> [URL] { [] }
}

struct PasswordStoreError: Error, Equatable {
    let message: String
    static let notFound = PasswordStoreError(message: "That login is no longer saved.")
}

/// Saved logins kept in memory. Tests use it, so they never touch the person's keychain or files.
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
        guard let old = items[login.id] else { throw PasswordStoreError.notFound }
        items[login.id] = (login, password ?? old.password)
    }

    func delete(_ id: UUID) throws {
        items[id] = nil
        order.removeAll { $0 == id }
    }

    func eraseAll() throws {
        items = [:]
        order = []
    }
}

/// One profile's saved logins. Shared by every window of the profile; private windows use the
/// logins of the profile they were opened from (to fill only), Tor windows none at all.
///
/// The backend is opened when the store is first asked for, which is when the person uses
/// passwords (a login field, a save prompt, Settings), so a keychain prompt never comes at launch.
@MainActor
final class PasswordStore: ObservableObject {
    let profile: BrowserProfile
    private let backend: PasswordBackend
    /// Every login, without passwords.
    @Published private(set) var logins: [SavedLogin] = []
    /// The last failure, for Settings.
    @Published private(set) var lastError: String?
    /// Set while the saved passwords can't be opened (the key's keychain prompt was denied, or the
    /// key is missing). The file is untouched; browsing goes on without saved passwords.
    @Published private(set) var lock: SafeStorageError?
    /// A message for the window to show once (locked, or a damaged file moved aside).
    private var pendingNotice: String?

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
        isRunningTests ? InMemoryPasswordBackend() : EncryptedPasswordBackend(profile: profile)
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

    /// Deletes every login of a profile that is being deleted: its encrypted file, without
    /// opening it, so deleting a profile never asks for the key.
    static func eraseProfile(_ profile: BrowserProfile) {
        guard !profile.isPrivate else { return }
        let backend = shared[profile]?.backend ?? makeBackend(profile)
        try? backend.eraseAll()
        shared[profile] = nil
    }

    // MARK: Locked

    /// Asks the keychain for the key again, then reopens every profile's passwords.
    static func retryLocked() {
        for store in shared.values {
            store.backend.retryUnlock()
            store.reload()
        }
    }

    /// The key is gone for good: moves the encrypted files aside (kept on disk) and starts empty.
    /// Returns the files' new names.
    @discardableResult
    func startOver() -> [URL] {
        do {
            let moved = try backend.startOver()
            for store in Self.shared.values where store !== self { store.reload() }
            reload()
            return moved
        } catch {
            lastError = (error as? SafeStorageError)?.message ?? error.localizedDescription
            return []
        }
    }

    /// The one-time message about this store, if any (taken once).
    func takeNotice() -> String? {
        defer { pendingNotice = nil }
        return pendingNotice
    }

    // MARK: Reading

    func reload() {
        do {
            logins = try backend.list()
            if lock != nil { lastError = nil }
            lock = nil
        } catch {
            note(error)
        }
        if let notice = backend.takeNotice() {
            pendingNotice = notice
            lastError = notice
        }
    }

    /// Reads a login's password (from the decrypted file in memory).
    func password(for login: SavedLogin) -> String? {
        do { return try backend.password(for: login.id) } catch {
            note(error)
            return nil
        }
    }

    /// Records a failure. A locked key also locks the list, once with a notice.
    private func note(_ error: Error) {
        switch error {
        case let error as SafeStorageError:
            lastError = error.message
            if error.isLock {
                if lock == nil { pendingNotice = error.message }
                lock = error
                logins = []
            }
        case let error as PasswordStoreError:
            lastError = error.message
        default:
            lastError = error.localizedDescription
        }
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
        } catch {
            note(error)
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
