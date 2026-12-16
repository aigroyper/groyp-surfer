import CryptoKit
import Foundation
import Security

/// Encrypted files in the app's own folder, under one key in the login keychain, the way Chrome
/// and Brave keep passwords on the Mac ("Chrome Safe Storage").
///
/// - Key: one generic-password item, service `SafeStorage.keychainService`, holding 256 random
///   bits. It is read the first time an encrypted file is opened or written, then kept in memory
///   for the session. An ad-hoc signed rebuild is a new app to the keychain, so macOS asks at most
///   once per update, not once per saved login.
/// - Files: AES-GCM (CryptoKit). A file is `magic + nonce + ciphertext + tag`; the magic and the
///   file's purpose (`passwords:<profile>`, `secrets`) are authenticated, so a file moved to another
///   profile doesn't open. Written atomically, mode 0600.
/// - Failures never destroy data. A key that can't be read (the prompt was denied) or is missing
///   while encrypted files exist leaves every file untouched until `retry()`; a new key is made only
///   when no encrypted file exists. A file that doesn't open with the key is moved aside
///   (`passwords-personal.locked-<date>`), never overwritten.
final class SafeStorage {
    /// The keychain item's service, the one name Keychain Access shows. Not "Groyp Surfer Safe
    /// Storage": the Chromium-based Groyp Surfer already keeps its own key under that name in the
    /// same login keychain, and this app must never find, ask for or replace that item.
    static let keychainService = "Groyp Surfer Password Key"
    static let keychainAccount = "Groyp Surfer WebKit"

    /// Extension of every encrypted file. Files moved aside lose it.
    static let fileExtension = "enc"
    private static let magic = Data("GSS1".utf8)

    let folder: URL
    private let keychain: SafeStorageKeychain
    private let lock = NSLock()
    private var cachedKey: SymmetricKey?
    private var failure: SafeStorageError?
    private var attempted: Set<String> = []

    init(folder: URL, keychain: SafeStorageKeychain) {
        self.folder = folder
        self.keychain = keychain
    }

    /// The app's storage. Under XCTest: a throwaway folder and an in-memory key, so no test reads
    /// or writes the real keychain or container.
    static var shared: SafeStorage = {
        if NSClassFromString("XCTestCase") != nil {
            let temp = FileManager.default.temporaryDirectory
                .appendingPathComponent("groyp-safe-storage-\(UUID().uuidString)", isDirectory: true)
            return SafeStorage(folder: temp, keychain: InMemorySafeStorageKeychain())
        }
        return SafeStorage(folder: AppSupport.directory, keychain: KeychainSafeStorageKey())
    }()

    // MARK: Files

    /// A profile's saved passwords, next to its history: `passwords-personal.enc` for Personal and
    /// Work, `Profiles/<id>/passwords.enc` for newer profiles.
    func passwordsFile(for profile: BrowserProfile) -> URL {
        switch profile {
        case .personal, .work:
            folder.appendingPathComponent("passwords-\(profile.rawValue).\(Self.fileExtension)")
        default:
            folder.appendingPathComponent("Profiles", isDirectory: true)
                .appendingPathComponent(profile.rawValue, isDirectory: true)
                .appendingPathComponent("passwords.\(Self.fileExtension)")
        }
    }

    /// App-wide secrets (the assistant's local-model key).
    var secretsFile: URL { folder.appendingPathComponent("secrets.\(Self.fileExtension)") }

    /// Every encrypted file this storage wrote and still uses.
    func encryptedFiles() -> [URL] {
        let fm = FileManager.default
        var found: [URL] = []
        func scan(_ dir: URL) {
            for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasSuffix(".\(Self.fileExtension)") {
                found.append(dir.appendingPathComponent(name))
            }
        }
        scan(folder)
        let profiles = folder.appendingPathComponent("Profiles", isDirectory: true)
        for name in (try? fm.contentsOfDirectory(atPath: profiles.path)) ?? [] {
            scan(profiles.appendingPathComponent(name, isDirectory: true))
        }
        return found.filter { name in
            let last = name.lastPathComponent
            return last == "secrets.\(Self.fileExtension)" || last.hasPrefix("passwords")
        }
    }

