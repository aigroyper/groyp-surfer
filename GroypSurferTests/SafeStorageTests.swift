import CryptoKit
import XCTest
@testable import GroypSurfer

/// The encrypted password file and assistant secrets: one key (in memory here, never the real
/// keychain) and files in a throwaway folder (never the real container).
@MainActor
final class SafeStorageTests: XCTestCase {
    private var folder: URL!

    override func setUp() {
        super.setUp()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("safe-storage-tests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    private func storage(_ keychain: InMemorySafeStorageKeychain) -> SafeStorage {
        SafeStorage(folder: folder, keychain: keychain)
    }

    private func backend(_ storage: SafeStorage, _ profile: BrowserProfile = .personal,
                         legacy: LegacyPasswordSource? = nil) -> EncryptedPasswordBackend {
        EncryptedPasswordBackend(profile: profile, storage: storage, legacy: legacy)
    }

    private func randomKey() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }

    private func files(named prefix: String, in dir: URL? = nil) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: (dir ?? folder).path)) ?? []).filter { $0.hasPrefix(prefix) }.sorted()
    }

    // MARK: Round trip and format

    func testTestsUseAThrowawayStorage() {
        XCTAssertFalse(SafeStorage.shared.folder.path.contains("/Application Support/"))
        XCTAssertNotEqual(SafeStorage.keychainService, "Groyp Surfer Safe Storage", "that name belongs to the Chromium Groyp Surfer")
    }

    func testLoginsReadBackInANewStoreAndTheFileHidesEverything() throws {
        let keychain = InMemorySafeStorageKeychain()
        let first = backend(storage(keychain))
        XCTAssertEqual(try first.list(), [], "no file yet")
        XCTAssertEqual(keychain.reads, 0, "listing without a file needs no key")
        let login = SavedLogin(origin: "https://secret-site.example", username: "ada.lovelace")
        try first.add(login, password: "hunter2-correct-horse")
        XCTAssertEqual(keychain.adds, 1, "the key is made on the first write")

        // A new launch: new storage object, same keychain and folder.
        let reopened = backend(storage(keychain))
        XCTAssertEqual(try reopened.list(), [login])
        XCTAssertEqual(try reopened.password(for: login.id), "hunter2-correct-horse")
        XCTAssertEqual(keychain.adds, 1, "the same key is used again")

        let url = SafeStorage(folder: folder, keychain: keychain).passwordsFile(for: .personal)
        XCTAssertEqual(url.lastPathComponent, "passwords-personal.enc")
        let bytes = try Data(contentsOf: url)
        for plain in ["secret-site", "ada.lovelace", "hunter2", "username", "origin"] {
            XCTAssertNil(bytes.range(of: Data(plain.utf8)), "\(plain) is not in the file")
        }
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        XCTAssertEqual(files(named: ".passwords"), [], "no temporary file is left")
    }

    func testUpdateDeleteAndNewProfilesKeepTheirOwnFile() throws {
        let keychain = InMemorySafeStorageKeychain()
        let store = storage(keychain)
        let personal = backend(store)
        let other = BrowserProfile.make()
        let otherBackend = backend(store, other)
        let a = SavedLogin(origin: "https://a.example", username: "a")
        try personal.add(a, password: "one")
        try otherBackend.add(SavedLogin(origin: "https://b.example", username: "b"), password: "two")
        var changed = a
        changed.timesUsed = 3
        try personal.update(changed, password: nil)
        XCTAssertEqual(try backend(storage(keychain)).password(for: a.id), "one", "a nil password keeps the old one")
        XCTAssertEqual(try backend(storage(keychain)).list().first?.timesUsed, 3)
        XCTAssertEqual(store.passwordsFile(for: other).path,
                       folder.appendingPathComponent("Profiles/\(other.rawValue)/passwords.enc").path)
        XCTAssertEqual(try backend(storage(keychain), other).list().map(\.username), ["b"])
        try personal.delete(a.id)
        XCTAssertEqual(try backend(storage(keychain)).list(), [])
        XCTAssertEqual(try backend(storage(keychain), other).list().count, 1)
    }

    func testAFileCopiedToAnotherProfileDoesNotOpen() throws {
        let keychain = InMemorySafeStorageKeychain()
        let store = storage(keychain)
        try backend(store, .work).add(SavedLogin(origin: "https://w.example", username: "w"), password: "w")
        try FileManager.default.copyItem(at: store.passwordsFile(for: .work), to: store.passwordsFile(for: .personal))
        let personal = backend(storage(keychain))
        XCTAssertEqual(try personal.list(), [])
        XCTAssertNotNil(personal.takeNotice())
        XCTAssertEqual(files(named: "passwords-personal.locked-").count, 1)
    }

    // MARK: Failures never destroy data

    func testWrongKeyMovesTheFileAsideAndKeepsIt() throws {
        try backend(storage(InMemorySafeStorageKeychain())).add(SavedLogin(origin: "https://x.example", username: "x"), password: "p")
        let url = SafeStorage(folder: folder, keychain: InMemorySafeStorageKeychain()).passwordsFile(for: .personal)
        let original = try Data(contentsOf: url)

        let otherKey = InMemorySafeStorageKeychain(stored: randomKey())
        let opened = backend(storage(otherKey))
        XCTAssertEqual(try opened.list(), [], "the file doesn't open with another key")
        XCTAssertTrue(opened.takeNotice()?.contains("set aside") == true)
        let aside = files(named: "passwords-personal.locked-")
        XCTAssertEqual(aside.count, 1)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(aside[0])), original, "moved, not changed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

        // New logins go to a new file; the set-aside one stays as it was.
        try opened.add(SavedLogin(origin: "https://y.example", username: "y"), password: "q")
        XCTAssertEqual(try backend(storage(otherKey)).list().map(\.username), ["y"])
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(aside[0])), original)
        XCTAssertEqual(otherKey.adds, 0, "the key that was there is kept")
    }

    func testMissingKeyWithAFileLocksAndNeverMakesANewKey() throws {
        try backend(storage(InMemorySafeStorageKeychain())).add(SavedLogin(origin: "https://x.example", username: "x"), password: "p")
        let url = SafeStorage(folder: folder, keychain: InMemorySafeStorageKeychain()).passwordsFile(for: .personal)
        let original = try Data(contentsOf: url)

        let empty = InMemorySafeStorageKeychain()
        let locked = backend(storage(empty))
        XCTAssertThrowsError(try locked.list()) { XCTAssertEqual($0 as? SafeStorageError, .missingKey) }
        XCTAssertThrowsError(try locked.add(SavedLogin(origin: "https://n.example", username: "n"), password: "n"))
        // Another profile without a file can't make a key either: it would orphan Personal's file.
        XCTAssertThrowsError(try backend(storage(empty), .work).add(SavedLogin(origin: "https://w.example", username: "w"), password: "w"))
        XCTAssertEqual(empty.adds, 0, "no new key")
        XCTAssertNil(empty.stored)
        XCTAssertEqual(try Data(contentsOf: url), original, "the file is untouched")
        XCTAssertEqual(files(named: "passwords-personal.locked-"), [])

        // The store goes on without passwords and says so once.
        let store = PasswordStore(profile: .personal, backend: backend(storage(empty)))
        XCTAssertEqual(store.lock, .missingKey)
        XCTAssertEqual(store.logins, [])
        XCTAssertNotNil(store.takeNotice())
        XCTAssertNil(store.takeNotice(), "told once")
        XCTAssertNil(store.add(origin: LoginOrigin("https://n.example")!, username: "n", password: "n"))
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    func testStartOverSetsTheFilesAsideAndMakesANewKey() throws {
        try backend(storage(InMemorySafeStorageKeychain())).add(SavedLogin(origin: "https://x.example", username: "x"), password: "p")
        let original = try Data(contentsOf: folder.appendingPathComponent("passwords-personal.enc"))
        let empty = InMemorySafeStorageKeychain()
        let store = PasswordStore(profile: .personal, backend: backend(storage(empty)))
        XCTAssertEqual(store.lock, .missingKey)
        let moved = store.startOver()
        XCTAssertEqual(moved.count, 1)
        XCTAssertNil(store.lock)
        XCTAssertEqual(try Data(contentsOf: moved[0]), original, "kept, under a new name")
        XCTAssertNotNil(store.add(origin: LoginOrigin("https://n.example")!, username: "n", password: "n"))
        XCTAssertEqual(empty.adds, 1, "a new key, now that no file needs the old one")
    }

    func testDeniedKeyLocksUntilRetryAndAsksOnlyOnce() throws {
        let keychain = InMemorySafeStorageKeychain()
        let login = SavedLogin(origin: "https://x.example", username: "x")
        try backend(storage(keychain)).add(login, password: "p")
        let url = folder.appendingPathComponent("passwords-personal.enc")
        let original = try Data(contentsOf: url)

        keychain.denies = true
        let before = keychain.reads
        let shared = storage(keychain)
        let store = PasswordStore(profile: .personal, backend: backend(shared))
        XCTAssertEqual(store.lock, .denied(errSecUserCanceled))
        store.reload()
        _ = store.add(origin: LoginOrigin("https://n.example")!, username: "n", password: "n")
        XCTAssertEqual(keychain.reads - before, 1, "a denied prompt isn't asked again until a retry")
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertEqual(keychain.adds, 1, "no second key")

        keychain.denies = false
        shared.retry()
        store.reload()
        XCTAssertNil(store.lock)
        XCTAssertNil(store.lastError)
        XCTAssertEqual(store.logins, [login])
    }

    // MARK: Migration from per-login keychain items

    final class FakeLegacy: LegacyPasswordSource {
        var items: [String: [(SavedLogin, String)]] = [:]
        var denied: Set<UUID> = []
        var deleted: [UUID] = []
        /// Runs before each delete, to check the new file then.
        var beforeDelete: ((UUID) -> Void)?

        func logins(of profile: BrowserProfile) throws -> [SavedLogin] { (items[profile.rawValue] ?? []).map(\.0) }

        func password(profile: BrowserProfile, id: UUID) throws -> String? {
            if denied.contains(id) { throw SafeStorageError.denied(errSecAuthFailed) }
            return items[profile.rawValue]?.first { $0.0.id == id }?.1
        }

        func delete(profile: BrowserProfile, id: UUID) throws {
            beforeDelete?(id)
            deleted.append(id)
            items[profile.rawValue]?.removeAll { $0.0.id == id }
        }
    }

    func testMigrationMovesOldItemsAndDeletesThemOnlyAfterAVerifiedWrite() throws {
        let keychain = InMemorySafeStorageKeychain()
        let a = SavedLogin(origin: "https://a.example", username: "a", created: Date(timeIntervalSince1970: 1))
        let b = SavedLogin(origin: "https://b.example", username: "b", created: Date(timeIntervalSince1970: 2))
        let denied = SavedLogin(origin: "https://c.example", username: "c", created: Date(timeIntervalSince1970: 3))
        let legacy = FakeLegacy()
        legacy.items["personal"] = [(a, "pa"), (b, "pb"), (denied, "pc")]
        legacy.items["work"] = [(SavedLogin(origin: "https://w.example", username: "w"), "pw")]
        legacy.denied = [denied.id]
        legacy.beforeDelete = { [folder] id in
            let onDisk = try? EncryptedPasswordBackend(profile: .personal, storage: SafeStorage(folder: folder!, keychain: keychain), legacy: nil)
                .password(for: id)
            XCTAssertNotNil(onDisk, "the login is in the file on disk before its old item goes")
        }

        let migrated = backend(storage(keychain), legacy: legacy)
        XCTAssertEqual(try migrated.list().map(\.username), ["a", "b"])
        XCTAssertEqual(Set(legacy.deleted), [a.id, b.id])
        XCTAssertEqual(legacy.items["personal"]?.map(\.0.id), [denied.id], "an unreadable item stays for next launch")
        XCTAssertEqual(legacy.items["work"]?.count, 1, "another profile's items wait for that profile")
        XCTAssertEqual(try backend(storage(keychain)).password(for: b.id), "pb")

        // Next launch: the denied item is readable now.
        legacy.denied = []
        let next = backend(storage(keychain), legacy: legacy)
        XCTAssertEqual(try next.list().map(\.username), ["a", "b", "c"])
        XCTAssertEqual(legacy.items["personal"]?.count, 0)
    }

    func testMigrationKeepsOldItemsWhenTheWriteFails() throws {
        // Work has an encrypted file and the key is missing: Personal can't make a key, so nothing
        // it moves can be written, and its old items must stay.
        try backend(storage(InMemorySafeStorageKeychain()), .work).add(SavedLogin(origin: "https://w.example", username: "w"), password: "w")
        let legacy = FakeLegacy()
        let a = SavedLogin(origin: "https://a.example", username: "a")
        legacy.items["personal"] = [(a, "pa")]
        let empty = InMemorySafeStorageKeychain()
        let personal = backend(storage(empty), legacy: legacy)
        XCTAssertEqual(try personal.list(), [])
        XCTAssertEqual(legacy.deleted, [])
        XCTAssertEqual(empty.adds, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("passwords-personal.enc").path))
    }

    // MARK: Profile deletion

    func testDeletingAProfileDeletesItsFileWithoutTheKey() throws {
        let keychain = InMemorySafeStorageKeychain()
        let profile = BrowserProfile.make()
        try backend(storage(keychain), profile).add(SavedLogin(origin: "https://x.example", username: "x"), password: "p")
        try backend(storage(keychain)).add(SavedLogin(origin: "https://y.example", username: "y"), password: "q")
        let legacy = FakeLegacy()
        let old = SavedLogin(origin: "https://old.example", username: "o")
        legacy.items[profile.rawValue] = [(old, "o")]

        keychain.denies = true
        let readsBefore = keychain.reads
        let original = PasswordStore.makeBackend
        defer { PasswordStore.makeBackend = original; PasswordStore.resetShared() }
        PasswordStore.resetShared()
        let erasing = storage(keychain)
        PasswordStore.makeBackend = { [unowned self] in self.backend(erasing, $0, legacy: legacy) }
        PasswordStore.eraseProfile(profile)
        XCTAssertFalse(FileManager.default.fileExists(atPath: erasing.passwordsFile(for: profile).path))
        XCTAssertEqual(legacy.deleted, [old.id], "its old keychain items too")
        XCTAssertTrue(FileManager.default.fileExists(atPath: erasing.passwordsFile(for: .personal).path), "other profiles keep theirs")
        XCTAssertEqual(keychain.reads, readsBefore, "deleting needs no key")
    }

    // MARK: Assistant key

    final class FakeAssistantLegacy: LegacyAssistantSecretSource {
        var value: String?
        var readable = true
        var deleted = false
        func exists() -> Bool { value != nil }
        func read() -> String? { readable ? value : nil }
        func delete() { deleted = true; value = nil }
    }

    func testAssistantKeyRoundTripsEncrypted() throws {
        let keychain = InMemorySafeStorageKeychain()
        let secrets = EncryptedAssistantSecrets(storage: storage(keychain), legacy: nil)
        XCTAssertNil(secrets.read())
        secrets.write("")
        XCTAssertEqual(keychain.adds, 0, "clearing nothing writes nothing")
        secrets.write("sk-local-abc123")
        XCTAssertEqual(EncryptedAssistantSecrets(storage: storage(keychain), legacy: nil).read(), "sk-local-abc123")
        let bytes = try Data(contentsOf: folder.appendingPathComponent("secrets.enc"))
        XCTAssertNil(bytes.range(of: Data("sk-local".utf8)))
        XCTAssertNil(bytes.range(of: Data("local-model-key".utf8)))
        secrets.write("")
        XCTAssertNil(EncryptedAssistantSecrets(storage: storage(keychain), legacy: nil).read())
    }

    func testAssistantKeyMovesOutOfTheOldKeychainItem() {
        let keychain = InMemorySafeStorageKeychain()
        let legacy = FakeAssistantLegacy()
        legacy.value = "old-key"
        legacy.readable = false
        XCTAssertNil(EncryptedAssistantSecrets(storage: storage(keychain), legacy: legacy).read())
        XCTAssertFalse(legacy.deleted, "an item that can't be read stays")

        legacy.readable = true
        XCTAssertEqual(EncryptedAssistantSecrets(storage: storage(keychain), legacy: legacy).read(), "old-key")
        XCTAssertTrue(legacy.deleted)
        XCTAssertEqual(EncryptedAssistantSecrets(storage: storage(keychain), legacy: nil).read(), "old-key", "it is in the file")
    }

    func testAssistantKeyIsReadOnlyWhenUsed() {
        final class Counting: AssistantSecretStore {
            var value: String? = "k"
            var reads = 0
            func read() -> String? { reads += 1; return value }
            func write(_ value: String) { self.value = value.isEmpty ? nil : value }
        }
        let defaults = UserDefaults(suiteName: "groyp.tests.lazykey.\(UUID().uuidString)")!
        defaults.set(true, forKey: "settings.assistant.localKeySaved")
        let secrets = Counting()
        let settings = BrowserSettings(defaults: defaults, secrets: secrets)
        XCTAssertEqual(secrets.reads, 0, "not at launch")
        XCTAssertEqual(settings.assistantLocalKey, "k")
        XCTAssertEqual(settings.assistantLocalKey, "k")
        XCTAssertEqual(secrets.reads, 1)
        settings.assistantLocalKey = "new"
        XCTAssertEqual(secrets.value, "new")
    }
}
