import XCTest
@testable import GroypSurfer

/// The password manager's pure rules: origins, matching, when to offer saving, generated
/// passwords, CSV files, the in-memory store and the unlock gate.
@MainActor
final class PasswordRulesTests: XCTestCase {
    private func origin(_ s: String) -> LoginOrigin { LoginOrigin(s)! }
    private func login(_ origin: String, _ user: String, used: TimeInterval = 0) -> SavedLogin {
        SavedLogin(origin: origin, username: user, created: Date(timeIntervalSince1970: 1_000 + used))
    }

    // MARK: Origins

    func testOriginsDropDefaultPortsAndLowercase() {
        XCTAssertEqual(origin("https://Example.COM:443/login?x=1").description, "https://example.com")
        XCTAssertEqual(origin("http://example.com:80/").description, "http://example.com")
        XCTAssertEqual(origin("https://example.com:8443/a").description, "https://example.com:8443")
        XCTAssertEqual(origin("http://[::1]:3000/").description, "http://[::1]:3000")
        XCTAssertEqual(origin("https://www.example.com").displayHost, "example.com")
        XCTAssertNil(LoginOrigin("file:///etc/passwd"))
        XCTAssertNil(LoginOrigin("about:blank"))
        XCTAssertNil(LoginOrigin("data:text/html,hi"))
        XCTAssertNil(LoginOrigin(scheme: "https", host: "", port: nil))
        XCTAssertTrue(origin("http://localhost:8080").isSecure)
        XCTAssertFalse(origin("http://example.com").isSecure)
    }

    // MARK: Matching

    func testExactOriginFirstThenSameSiteWithItsHost() {
        let logins = [
            login("https://accounts.example.com", "ada", used: 50),
            login("https://www.example.com", "grace", used: 10),
            login("https://example.org", "other"),
            login("https://www.example.com:8443", "port"),
        ]
        let got = PasswordRules.suggestions(for: origin("https://www.example.com"), among: logins)
        XCTAssertEqual(got.map(\.login.username), ["grace", "ada"])
        XCTAssertEqual(got.map(\.match), [.exact, .sameSite])
        XCTAssertEqual(got[1].login.displayHost, "accounts.example.com")
    }

    func testHttpsLoginNeverOfferedToHttpPage() {
        let logins = [login("https://example.com", "secure"), login("http://example.com", "plain"),
                      login("http://www.example.com", "sibling")]
        let onHTTP = PasswordRules.suggestions(for: origin("http://example.com"), among: logins)
        XCTAssertEqual(onHTTP.map(\.login.username), ["plain"], "an http page sees only its own origin's logins")
        let onHTTPS = PasswordRules.suggestions(for: origin("https://example.com"), among: logins)
        XCTAssertEqual(Set(onHTTPS.map(\.login.username)), ["secure", "sibling", "plain"])
        XCTAssertFalse(PasswordRules.mayFill(login("https://example.com", "x"), into: origin("http://example.com")))
    }

    func testSharedHostingAndAddressesAreTheirOwnSite() {
        let logins = [login("https://alice.github.io", "alice"), login("https://192.168.1.2", "router"),
                      login("https://bbc.co.uk", "uk")]
        XCTAssertTrue(PasswordRules.suggestions(for: origin("https://mallory.github.io"), among: logins).isEmpty)
        XCTAssertTrue(PasswordRules.suggestions(for: origin("https://192.168.1.3"), among: logins).isEmpty)
        XCTAssertTrue(PasswordRules.suggestions(for: origin("https://other.co.uk"), among: logins).isEmpty)
        XCTAssertEqual(PasswordRules.suggestions(for: origin("https://news.bbc.co.uk"), among: logins).map(\.match), [.sameSite])
    }

    // MARK: Offering to save

    private func candidate(_ user: String, _ password: String, kind: PasswordCandidate.Kind = .login,
                           previous: String? = nil, at site: String = "https://example.com") -> PasswordCandidate {
        PasswordCandidate(origin: origin(site), username: user, password: password, previousPassword: previous, kind: kind)
    }

    private func decide(_ c: PasswordCandidate, _ saved: [(SavedLogin, String)], never: [String] = [], offer: Bool = true,
                        window: PasswordWindowKind = .normal) -> PasswordSaveDecision {
        PasswordRules.decide(c, existing: saved.map(\.0), passwordOf: { l in saved.first { $0.0.id == l.id }?.1 },
                             neverSave: never, offerToSave: offer, window: window)
    }

