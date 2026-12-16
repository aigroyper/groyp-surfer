import Foundation
import Security

/// One profile's saved logins in an encrypted file (`SafeStorage`), like Chrome's "Login Data"
/// under "Chrome Safe Storage". The whole file is encrypted, so sites and usernames are hidden
/// too. It is opened on first use and kept in memory; every change rewrites it atomically.
///
/// The first time it opens, logins of the old per-login keychain items (`LegacyPasswordKeychain`)
/// are moved in: read (macOS may ask once per item), written, read back from disk and compared,
/// and only then are the old items deleted. An item that can't be read stays for the next launch.
final class EncryptedPasswordBackend: PasswordBackend {
    let profile: BrowserProfile
    private let storage: SafeStorage
    private let legacy: LegacyPasswordSource?

    struct Entry: Codable, Equatable {
        var login: SavedLogin
        var password: String
    }

    struct Contents: Codable {
        var version = 1
        var profile: String
        var logins: [Entry]
    }

    /// The file's logins once opened. Nil until then, and while the key is locked.
    private var entries: [Entry]?
    private var notice: String?

    init(profile: BrowserProfile, storage: SafeStorage = .shared,
         legacy: LegacyPasswordSource? = LegacyPasswordKeychain()) {
        self.profile = profile
        self.storage = storage
        self.legacy = legacy
    }

    var fileURL: URL { storage.passwordsFile(for: profile) }
    private var purpose: String { "passwords:\(profile.rawValue)" }

    // MARK: PasswordBackend

    func list() throws -> [SavedLogin] { try load().map(\.login) }

    func password(for id: UUID) throws -> String? {
        try load().first { $0.login.id == id }?.password
    }

    func add(_ login: SavedLogin, password: String) throws {
        var next = try load()
        if let i = next.firstIndex(where: { $0.login.id == login.id }) {
            next[i] = Entry(login: login, password: password)
        } else {
            next.append(Entry(login: login, password: password))
        }
        try save(next)
    }

    func update(_ login: SavedLogin, password: String?) throws {
        var next = try load()
        guard let i = next.firstIndex(where: { $0.login.id == login.id }) else { throw PasswordStoreError.notFound }
        next[i] = Entry(login: login, password: password ?? next[i].password)
        try save(next)
    }

    func delete(_ id: UUID) throws {
        var next = try load()
        next.removeAll { $0.login.id == id }
        try save(next)
    }

    func eraseAll() throws {
        entries = []
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
        // A deleted profile's passwords go, old keychain items included. Deleting needs no read.
        if let legacy, let old = try? legacy.logins(of: profile) {
            for login in old { try? legacy.delete(profile: profile, id: login.id) }
        }
    }

    func takeNotice() -> String? {
        defer { notice = nil }
        return notice
    }

    func retryUnlock() { storage.retry() }

    func startOver() throws -> [URL] {
        let moved = try storage.startOver()
        entries = nil
        if !moved.isEmpty {
            notice = "Saved passwords were set aside (kept as \(moved.map(\.lastPathComponent).joined(separator: ", "))). New passwords use a new key."
        }
        return moved
    }

    // MARK: File

    /// The logins, opening the file on first use. Throws `SafeStorageError` while the key is locked.
    private func load() throws -> [Entry] {
        if let entries { return entries }
        var loaded: [Entry] = []
        switch try storage.read(fileURL, purpose: purpose) {
        case .missing:
            break
        case .data(let data):
            if let contents = try? JSONDecoder().decode(Contents.self, from: data), contents.profile == profile.rawValue {
                loaded = contents.logins
            } else {
                let aside = try storage.moveAside(fileURL)
                notice = Self.movedAsideMessage(aside)
            }
        case .movedAside(let aside):
            notice = Self.movedAsideMessage(aside)
        }
        entries = loaded
        migrateLegacyItems()
        return entries ?? loaded
    }

    static func movedAsideMessage(_ url: URL) -> String {
        "Saved passwords couldn’t be opened with their key, so the file was set aside as “\(url.lastPathComponent)” (not deleted). New passwords are saved in a new file."
    }

