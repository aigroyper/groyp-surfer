import Foundation
import Security

/// Where the local model server's bearer key is kept.
protocol AssistantSecretStore: AnyObject {
    func read() -> String?
    func write(_ value: String)
}

/// App-wide secrets in an encrypted file (`SafeStorage.secretsFile`), under the same keychain key
/// as saved passwords, so the app has one keychain item. Opened the first time the key is needed
/// (the person saved one and the assistant or its settings use it), not at launch.
///
/// The first time, a key saved by earlier builds in the "Parallax Assistant" keychain item is moved
/// in: read (macOS may ask once), written, read back, then the old item is deleted. If it can't be
/// read, it stays for the next launch.
final class EncryptedAssistantSecrets: AssistantSecretStore {
    static let localModelKey = "local-model-key"
    /// One object for the app, so every profile's settings see the same value.
    static let shared = EncryptedAssistantSecrets()

    private let storage: SafeStorage
    private let legacy: LegacyAssistantSecretSource?
    private let lock = NSLock()
    /// The file's values once opened. Nil until then, and while the key is locked.
    private var values: [String: String]?
    private let purpose = "secrets"

    init(storage: SafeStorage = .shared, legacy: LegacyAssistantSecretSource? = LegacyAssistantKeychain()) {
        self.storage = storage
        self.legacy = legacy
    }

    func read() -> String? {
        lock.lock(); defer { lock.unlock() }
        return (try? load())?[Self.localModelKey]
    }

    func write(_ value: String) {
        lock.lock(); defer { lock.unlock() }
        // Locked or unreadable: leave the file as it is.
        guard var next = try? load() else { return }
        next[Self.localModelKey] = value.isEmpty ? nil : value
        guard next != values else { return }
        try? save(next)
    }

    private func load() throws -> [String: String] {
        if let values { return values }
        var loaded: [String: String] = [:]
        switch try storage.read(storage.secretsFile, purpose: purpose) {
        case .missing, .movedAside:
            break
        case .data(let data):
            if let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
                loaded = decoded
            } else {
                try storage.moveAside(storage.secretsFile)
            }
        }
        values = loaded
        migrateLegacyItem()
        return values ?? loaded
    }

    private func save(_ next: [String: String]) throws {
        try storage.write(try JSONEncoder().encode(next), to: storage.secretsFile, purpose: purpose)
        values = next
    }

    private func migrateLegacyItem() {
        guard let legacy, var current = values, storage.firstAttempt(purpose), legacy.exists(),
              let old = legacy.read() else { return }
        if let saved = current[Self.localModelKey] {
            // Moved before, but the old item wasn't deleted. Delete it only if it says the same.
            if saved == old { legacy.delete() }
            return
        }
        current[Self.localModelKey] = old
        guard (try? save(current)) != nil,
              case .data(let data)? = try? storage.read(storage.secretsFile, purpose: purpose),
              let back = try? JSONDecoder().decode([String: String].self, from: data),
              back[Self.localModelKey] == old else { return }
        legacy.delete()
    }
}

/// The assistant key of earlier builds, for moving it out of the keychain.
protocol LegacyAssistantSecretSource: AnyObject {
    /// Whether the old item is there (attributes only, never asks the person).
    func exists() -> Bool
    /// The old value. May ask the person; nil when it can't be read.
    func read() -> String?
    func delete()
}

/// The "Parallax Assistant" keychain item earlier builds kept the key in.
final class LegacyAssistantKeychain: LegacyAssistantSecretSource {
    static let service = "Parallax Assistant"
    static let account = "local-model-key"

    private var base: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account,
        ]
    }

    func exists() -> Bool {
        var query = base
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess
    }

    func read() -> String? {
        var query = base
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func delete() {
        SecItemDelete(base as CFDictionary)
    }
}

/// Settings built on a throwaway defaults suite (tests, DEBUG automation) never touch the keychain.
/// The value lives as long as that suite object, so reloading settings on it still finds the key.
final class EphemeralAssistantSecrets: AssistantSecretStore {
    private static var values: [ObjectIdentifier: String] = [:]
    private static let lock = NSLock()
    private let owner: ObjectIdentifier

    init(owner: AnyObject) { self.owner = ObjectIdentifier(owner) }

    func read() -> String? {
        Self.lock.lock(); defer { Self.lock.unlock() }
        return Self.values[owner]
    }

    func write(_ value: String) {
        Self.lock.lock(); defer { Self.lock.unlock() }
        Self.values[owner] = value.isEmpty ? nil : value
    }
}