    enum ReadResult: Equatable {
        /// No file: nothing saved yet. The key was not needed.
        case missing
        case data(Data)
        /// The file didn't open with the key (damaged, or written under another key). It now has
        /// this name; nothing was deleted.
        case movedAside(URL)
    }

    /// Opens an encrypted file. Throws `SafeStorageError` when the key can't be had; the file is
    /// then left as it is.
    func read(_ url: URL, purpose: String) throws -> ReadResult {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        let sealed: Data
        do { sealed = try Data(contentsOf: url) } catch {
            throw SafeStorageError.file(error.localizedDescription)
        }
        let key = try currentKey()
        guard let plain = try? Self.open(sealed, key: key, purpose: purpose) else {
            return .movedAside(try moveAside(url))
        }
        return .data(plain)
    }

    /// Encrypts and writes a file atomically, readable by its owner only. Makes the key when none
    /// exists yet and no other encrypted file needs one.
    func write(_ plain: Data, to url: URL, purpose: String) throws {
        let key = try currentKey()
        let sealed = try Self.seal(plain, key: key, purpose: purpose)
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let temp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = Darwin.open(temp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw SafeStorageError.file(String(cString: strerror(errno))) }
        let ok = sealed.withUnsafeBytes { raw -> Bool in
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n <= 0 { return false }
                offset += n
            }
            return fsync(fd) == 0
        }
        Darwin.close(fd)
        guard ok, rename(temp.path, url.path) == 0 else {
            let reason = String(cString: strerror(errno))
            unlink(temp.path)
            throw SafeStorageError.file(reason)
        }
    }

    /// Renames a file that can't be opened to `<name>.locked-<date>` next to it, and returns the new place.
    @discardableResult
    func moveAside(_ url: URL, now: Date = Date()) throws -> URL {
        let stamp = Self.stampFormatter.string(from: now)
        let base = url.deletingPathExtension().lastPathComponent
        let dir = url.deletingLastPathComponent()
        var target = dir.appendingPathComponent("\(base).locked-\(stamp)")
        var n = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = dir.appendingPathComponent("\(base).locked-\(stamp)-\(n)")
            n += 1
        }
        try FileManager.default.moveItem(at: url, to: target)
        return target
    }

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    // MARK: Key

    /// The key, from memory, else the keychain (which may ask the person), else a new one when no
    /// encrypted file exists. A failure is remembered until `retry()`, so a denied prompt isn't
    /// asked again on every use.
    func currentKey() throws -> SymmetricKey {
        lock.lock(); defer { lock.unlock() }
        if let cachedKey { return cachedKey }
        if let failure { throw failure }
        do {
            if let data = try keychain.readKey() {
                guard data.count == 32 else { throw SafeStorageError.keychain(errSecDecode) }
                let key = SymmetricKey(data: data)
                cachedKey = key
                return key
            }
            guard encryptedFiles().isEmpty else { throw SafeStorageError.missingKey }
            let fresh = SymmetricKey(size: .bits256)
            try keychain.addKey(fresh.withUnsafeBytes { Data($0) })
            cachedKey = fresh
            return fresh
        } catch let error as SafeStorageError {
            failure = error
            throw error
        }
    }

    /// Why the key couldn't be had, until `retry()`. Nil when it is in memory or wasn't asked for.
    var lastFailure: SafeStorageError? {
        lock.lock(); defer { lock.unlock() }
        return failure
    }

    var hasKeyInMemory: Bool {
        lock.lock(); defer { lock.unlock() }
        return cachedKey != nil
    }

    /// Asks the keychain again next time (after a denied prompt, or once a missing key is back).
    func retry() {
        lock.lock(); defer { lock.unlock() }
        failure = nil
    }

    /// The way out when the key is gone for good: every encrypted file is moved aside (kept, not
    /// deleted), and the next write makes a new key. Returns the files' new places.
    func startOver() throws -> [URL] {
        let moved = try encryptedFiles().map { try moveAside($0) }
        lock.lock(); defer { lock.unlock() }
        failure = nil
        cachedKey = nil
        return moved
    }

    /// True the first time it is called with `name`: moving old keychain items over is tried once
    /// per launch, so a denied prompt isn't asked again until the next one.
    func firstAttempt(_ name: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return attempted.insert(name).inserted
    }

    // MARK: Sealing

    private static func associatedData(_ purpose: String) -> Data {
        magic + Data("groyp-safe-storage/\(purpose)".utf8)
    }

    static func seal(_ plain: Data, key: SymmetricKey, purpose: String) throws -> Data {
        let box = try AES.GCM.seal(plain, using: key, authenticating: associatedData(purpose))
        guard let combined = box.combined else { throw SafeStorageError.file("couldn’t encrypt") }
        return magic + combined
    }

    static func open(_ sealed: Data, key: SymmetricKey, purpose: String) throws -> Data {
        guard sealed.count > magic.count, sealed.prefix(magic.count) == magic else {
            throw SafeStorageError.file("not an encrypted file")
        }
        let box = try AES.GCM.SealedBox(combined: sealed.dropFirst(magic.count))
        return try AES.GCM.open(box, using: key, authenticating: associatedData(purpose))
    }
}