    func testSaveUpdateAndUnchanged() {
        let ada = login("https://example.com", "ada")
        XCTAssertEqual(decide(candidate("ada", "pw1"), []), .save)
        XCTAssertEqual(decide(candidate("ada", "pw1"), [(ada, "pw1")]), .none, "same password: nothing to offer")
        XCTAssertEqual(decide(candidate("ada", "pw2"), [(ada, "pw1")]), .update(ada))
        XCTAssertEqual(decide(candidate("grace", "pw1"), [(ada, "pw1")]), .save, "another account on the site")
        let elsewhere = login("https://example.org", "ada")
        XCTAssertEqual(decide(candidate("ada", "pw1"), [(elsewhere, "pw1")]), .save, "same name on another site")
    }

    func testNeverListSettingAndWindowsBlockTheOffer() {
        XCTAssertEqual(decide(candidate("ada", "pw"), [], never: ["https://example.com"]), .none)
        XCTAssertEqual(decide(candidate("ada", "pw"), [], never: ["https://example.org"]), .save)
        XCTAssertEqual(decide(candidate("ada", "pw"), [], offer: false), .none)
        XCTAssertEqual(decide(candidate("ada", "pw"), [], window: .private), .none)
        XCTAssertEqual(decide(candidate("ada", "pw"), [], window: .tor), .none)
        XCTAssertEqual(decide(candidate("ada", ""), []), .none)
    }

    func testChangePasswordWithoutUsernameUpdatesTheOwner() {
        let ada = login("https://example.com", "ada")
        let grace = login("https://example.com", "grace")
        let change = candidate("", "new", kind: .change, previous: "old-grace")
        XCTAssertEqual(decide(change, [(ada, "old-ada"), (grace, "old-grace")]), .update(grace))
        XCTAssertEqual(decide(candidate("", "new", kind: .change), [(ada, "old")]), .update(ada), "the only login here")
        XCTAssertEqual(decide(candidate("", "old-ada"), [(ada, "old-ada")]), .none)
        XCTAssertEqual(decide(candidate("", "fresh"), []), .save)
    }

    func testWindowKinds() {
        XCTAssertTrue(PasswordWindowKind.normal.mayOfferToSave && PasswordWindowKind.normal.mayFill)
        XCTAssertTrue(PasswordWindowKind.normal.showsSuggestionsOnFocus && PasswordWindowKind.normal.mayGenerate)
        XCTAssertFalse(PasswordWindowKind.private.mayOfferToSave)
        XCTAssertTrue(PasswordWindowKind.private.mayFill, "a private window fills on an explicit choice")
        XCTAssertFalse(PasswordWindowKind.private.showsSuggestionsOnFocus)
        XCTAssertFalse(PasswordWindowKind.private.mayGenerate)
        XCTAssertFalse(PasswordWindowKind.tor.mayOfferToSave || PasswordWindowKind.tor.mayFill
                       || PasswordWindowKind.tor.showsSuggestionsOnFocus || PasswordWindowKind.tor.mayGenerate)
    }

    // MARK: Generator

    func testGeneratedPasswordsAreStrongAndRespectLengths() {
        for _ in 0..<50 {
            let pw = PasswordGenerator.generate()
            XCTAssertEqual(pw.count, 20)
            XCTAssertTrue(pw.contains { PasswordGenerator.lower.contains($0) })
            XCTAssertTrue(pw.contains { PasswordGenerator.upper.contains($0) })
            XCTAssertTrue(pw.contains { PasswordGenerator.digits.contains($0) })
            XCTAssertTrue(pw.contains { PasswordGenerator.symbols.contains($0) })
            XCTAssertFalse(pw.contains { "lIO01".contains($0) })
        }
        XCTAssertEqual(PasswordGenerator.generate(maxLength: 12).count, 12)
        XCTAssertEqual(PasswordGenerator.generate(maxLength: 0).count, 20, "no maxlength")
        XCTAssertEqual(PasswordGenerator.generate(minLength: 32).count, 32)
        XCTAssertEqual(PasswordGenerator.generate(minLength: 32, maxLength: 24).count, 24)
        XCTAssertNotEqual(PasswordGenerator.generate(), PasswordGenerator.generate())
    }