    private func encode(_ logins: [Entry]) throws -> Data {
        try JSONEncoder().encode(Contents(profile: profile.rawValue, logins: logins))
    }

    /// Writes the logins, and keeps them in memory only when the write worked.
    private func save(_ next: [Entry]) throws {
        try storage.write(try encode(next), to: fileURL, purpose: purpose)
        entries = next
    }

    /// The file as it is on disk now, decrypted. Nil when it doesn't read back.
    private func readBack() -> [Entry]? {
        guard case .data(let data)? = try? storage.read(fileURL, purpose: purpose),
              let contents = try? JSONDecoder().decode(Contents.self, from: data) else { return nil }
        return contents.logins
    }

    // MARK: Migration

    private func migrateLegacyItems() {
        guard let legacy, var current = entries else { return }
        guard storage.firstAttempt("passwords:\(profile.rawValue)"), let old = try? legacy.logins(of: profile), !old.isEmpty else { return }
        var moved: [UUID] = []
        for login in old {
            // Reading the password may ask the person; a denied or failed read leaves the item.
            guard let password = try? legacy.password(profile: profile, id: login.id) else { continue }
            if let existing = current.first(where: { $0.login.id == login.id }) {
                // Moved before, but the old item wasn't deleted. Delete it only if it says the same.
                if existing.password == password { moved.append(login.id) }
                continue
            }
            current.append(Entry(login: login, password: password))
            moved.append(login.id)
        }
        guard !moved.isEmpty else { return }
        if current != entries {
            guard (try? save(current)) != nil else { return }
        }
        // Delete the old items only after the file on disk reads back with every moved login.
        guard let back = readBack() else { return }
        let verified = moved.filter { id in
            back.first { $0.login.id == id }?.password == current.first { $0.login.id == id }?.password
        }
        for id in verified { try? legacy.delete(profile: profile, id: id) }
    }
}

/// The old storage, for moving logins out of it: one keychain item per login.
protocol LegacyPasswordSource: AnyObject {
    /// The profile's old logins, from the items' attributes only (never asks the person).
    func logins(of profile: BrowserProfile) throws -> [SavedLogin]
    /// One old login's password. May ask the person. Throws when it can't be read.
    func password(profile: BrowserProfile, id: UUID) throws -> String?
    func delete(profile: BrowserProfile, id: UUID) throws
}

/// The per-login keychain items of earlier builds.
///
/// - Service: `LegacyPasswordKeychain.service`. Account: `<profile id>/<login id>`.
/// - Generic attribute: the login's details as JSON. Data: the password.
final class LegacyPasswordKeychain: LegacyPasswordSource {
    static let service = "Groyp Surfer Saved Passwords"

    private struct Details: Codable {
        var profile: String
        var login: SavedLogin
    }

    private func account(_ profile: BrowserProfile, _ id: UUID) -> String { "\(profile.rawValue)/\(id.uuidString)" }

    private func base(_ profile: BrowserProfile? = nil, _ id: UUID? = nil) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
        ]
        if let profile, let id { query[kSecAttrAccount as String] = account(profile, id) }
        return query
    }

    func logins(of profile: BrowserProfile) throws -> [SavedLogin] {
        var query = base()
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw SafeStorageError.keychain(status) }
        let items = result as? [[String: Any]] ?? []
        let prefix = "\(profile.rawValue)/"
        return items.compactMap { item in
            guard let account = item[kSecAttrAccount as String] as? String, account.hasPrefix(prefix),
                  let data = item[kSecAttrGeneric as String] as? Data,
                  let details = try? JSONDecoder().decode(Details.self, from: data),
                  details.profile == profile.rawValue,
                  account == self.account(profile, details.login.id) else { return nil }
            return details.login
        }
        .sorted { $0.created < $1.created }
    }

    func password(profile: BrowserProfile, id: UUID) throws -> String? {
        var query = base(profile, id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data,
              let password = String(data: data, encoding: .utf8) else { throw SafeStorageError.keychain(status) }
        return password
    }

    func delete(profile: BrowserProfile, id: UUID) throws {
        let status = SecItemDelete(base(profile, id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SafeStorageError.keychain(status) }
    }
}
