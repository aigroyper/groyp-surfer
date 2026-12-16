import XCTest
@testable import GroypSurfer

/// The site info button's connection state and permission rows.
final class SiteInfoTests: XCTestCase {
    private func state(_ url: String?, secure: Bool = true, loading: Bool = false, error: Bool = false) -> SiteConnection {
        SiteConnection.of(url: url.flatMap(URL.init(string:)), hasOnlySecureContent: secure,
                          isLoading: loading, securityError: error)
    }

    func testHTTPSWithOnlySecureContentIsSecure() {
        XCTAssertEqual(state("https://example.com/"), .secure)
    }

    func testHTTPSWithMixedContentIsMixed() {
        XCTAssertEqual(state("https://example.com/", secure: false), .mixed)
        XCTAssertTrue(SiteConnection.mixed.isWarning)
    }

    func testLoadingHTTPSPageIsNotFlaggedMixed() {
        XCTAssertEqual(state("https://example.com/", secure: false, loading: true), .secure)
    }

    func testPlainHTTPIsInsecure() {
        XCTAssertEqual(state("http://example.com/"), .insecure)
    }

    func testSecurityErrorWinsOverScheme() {
        XCTAssertEqual(state("https://expired.badssl.com/", error: true), .blocked)
    }

    func testNonWebPagesAreLocal() {
        XCTAssertEqual(state("file:///tmp/a.html"), .local)
        XCTAssertEqual(state(nil), .local)
        XCTAssertFalse(SiteConnection.local.isWarning)
    }

    func testPermissionRowsReadPolicy() {
        var policy = SitePolicy()
        policy.camera = .allow
        policy.popups = .deny
        XCTAssertEqual(SitePermissionRow.camera.choice(in: policy), .allow)
        XCTAssertEqual(SitePermissionRow.popups.choice(in: policy), .deny)
        XCTAssertEqual(SitePermissionRow.location.choice(in: policy), .ask)
    }

    @MainActor
    func testPermissionRowKindsRoundTripThroughStore() {
        let store = SiteSettingsStore()
        for row in SitePermissionRow.allCases {
            store.set(.deny, kind: row.kind, host: "www.example.com")
            XCTAssertEqual(row.choice(in: store.policy(for: "example.com")), .deny, "\(row)")
        }
        for row in SitePermissionRow.allCases { store.set(.ask, kind: row.kind, host: "example.com") }
        XCTAssertTrue(store.customizedHosts.isEmpty)
    }

    func testChoiceLabels() {
        XCTAssertEqual(SiteChoice.ask.label, "Ask")
        XCTAssertEqual(SiteChoice.allow.label, "Allow")
        XCTAssertEqual(SiteChoice.deny.label, "Block")
    }
}
