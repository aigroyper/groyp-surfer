import XCTest
@testable import GroypSurfer

/// Block dangerous sites (WebKit/DangerousSites.swift): list parsing, host matching and the
/// Visit anyway bypass.
@MainActor
final class DangerousSitesTests: XCTestCase {
    private let sample = """
        # Title: Phishing Domains Blocklist
        # Updated: 2026-12-15T00:00:00Z
        ! another comment style
        evil.example
        Login-Bank.Example.NET
          spaced.example  \r
        1.117.74.144
        0002985647.weebly.com

        """

    func testParsesHostsAndSkipsComments() {
        let hosts = DangerousSites.parse(sample)
        XCTAssertEqual(hosts, ["evil.example", "login-bank.example.net", "spaced.example", "1.117.74.144", "0002985647.weebly.com"])
    }

    func testMatchesHostAndSubdomainsOnly() {
        let hosts = DangerousSites.parse(sample)
        // The listed host and anything under it.
        XCTAssertTrue(DangerousSites.isListed("evil.example", in: hosts))
        XCTAssertTrue(DangerousSites.isListed("www.evil.example", in: hosts))
        XCTAssertTrue(DangerousSites.isListed("a.b.c.EVIL.example.", in: hosts))
        XCTAssertTrue(DangerousSites.isListed("login-bank.example.net", in: hosts))
        XCTAssertTrue(DangerousSites.isListed("1.117.74.144", in: hosts))
        XCTAssertTrue(DangerousSites.isListed("x.0002985647.weebly.com", in: hosts))
        // Near misses don't.
        XCTAssertFalse(DangerousSites.isListed("notevil.example", in: hosts))
        XCTAssertFalse(DangerousSites.isListed("evil.example.com", in: hosts))
        XCTAssertFalse(DangerousSites.isListed("evil-example", in: hosts))
        XCTAssertFalse(DangerousSites.isListed("example.net", in: hosts))
        XCTAssertFalse(DangerousSites.isListed("bank.example.net", in: hosts))
        XCTAssertFalse(DangerousSites.isListed("weebly.com", in: hosts))
        XCTAssertFalse(DangerousSites.isListed("other.weebly.com", in: hosts))
        XCTAssertFalse(DangerousSites.isListed("", in: hosts))
    }

    func testBareTopLevelDomainNeverMatches() {
        // Even a list that wrongly names a TLD doesn't block every site under it.
        let hosts: Set<String> = ["com", "example.com"]
        XCTAssertFalse(DangerousSites.isListed("google.com", in: hosts))
        XCTAssertTrue(DangerousSites.isListed("www.example.com", in: hosts))
    }

    func testPhishingIsReportedBeforeMalware() {
        let lists: [SiteDanger: Set<String>] = [.phishing: ["both.example", "phish.example"], .malware: ["both.example", "mal.example"]]
        XCTAssertEqual(DangerousSites.danger(of: "both.example", in: lists), .phishing)
        XCTAssertEqual(DangerousSites.danger(of: "cdn.mal.example", in: lists), .malware)
        XCTAssertNil(DangerousSites.danger(of: "fine.example", in: lists))
    }

    func testBypassIsPerProfileAndHost() {
        let sites = DangerousSites(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        XCTAssertEqual(DangerousSites.bypassKey("WWW.Evil.Example", .personal), "personal www.evil.example")
        XCTAssertNotEqual(DangerousSites.bypassKey("evil.example", .personal), DangerousSites.bypassKey("evil.example", .work))
        sites.useLists([.malware: ["evil.example"]])
        let page = URL(string: "https://www.evil.example/download")!
        XCTAssertEqual(sites.danger(for: page, profile: .personal), .malware)
        XCTAssertNil(sites.danger(for: URL(string: "groyp://settings")!, profile: .personal))
        sites.bypass("www.evil.example", profile: .personal)
        XCTAssertNil(sites.danger(for: page, profile: .personal))
        // Only that host, and only in that profile.
        XCTAssertEqual(sites.danger(for: URL(string: "https://evil.example/")!, profile: .personal), .malware)
        XCTAssertEqual(sites.danger(for: page, profile: .work), .malware)
    }

    func testDangerousSiteErrorPage() {
        let url = URL(string: "https://login.evil.example/verify")!
        let phishing = PageLoadError.dangerousSite(.phishing, url: url)
        XCTAssertEqual(phishing.danger, .phishing)
        XCTAssertFalse(phishing.canRetry)
        XCTAssertTrue(phishing.isSecurityError)
        XCTAssertEqual(phishing.failingURL, url)
        XCTAssertTrue(phishing.message.contains("login.evil.example"))
        XCTAssertTrue(phishing.message.contains("phishing"))
        XCTAssertTrue(PageLoadError.dangerousSite(.malware, url: url).message.contains("malware"))
    }

    /// Downloads the two real lists and parses them. Skipped when offline.
    func testRealListsDownloadAndParse() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("DangerousSitesTest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        for source in DangerousSites.sources {
            guard let hosts = await DangerousSites.download(source, into: directory) else {
                throw XCTSkip("Couldn’t download \(source.url.absoluteString)")
            }
            print("DangerousSites: \(source.file) has \(hosts.count) hosts")
            XCTAssertGreaterThan(hosts.count, 100, source.file)
            XCTAssertFalse(hosts.contains { $0.hasPrefix("#") || $0.contains(" ") }, source.file)
            XCTAssertFalse(hosts.contains("com"), source.file)
            let saved = try String(contentsOf: directory.appendingPathComponent(source.file), encoding: .utf8)
            XCTAssertEqual(DangerousSites.parse(saved), hosts)
            // A listed host is found, and so is a subdomain of it.
            if let listed = hosts.first(where: { !RegistrableDomain.isIPAddress($0) }) {
                XCTAssertTrue(DangerousSites.isListed("deep.sub." + listed, in: hosts))
            }
        }
    }
}
