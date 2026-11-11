import Foundation
import CryptoKit
import Combine
import LocalAuthentication

/// Parallax's own password manager: an encrypted vault of saved logins.
///
/// The vault is unlocked lazily, the first time something needs it (a login form, the
/// Settings pane), so a plain launch never touches the keychain.
@MainActor
final class PasswordStore: ObservableObject {
    @Published private(set) var contents = VaultContents()
    /// Set when the vault couldn't be read. Writes are refused until it's fixed, so a bad
    /// key never overwrites real data.
    @Published private(set) var loadError: String?

    private let backend: VaultBackend
    private var key: SymmetricKey?
    private var loaded = false

    init(backend: VaultBackend) { self.backend = backend }

    static func live() -> PasswordStore { PasswordStore(backend: KeychainFileBackend()) }
    static func inMemory() -> PasswordStore { PasswordStore(backend: MemoryVaultBackend()) }

    // MARK: Loading / saving

    /// Unlocks and reads the vault once. Safe to call repeatedly.
    @discardableResult
    func ensureLoaded() -> Bool {
        if loaded { return loadError == nil }
        loaded = true
        do {
            let data = try backend.readVault()
            if let data {
                guard let k = try backend.readKey() else { throw VaultError.keyMissingForExistingVault }
                contents = try VaultCodec.open(data, key: k)
                key = k
            } else {
                // No vault yet: reuse a key if one exists, otherwise create one on first save.
                key = try backend.readKey()
            }
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
        return loadError == nil
    }

    /// Retries after a failed unlock (e.g. the keychain prompt was cancelled).
    func retryLoad() {
        loaded = false
        ensureLoaded()
    }

    private func persist() {
        guard loadError == nil else { return }
        do {
            if key == nil {
                let k = SymmetricKey(size: .bits256)
                try backend.storeKey(k)
                key = k
            }
            try backend.writeVault(VaultCodec.seal(contents, key: key!))
        } catch {
            loadError = "Couldn’t save passwords: \(error.localizedDescription)"
        }
    }

    // MARK: Queries

    var allLogins: [SavedLogin] {
        ensureLoaded()
        return contents.logins.sorted { ($0.site, $0.username) < ($1.site, $1.username) }
    }

    func logins(forSite site: String, window: BrowserProfile? = nil) -> [SavedLogin] {
        guard ensureLoaded() else { return [] }
        return contents.logins(forSite: site, window: window)
    }

    func hasLogins(forSite site: String) -> Bool { !logins(forSite: site).isEmpty }

    func decide(_ candidate: LoginCandidate, window: BrowserProfile? = nil) -> CandidateDecision {
        guard ensureLoaded() else { return .ignore }
        return contents.decide(candidate, window: window)
    }

    // MARK: Changes

    func save(site: String, username: String, password: String, profile: String? = nil) {
        guard ensureLoaded() else { return }
        contents.upsert(site: site, username: username, password: password, profile: profile)
        persist()
    }

    func update(_ login: SavedLogin, username: String, password: String) {
        guard ensureLoaded() else { return }
        // Editing onto another existing username for the same site replaces that entry.
        contents.logins.removeAll {
            $0.id != login.id && $0.site == login.site && $0.username == username
                && ($0.profile ?? BrowserProfile.personal.rawValue) == (login.profile ?? BrowserProfile.personal.rawValue)
        }
        guard let j = contents.logins.firstIndex(where: { $0.id == login.id }) else { return }
        contents.logins[j].username = username
        contents.logins[j].password = password
        persist()
    }

    func markUsed(_ login: SavedLogin) {
        guard ensureLoaded(), let i = contents.logins.firstIndex(where: { $0.id == login.id }) else { return }
        contents.logins[i].lastUsed = Date()
        persist()
    }

    func delete(_ ids: Set<UUID>) {
        guard ensureLoaded() else { return }
        contents.logins.removeAll { ids.contains($0.id) }
        persist()
    }

    func neverSave(site: String) {
        guard ensureLoaded(), !contents.neverSave.contains(site) else { return }
        contents.neverSave.append(site)
        contents.neverSave.sort()
        persist()
    }

    func removeNeverSave(site: String) {
        guard ensureLoaded() else { return }
        contents.neverSave.removeAll { $0 == site }
        persist()
    }

    func importCSV(_ text: String, profile: String? = nil) throws -> LoginImportResult {
        guard ensureLoaded() else { throw VaultError.corrupt }
        let parsed = try LoginCSV.entries(fromCSV: text)
        let result = contents.importEntries(parsed.entries, skipped: parsed.skipped, profile: profile)
        if result.added + result.updated > 0 { persist() }
        return result
    }
}

/// Touch ID / Mac password gate (falls back to the password when there's no Touch ID).
@MainActor
enum OwnerAuth {
    /// Grace period: after a successful check, don't ask again for this long.
    static let grace: TimeInterval = 5 * 60
    private static var lastSuccess: Date?

    static func authenticate(reason: String, completion: @escaping (Bool) -> Void) {
        if let last = lastSuccess, Date().timeIntervalSince(last) < grace { completion(true); return }
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else {
            // No password/Touch ID configured on this Mac: nothing to check against.
            completion(true); return
        }
        ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, _ in
            Task { @MainActor in
                if ok { lastSuccess = Date() }
                completion(ok)
            }
        }
    }
}
