import Foundation
import Security

/// Where the local model server's bearer key is kept.
protocol AssistantSecretStore: AnyObject {
    func read() -> String?
    func write(_ value: String)
}

/// The login keychain, one generic-password item for this app.
///
/// When the app is ad-hoc signed, after Update from Source macOS may ask once whether the new
/// build may read the item (not when it is signed with a certificate; see the README). It is only read when a key was saved, and most local servers need none.
final class KeychainAssistantSecrets: AssistantSecretStore {
    /// Still "Parallax Assistant": a key saved before the app was renamed is found under this name.
    static let service = "Parallax Assistant"
    static let account = "local-model-key"

    private var base: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account,
        ]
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

    func write(_ value: String) {
        if value.isEmpty {
            SecItemDelete(base as CFDictionary)
            return
        }
        let data = Data(value.utf8)
        let status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = base
            add[kSecValueData as String] = data
            SecItemAdd(add as CFDictionary, nil)
        }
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