enum SafeStorageError: Error, Equatable {
    /// The keychain didn't hand over the key (the prompt was denied or cancelled).
    case denied(OSStatus)
    /// No key in the keychain, but encrypted files exist that need it.
    case missingKey
    /// Another keychain failure.
    case keychain(OSStatus)
    /// The file couldn't be read or written.
    case file(String)

    /// The key can't be had: saved data stays locked until a retry.
    var isLock: Bool {
        switch self {
        case .denied, .missingKey, .keychain: true
        case .file: false
        }
    }

    var message: String {
        switch self {
        case .denied:
            "Saved passwords are locked: macOS didn’t allow access to the “\(SafeStorage.keychainService)” keychain item. Nothing was deleted. Try again to unlock them."
        case .missingKey:
            "Saved passwords are locked: their key is missing from the keychain (“\(SafeStorage.keychainService)”). The encrypted file is kept. If the keychain item comes back, try again."
        case .keychain(let status):
            "Saved passwords are locked: the keychain refused (\(SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)")). Nothing was deleted. Try again to unlock them."
        case .file(let reason):
            "The encrypted file couldn’t be read or written: \(reason)."
        }
    }
}

/// Where the one key lives.
protocol SafeStorageKeychain: AnyObject {
    /// The key's bytes, nil when there is no item. Throws `SafeStorageError` when it can't be read.
    func readKey() throws -> Data?
    func addKey(_ data: Data) throws
}

/// The login keychain item `SafeStorage.keychainService`.
final class KeychainSafeStorageKey: SafeStorageKeychain {
    private var base: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: SafeStorage.keychainService,
            kSecAttrAccount as String: SafeStorage.keychainAccount,
        ]
    }

    func readKey() throws -> Data? {
        var query = base
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { throw SafeStorageError.keychain(errSecDecode) }
            return data
        case errSecItemNotFound:
            return nil
        case errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed, errSecNoAccessForItem:
            throw SafeStorageError.denied(status)
        default:
            throw SafeStorageError.keychain(status)
        }
    }

    func addKey(_ data: Data) throws {
        var item = base
        item[kSecValueData as String] = data
        item[kSecAttrLabel as String] = SafeStorage.keychainService
        item[kSecAttrDescription as String] = "Encryption key for saved passwords"
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw SafeStorageError.keychain(status) }
    }
}

/// A key in memory, for tests. `denies` plays a denied keychain prompt.
final class InMemorySafeStorageKeychain: SafeStorageKeychain {
    var stored: Data?
    var denies = false
    private(set) var reads = 0
    private(set) var adds = 0

    init(stored: Data? = nil) { self.stored = stored }

    func readKey() throws -> Data? {
        reads += 1
        if denies { throw SafeStorageError.denied(errSecUserCanceled) }
        return stored
    }

    func addKey(_ data: Data) throws {
        adds += 1
        guard stored == nil else { throw SafeStorageError.keychain(errSecDuplicateItem) }
        stored = data
    }
}