    // MARK: CSV

    func testImportsEachBrowsersExportByHeader() throws {
        let files: [(String, String)] = [
            ("Chrome", "name,url,username,password,note\nexample.com,https://example.com/login,ada,pw-chrome,\n"),
            ("Apple Passwords", "Title,URL,Username,Password,Notes,OTPAuth\nexample.com (ada),https://example.com/,ada,pw-apple,,\n"),
            ("Firefox", "\"url\",\"username\",\"password\",\"httpRealm\",\"formActionOrigin\",\"guid\",\"timeCreated\",\"timeLastUsed\",\"timePasswordChanged\"\n\"https://example.com\",\"ada\",\"pw-firefox\",,\"https://example.com\",\"{x}\",\"1\",\"2\",\"3\"\n"),
            ("Bitwarden", "folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp\n,,login,Example,,,0,https://example.com,ada,pw-bitwarden,\n,,note,Secret note,text,,0,,,,\n"),
            ("1Password", "Title,Url,Username,Password,OTPAuth,Favorite,Archived,Tags,Notes\nExample,https://example.com,ada,pw-1password,,false,false,,\n"),
        ]
        for (name, text) in files {
            let rows = try PasswordCSV.parse(text).get()
            XCTAssertEqual(rows.count, 1, name)
            XCTAssertEqual(rows.first?.username, "ada", name)
            XCTAssertTrue(rows.first?.password.hasPrefix("pw-") == true, name)
            XCTAssertEqual(PasswordCSV.origin(of: rows.first?.url ?? "")?.description, "https://example.com", name)
        }
    }

    func testCSVQuotingLineBreaksAndBOM() throws {
        let text = "\u{FEFF}name,url,username,password,note\r\n\"Ex, Inc\",https://ex.com,\"ada \"\"the\"\" first\",\"p,w\nx\",\"multi\r\nline\"\r\n"
        let rows = try PasswordCSV.parse(text).get()
        XCTAssertEqual(rows, [PasswordCSV.Row(name: "Ex, Inc", url: "https://ex.com", username: "ada \"the\" first",
                                              password: "p,w\nx", note: "multi\r\nline")])
        let back = try PasswordCSV.parse(PasswordCSV.export(rows)).get()
        XCTAssertEqual(back, rows, "export reads back the same")
    }

    func testCSVRejectsFilesWithoutTheColumnsAndSkipsUnusableRows() throws {
        XCTAssertEqual(PasswordCSV.parse(""), .failure(.empty))
        XCTAssertEqual(PasswordCSV.parse("a,b,c\n1,2,3\n"), .failure(.missingColumns))
        let rows = try PasswordCSV.parse("url,username,password\n,ada,nourl\nhttps://x.com,ada,\nhttps://y.com,bo,ok\n").get()
        XCTAssertEqual(rows.map(\.url), ["https://y.com"])
        XCTAssertNil(PasswordCSV.origin(of: "android://abc@com.example"))
        XCTAssertEqual(PasswordCSV.origin(of: "example.com")?.description, "https://example.com")
    }

    // MARK: Store (in memory)

    func testTestsNeverGetTheKeychain() {
        XCTAssertTrue(PasswordStore.isRunningTests)
        XCTAssertTrue(PasswordStore.makeBackend(.personal) is InMemoryPasswordBackend)
        XCTAssertNil(PasswordStore.forProfile(.private))
        XCTAssertNil(PasswordStore.forProfile(.tor))
    }

    func testStoreAddsUpdatesDeletesAndKeepsPasswordsOutOfTheList() throws {
        let store = PasswordStore(profile: .personal, backend: InMemoryPasswordBackend())
        let saved = try XCTUnwrap(store.add(origin: origin("https://example.com"), username: "ada", password: "pw1"))
        XCTAssertEqual(store.logins.map(\.username), ["ada"])
        XCTAssertEqual(store.password(for: saved), "pw1")
        XCTAssertTrue(store.update(saved, username: "ada2", password: "pw2"))
        XCTAssertEqual(store.logins.first?.username, "ada2")
        XCTAssertEqual(store.password(for: saved), "pw2")
        store.noteUsed(saved)
        XCTAssertEqual(store.logins.first?.timesUsed, 1)
        XCTAssertNotNil(store.logins.first?.lastUsed)
        XCTAssertEqual(store.password(for: saved), "pw2", "noting a use keeps the password")
        store.delete(saved)
        XCTAssertTrue(store.logins.isEmpty)
        XCTAssertNil(store.password(for: saved))
    }

