import XCTest
@testable import Parallax

final class PasswordAssistTests: XCTestCase {
    private func url(_ s: String) -> URL { URL(string: s)! }

    func testSearchTermStripsWwwAndLowercases() {
        XCTAssertEqual(PasswordAssist.searchTerm(for: url("https://www.Amazon.com/ap/signin?x=1")), "amazon.com")
        XCTAssertEqual(PasswordAssist.searchTerm(for: url("https://accounts.google.com/")), "accounts.google.com")
        XCTAssertEqual(PasswordAssist.searchTerm(for: url("http://localhost:3000/login")), "localhost")
        XCTAssertEqual(PasswordAssist.searchTerm(for: url("https://www./")), "www.")
    }

    func testSearchTermNilForNonWebPages() {
        XCTAssertNil(PasswordAssist.searchTerm(for: nil))
        XCTAssertNil(PasswordAssist.searchTerm(for: url("about:blank")))
        XCTAssertNil(PasswordAssist.searchTerm(for: url("file:///etc/passwd")))
        XCTAssertNil(PasswordAssist.searchTerm(for: url("mailto:a@b.com")))
    }

    func testFillAllowedOnlyOnHttpsOrLocalHttp() {
        XCTAssertNil(PasswordAssist.pageAllowsFill(url("https://x.com/login")))
        XCTAssertNil(PasswordAssist.pageAllowsFill(url("http://localhost:8080/")))
        XCTAssertNil(PasswordAssist.pageAllowsFill(url("http://app.localhost/")))
        XCTAssertNil(PasswordAssist.pageAllowsFill(url("http://127.0.0.1/")))
        XCTAssertNil(PasswordAssist.pageAllowsFill(url("http://[::1]:3000/")))
        XCTAssertEqual(PasswordAssist.pageAllowsFill(url("http://example.com/login")), .insecurePage)
        XCTAssertEqual(PasswordAssist.pageAllowsFill(url("http://192.168.1.5/")), .insecurePage)
        XCTAssertEqual(PasswordAssist.pageAllowsFill(nil), .notAWebPage)
        XCTAssertEqual(PasswordAssist.pageAllowsFill(url("about:blank")), .notAWebPage)
        XCTAssertEqual(PasswordAssist.pageAllowsFill(url("data:text/html,hi")), .notAWebPage)
    }

    func testClipboardCredentialValidation() {
        XCTAssertEqual(try PasswordAssist.credential(fromClipboard: "  hunter2!  \n").get(), "hunter2!")
        XCTAssertEqual(try PasswordAssist.credential(fromClipboard: "me@example.com").get(), "me@example.com")
        XCTAssertEqual(try PasswordAssist.credential(fromClipboard: "pass with spaces").get(), "pass with spaces")
        XCTAssertEqual(try PasswordAssist.credential(fromClipboard: "Pässwörd🔑").get(), "Pässwörd🔑")
        XCTAssertThrowsError(try PasswordAssist.credential(fromClipboard: nil).get())
        XCTAssertThrowsError(try PasswordAssist.credential(fromClipboard: "   \n").get())
        XCTAssertThrowsError(try PasswordAssist.credential(fromClipboard: "line one\nline two").get())
        XCTAssertThrowsError(try PasswordAssist.credential(fromClipboard: String(repeating: "a", count: 513)).get())
        XCTAssertNoThrow(try PasswordAssist.credential(fromClipboard: String(repeating: "a", count: 512)).get())
    }
}
