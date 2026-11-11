import XCTest
import WebKit
import CryptoKit
@testable import Parallax

final class LoginSiteTests: XCTestCase {
    private func key(_ s: String) -> String? { LoginSite.key(for: URL(string: s)) }

    func testKeys() {
        XCTAssertEqual(key("https://www.GitHub.com/login"), "github.com")
        XCTAssertEqual(key("https://accounts.google.com/x"), "accounts.google.com")
        XCTAssertEqual(key("https://example.com:443/"), "example.com")
        XCTAssertEqual(key("https://example.com:8443/"), "example.com:8443")
        XCTAssertEqual(key("http://localhost:3000/"), "localhost:3000")
        XCTAssertEqual(key("http://127.0.0.1/"), "127.0.0.1")
        XCTAssertEqual(key("http://[::1]:8080/"), "[::1]:8080")
    }

    func testNoKeyForInsecureOrNonWeb() {
        XCTAssertNil(key("http://example.com/login"))
        XCTAssertNil(key("http://192.168.1.1/"))
        XCTAssertNil(key("ftp://example.com/"))
        XCTAssertNil(key("about:blank"))
        XCTAssertNil(LoginSite.key(for: nil))
    }

    func testSubdomainsAreSeparateSites() {
        XCTAssertNotEqual(key("https://evil-github.com/"), key("https://github.com/"))
        XCTAssertNotEqual(key("https://gist.github.com/"), key("https://github.com/"))
    }
}

final class VaultLogicTests: XCTestCase {
    func testDecisions() {
        var v = VaultContents()
        let c = LoginCandidate(site: "a.com", username: "me", password: "p1")
        XCTAssertEqual(v.decide(c), .offerSave)
        XCTAssertEqual(v.decide(LoginCandidate(site: "a.com", username: "me", password: "")), .ignore)

        let saved = v.upsert(site: "a.com", username: "me", password: "p1")
        XCTAssertEqual(v.decide(c), .alreadySaved(existing: saved))
        if case .offerUpdate(let e) = v.decide(LoginCandidate(site: "a.com", username: "me", password: "p2")) {
            XCTAssertEqual(e.id, saved.id)
        } else { XCTFail("expected update") }
        XCTAssertEqual(v.decide(LoginCandidate(site: "a.com", username: "other", password: "p1")), .offerSave)
        XCTAssertEqual(v.decide(LoginCandidate(site: "a.com", username: "", password: "p1")), .alreadySaved(existing: saved))
        XCTAssertEqual(v.decide(LoginCandidate(site: "b.com", username: "me", password: "p1")), .offerSave)

        v.neverSave = ["b.com"]
        XCTAssertEqual(v.decide(LoginCandidate(site: "b.com", username: "me", password: "p1")), .ignore)
    }

    func testUpsertReplacesSameUsernameAndClearsNever() {
        var v = VaultContents(neverSave: ["a.com"])
        v.upsert(site: "a.com", username: "me", password: "p1")
        v.upsert(site: "a.com", username: "me", password: "p2")
        v.upsert(site: "a.com", username: "you", password: "p3")
        XCTAssertEqual(v.logins.count, 2)
        XCTAssertEqual(v.logins.first { $0.username == "me" }?.password, "p2")
        XCTAssertTrue(v.neverSave.isEmpty)
    }

    func testCSVParserHandlesQuotes() {
        let rows = LoginCSV.parse("\u{FEFF}a,b,c\r\n\"x, y\",\"he said \"\"hi\"\"\",\"multi\nline\"\n\n1,,3")
        XCTAssertEqual(rows, [["a", "b", "c"], ["x, y", "he said \"hi\"", "multi\nline"], ["1", "", "3"]])
    }

    func testImportAppleAndChromeFormats() throws {
        let apple = """
        Title,URL,Username,Password,Notes,OTPAuth
        GitHub,https://github.com/,me,"pa,ss",,
        Router,http://192.168.1.1/,admin,admin,,
        NoPass,https://x.com/,me,,,
        """
        let a = try LoginCSV.entries(fromCSV: apple)
        XCTAssertEqual(a.entries, [.init(site: "github.com", username: "me", password: "pa,ss")])
        XCTAssertEqual(a.skipped, 2)

        let chrome = "name,url,username,password,note\nwww.amazon.com,https://www.amazon.com/ap/signin,me@x.com,secret,\n"
        let c = try LoginCSV.entries(fromCSV: chrome)
        XCTAssertEqual(c.entries, [.init(site: "amazon.com", username: "me@x.com", password: "secret")])

        XCTAssertThrowsError(try LoginCSV.entries(fromCSV: "foo,bar\n1,2"))
        XCTAssertThrowsError(try LoginCSV.entries(fromCSV: ""))
    }

    func testImportMergeCounts() {
        var v = VaultContents()
        v.upsert(site: "a.com", username: "me", password: "old")
        v.upsert(site: "b.com", username: "me", password: "same")
        let r = v.importEntries([
            .init(site: "a.com", username: "me", password: "new"),
            .init(site: "b.com", username: "me", password: "same"),
            .init(site: "c.com", username: "me", password: "x"),
        ], skipped: 4)
        XCTAssertEqual(r, LoginImportResult(added: 1, updated: 1, unchanged: 1, skipped: 4))
        XCTAssertEqual(v.logins.count, 3)
    }
}