    func testImportMergesAndExportIncludesPasswords() throws {
        let store = PasswordStore(profile: .personal, backend: InMemoryPasswordBackend())
        store.add(origin: origin("https://example.com"), username: "ada", password: "old")
        store.add(origin: origin("https://same.com"), username: "bo", password: "same")
        let rows = try PasswordCSV.parse("""
        url,username,password
        https://example.com/login,ada,new
        https://same.com,bo,same
        https://fresh.com,cy,fresh
        android://x@com.app,dee,app
        """).get()
        let summary = store.importRows(rows)
        XCTAssertEqual(summary, PasswordStore.ImportSummary(added: 1, updated: 1, unchanged: 1, skipped: 1))
        XCTAssertEqual(store.logins.count, 3)
        let exported = store.exportRows()
        XCTAssertEqual(Set(exported.map(\.password)), ["new", "same", "fresh"])
        XCTAssertTrue(PasswordCSV.export(exported).hasPrefix("name,url,username,password,note"))
    }

    // MARK: Unlock

    func testUnlockAsksOnceThenLastsAndLocks() {
        let unlock = PasswordUnlock()
        var asked = 0
        var answer = true
        unlock.authenticate = { _, done in asked += 1; done(answer) }
        var results: [Bool] = []
        unlock.unlock(reason: "test") { results.append($0) }
        unlock.unlock(reason: "test") { results.append($0) }
        XCTAssertEqual(results, [true, true])
        XCTAssertEqual(asked, 1, "the second action within the window doesn't ask again")
        XCTAssertFalse(unlock.isUnlocked(now: Date().addingTimeInterval(PasswordUnlock.duration + 1)))
        unlock.lock()
        answer = false
        unlock.unlock(reason: "test") { results.append($0) }
        XCTAssertEqual(results.last, false)
        XCTAssertFalse(unlock.isUnlocked())
    }

    // MARK: Messages

    func testMessagesMustComeFromTheFrameTheyClaim() {
        let page = origin("https://example.com")
        XCTAssertTrue(PasswordForms.accepts(claimed: "https://example.com", frame: page, isMainFrame: true, page: page))
        XCTAssertFalse(PasswordForms.accepts(claimed: "https://bank.com", frame: page, isMainFrame: true, page: page),
                       "a frame can't claim another origin")
        let evil = origin("https://evil.com")
        XCTAssertFalse(PasswordForms.accepts(claimed: "https://evil.com", frame: evil, isMainFrame: false, page: page),
                       "a cross-origin frame is ignored")
        XCTAssertTrue(PasswordForms.accepts(claimed: "https://example.com", frame: page, isMainFrame: false, page: page))
        XCTAssertFalse(PasswordForms.accepts(claimed: "null", frame: nil, isMainFrame: true, page: page))
    }

    func testParsesMessagesAndRejectsJunk() {
        let field = PasswordForms.parse(["type": "field", "origin": "https://a.com", "id": "f1", "kind": "password",
                                         "rect": ["x": 1, "y": 2, "width": 100, "height": 20], "maxLength": 12])
        XCTAssertEqual(field?.origin, "https://a.com")
        XCTAssertEqual(field?.message, .field(.init(id: "f1", kind: .password, rect: CGRect(x: 1, y: 2, width: 100, height: 20), maxLength: 12)))
        XCTAssertEqual(PasswordForms.parse(["type": "pending", "origin": "https://a.com", "username": "ada", "password": "pw",
                                            "previous": "", "kind": "login"])?.message,
                       .pending(username: "ada", password: "pw", previous: "", kind: .login))
        XCTAssertNil(PasswordForms.parse(["type": "pending", "origin": "https://a.com", "password": "", "kind": "login"]))
        XCTAssertNil(PasswordForms.parse(["type": "field", "origin": "https://a.com", "id": "f1", "kind": "card"]))
        XCTAssertNil(PasswordForms.parse(["type": "fill", "origin": "https://a.com"]))
        XCTAssertNil(PasswordForms.parse("nope"))
    }
}
