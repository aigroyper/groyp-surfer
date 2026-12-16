import Foundation
import Security

/// Deletes a leftover password vault. Groyp Surfer no longer reads or writes one.
/// The file is AES-GCM ciphertext; the key is a login-keychain item for this app only.
@MainActor
enum VaultRemoval {
    static let keychainService = "Parallax Password Vault"
    static let keychainAccount = "vault-key"

    /// Set after the first clean-up, so later launches skip the file and keychain lookups.
    static let doneKey = "parallax.vaultRemoval.done"

    static func removeLeftovers(defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: doneKey) else { return }
        defer { defaults.set(true, forKey: doneKey) }
        let url = AppSupport.file("passwords.vault")
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
