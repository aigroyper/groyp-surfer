import Foundation
import CryptoKit
import Security

/// Where vault bytes and the vault key live. Swappable so tests never touch the keychain.
protocol VaultBackend {
    func readVault() throws -> Data?
    func writeVault(_ data: Data) throws
    /// Returns the key, or nil if none exists yet.
    func readKey() throws -> SymmetricKey?
    func storeKey(_ key: SymmetricKey) throws
}

enum VaultError: LocalizedError {
    case keychain(OSStatus)
    case keyMissingForExistingVault
    case corrupt

    var errorDescription: String? {
        switch self {
        case .keychain(let s):
            let msg = SecCopyErrorMessageString(s, nil) as String? ?? "error \(s)"
            return "Keychain: \(msg)"
        case .keyMissingForExistingVault:
            return "The saved passwords can’t be unlocked: the vault key is missing from your keychain. Parallax left the file untouched."
        case .corrupt:
            return "The saved passwords file couldn’t be decrypted. Parallax left it untouched."
        }
    }
}

/// Encrypts `VaultContents` with AES-256-GCM. File format: "PXV1" + sealed box (nonce|ciphertext|tag).
enum VaultCodec {
    static let magic = Data("PXV1".utf8)

    static func seal(_ contents: VaultContents, key: SymmetricKey) throws -> Data {
        let json = try JSONEncoder().encode(contents)
        let box = try AES.GCM.seal(json, using: key)
        guard let combined = box.combined else { throw VaultError.corrupt }
        return magic + combined
    }

    static func open(_ data: Data, key: SymmetricKey) throws -> VaultContents {
        guard data.starts(with: magic) else { throw VaultError.corrupt }
        do {
            let box = try AES.GCM.SealedBox(combined: data.dropFirst(magic.count))
            let json = try AES.GCM.open(box, using: key)
            return try JSONDecoder().decode(VaultContents.self, from: json)
        } catch {
            throw VaultError.corrupt
        }
    }
}

/// The real backend: the encrypted file sits in the app's sandbox container
/// (Application Support/Parallax/passwords.vault); the 256-bit key is a generic-password
/// item in the login keychain, readable only by Parallax.
struct KeychainFileBackend: VaultBackend {
    var service = "Parallax Password Vault"
    var account = "vault-key"

    var fileURL: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Parallax", isDirectory: true).appendingPathComponent("passwords.vault")
    }()

    func readVault() throws -> Data? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        return try Data(contentsOf: fileURL)
    }

    func writeVault(_ data: Data) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    func readKey() throws -> SymmetricKey? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = out as? Data, data.count == 32 else { throw VaultError.keychain(status) }
        // Keep an older key on this Mac only. A failed update must not mint a new key.
        let updateQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let tighten: [String: Any] = [
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrSynchronizable as String: false,
        ]
        SecItemUpdate(updateQuery as CFDictionary, tighten as CFDictionary)
        return SymmetricKey(data: data)
    }

    func storeKey(_ key: SymmetricKey) throws {
        let data = key.withUnsafeBytes { Data($0) }
        let attrs: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrLabel as String: "Parallax Password Vault Key",
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrSynchronizable as String: false,
            kSecValueData as String: data,
        ]
        let status = SecItemAdd(attrs as CFDictionary, nil)
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
    }
}

/// In-memory backend for tests and automation.
final class MemoryVaultBackend: VaultBackend {
    var data: Data?
    var key: SymmetricKey?
    init() {}
    func readVault() throws -> Data? { data }
    func writeVault(_ data: Data) throws { self.data = data }
    func readKey() throws -> SymmetricKey? { key }
    func storeKey(_ key: SymmetricKey) throws { self.key = key }
}