@MainActor
final class PasswordStoreTests: XCTestCase {
    func testVaultIsEncryptedAndRoundTrips() throws {
        let backend = MemoryVaultBackend()
        let store = PasswordStore(backend: backend)
        store.save(site: "github.com", username: "octo", password: "super-secret-pw")
        XCTAssertNil(store.loadError)
        let data = try XCTUnwrap(backend.data)
        XCTAssertTrue(data.starts(with: VaultCodec.magic))
        XCTAssertNil(data.range(of: Data("super-secret-pw".utf8)), "password must not appear in plaintext")
        XCTAssertNil(data.range(of: Data("github.com".utf8)), "site must not appear in plaintext")

        let reopened = PasswordStore(backend: backend)
        XCTAssertEqual(reopened.logins(forSite: "github.com").map(\.password), ["super-secret-pw"])
    }

    func testWrongKeyFailsAndNeverOverwrites() throws {
        let backend = MemoryVaultBackend()
        PasswordStore(backend: backend).save(site: "a.com", username: "u", password: "p")
        let original = backend.data
        backend.key = SymmetricKey(size: .bits256) // a different key

        let store = PasswordStore(backend: backend)
        XCTAssertTrue(store.logins(forSite: "a.com").isEmpty)
        XCTAssertNotNil(store.loadError)
        store.save(site: "b.com", username: "u", password: "p")
        XCTAssertEqual(backend.data, original, "a vault that can't be opened must be left untouched")
    }

    func testMissingKeyForExistingVaultIsAnError() {
        let backend = MemoryVaultBackend()
        PasswordStore(backend: backend).save(site: "a.com", username: "u", password: "p")
        let original = backend.data
        backend.key = nil
        let store = PasswordStore(backend: backend)
        store.save(site: "b.com", username: "u", password: "p")
        XCTAssertNotNil(store.loadError)
        XCTAssertEqual(backend.data, original)
        XCTAssertNil(backend.key, "must not mint a new key over an existing vault")
    }

    func testUpdateDeleteAndNeverSave() {
        let store = PasswordStore.inMemory()
        store.save(site: "a.com", username: "u1", password: "p1")
        store.save(site: "a.com", username: "u2", password: "p2")
        let u1 = store.logins(forSite: "a.com").first { $0.username == "u1" }!
        store.update(u1, username: "u2", password: "p3") // renaming onto u2 replaces it
        XCTAssertEqual(store.logins(forSite: "a.com").map(\.username), ["u2"])
        XCTAssertEqual(store.logins(forSite: "a.com").first?.password, "p3")
        store.delete(Set(store.logins(forSite: "a.com").map(\.id)))
        XCTAssertTrue(store.allLogins.isEmpty)
        store.neverSave(site: "z.com")
        XCTAssertEqual(store.decide(LoginCandidate(site: "z.com", username: "u", password: "p")), .ignore)
        store.removeNeverSave(site: "z.com")
        XCTAssertEqual(store.decide(LoginCandidate(site: "z.com", username: "u", password: "p")), .offerSave)
    }
}

@MainActor
final class PasswordBridgeTests: XCTestCase {
    private func makeStore(enabled: Bool) -> TabStore {
        let defaults = UserDefaults(suiteName: "parallax.tests.bridge.\(UUID().uuidString)")!
        let settings = BrowserSettings(defaults: defaults)
        settings.offerToSavePasswords = enabled
        settings.suggestSavedLogins = enabled
        settings.blockYouTubeAds = false
        settings.blockPrimeVideoAds = false
        return TabStore(session: nil, prompter: ScriptedPrompter(), restore: false, settings: settings, passwords: .inMemory())
    }

    func testScriptOnlyInstalledWhenEnabled() {
        let off = makeStore(enabled: false).tabs[0].webView.configuration.userContentController.userScripts
        XCTAssertEqual(off.map(\.source), [ViewportMetrics.pageSource, LinkContext.pageSource, PagePaint.pageSource])
        let on = makeStore(enabled: true).tabs[0].webView.configuration.userContentController.userScripts
        XCTAssertEqual(on.count, 4)
        let password = on.first { $0.source == PasswordBridge.pageScript }
        XCTAssertEqual(password?.isForMainFrameOnly, true)
    }

    func testAllTabsShareOneContentController() {
        let store = makeStore(enabled: true)
        let b = store.newTab()
        XCTAssertTrue(store.tabs[0].webView.configuration.userContentController === b.webView.configuration.userContentController)
        XCTAssertTrue(b.webView.configuration.userContentController === store.passwordBridge.contentController)
    }

    /// Page JavaScript must not see the bridge's handler or fill function; the isolated world must.
    func testBridgeIsInvisibleToPageJavaScript() async throws {
        let store = makeStore(enabled: true)
        let wv = store.tabs[0].webView
        wv.loadHTMLString("<form><input type=email><input type=password></form>", baseURL: URL(string: "https://example.test/"))
        for _ in 0..<100 {
            if let r = try? await wv.evaluateJavaScript("typeof window.__parallaxFill", in: nil, contentWorld: .defaultClient),
               (r as? String) == "function" { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let isolatedFill = try await wv.evaluateJavaScript("typeof window.__parallaxFill", in: nil, contentWorld: .defaultClient) as? String
        let isolatedHandler = try await wv.evaluateJavaScript(
            "typeof (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.parallaxPasswords)",
            in: nil, contentWorld: .defaultClient) as? String
        let pageFill = try await wv.evaluateJavaScript("typeof window.__parallaxFill", in: nil, contentWorld: .page) as? String
        let pageHandler = try await wv.evaluateJavaScript(
            "typeof (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.parallaxPasswords)",
            in: nil, contentWorld: .page) as? String
        XCTAssertEqual(isolatedFill, "function")
        XCTAssertEqual(isolatedHandler, "object")
        XCTAssertEqual(pageFill, "undefined")
        XCTAssertEqual(pageHandler, "undefined")
    }
}
