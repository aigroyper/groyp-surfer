import XCTest
import WebKit
@testable import GroypSurfer

/// Policy helpers added with the WebKit/core hardening pass.
final class CorePolicyTests: XCTestCase {
    // MARK: Lookalike hosts

    func testAllCyrillicLatinLookalikeLabelIsPunycode() {
        // "аррӏе" is Cyrillic а р р ӏ е, which reads as "apple".
        let host = "\u{0430}\u{0440}\u{0440}\u{04CF}\u{0435}.com"
        XCTAssertTrue(HostDisplay.labelIsLatinLookalike("\u{0430}\u{0440}\u{0440}\u{04CF}\u{0435}"))
        XCTAssertTrue(HostDisplay.shouldShowPunycode(host))
        XCTAssertTrue(HostDisplay.string(for: URL(string: "https://\(host)/")!).contains("xn--"))
    }

    func testOrdinaryNonLatinNamesStayUnicode() {
        // Russian, Greek and Japanese names with letters that don't pass for Latin stay readable.
        XCTAssertFalse(HostDisplay.shouldShowPunycode("пример.рф"))
        XCTAssertFalse(HostDisplay.shouldShowPunycode("παράδειγμα.gr"))
        XCTAssertFalse(HostDisplay.shouldShowPunycode("日本.jp"))
        XCTAssertFalse(HostDisplay.shouldShowPunycode("münchen.de"))
        XCTAssertFalse(HostDisplay.labelIsLatinLookalike("example"))
        XCTAssertFalse(HostDisplay.labelIsLatinLookalike("123-456"))
    }

    // MARK: Local network hosts

    func testLocalNetworkHosts() {
        for host in ["localhost", "printer.local", "127.0.0.1", "10.0.0.5", "192.168.1.1",
                     "172.16.0.1", "172.31.255.255", "169.254.1.1", "[::1]", "fd00::1"] {
            XCTAssertTrue(NavigationPolicy.isLocalNetworkHost(host), host)
        }
        for host in ["example.com", "8.8.8.8", "172.32.0.1", "1.2.3.4", "2001:4860::8888"] {
            XCTAssertFalse(NavigationPolicy.isLocalNetworkHost(host), host)
        }
    }

    func testFaviconFetchStaysOffTheLANForPublicPages() {
        let lan = URL(string: "http://192.168.1.1/icon.png")!
        XCTAssertFalse(FaviconLoader.mayFetch(lan, forPageHost: "example.com"))
        XCTAssertTrue(FaviconLoader.mayFetch(lan, forPageHost: "192.168.1.1"))
        XCTAssertTrue(FaviconLoader.mayFetch(URL(string: "https://cdn.example.com/i.png")!, forPageHost: "example.com"))
        XCTAssertTrue(FaviconLoader.mayFetch(URL(string: "data:image/png;base64,AA==")!, forPageHost: "example.com"))
        XCTAssertFalse(FaviconLoader.mayFetch(URL(string: "file:///etc/hosts")!, forPageHost: "example.com"))
        XCTAssertFalse(FaviconLoader.mayFetch(URL(string: "ftp://example.com/i.ico")!, forPageHost: "example.com"))
    }

    /// grok.com lists an SVG first and has no /favicon.ico: its ICO and PNGs must still be tried.
    func testDeclaredIconsSkipSVGAndPreferSmallIcons() {
        let grok = [
            ["https://grok.com/images/favicon.svg", "icon", "image/svg+xml", ""],
            ["https://grok.com/images/favicon.ico", "icon", "image/x-icon", ""],
            ["https://grok.com/images/apple-touch-icon.png", "apple-touch-icon", "", "180x180"],
            ["https://grok.com/images/android-chrome-192x192.png", "icon", "image/png", "192x192"],
            ["https://grok.com/images/android-chrome-512x512.png", "icon", "image/png", "512x512"],
        ]
        XCTAssertEqual(FaviconLoader.declaredIcons(grok, pageHost: "grok.com").map(\.lastPathComponent),
                       ["favicon.ico", "android-chrome-192x192.png", "android-chrome-512x512.png"])

        let mixed = [
            ["https://a.com/mask.svg", "mask-icon", "", ""],
            ["https://a.com/logo.svg", "icon", "", ""],
            ["data:image/svg+xml,<svg/>", "icon", "", ""],
            ["https://a.com/touch.png", "apple-touch-icon", "", "180x180"],
            ["https://a.com/16.png", "icon", "image/png", "16x16"],
            ["https://a.com/32.png", "shortcut icon", "image/png", "32x32"],
            ["http://192.168.1.1/lan.png", "icon", "", ""],
            ["https://a.com/32.png", "icon", "", "32x32"],
        ]
        XCTAssertEqual(FaviconLoader.declaredIcons(mixed, pageHost: "a.com").map(\.lastPathComponent),
                       ["32.png", "16.png", "touch.png"])
        XCTAssertEqual(FaviconLoader.declaredIcons([["bad"]], pageHost: "a.com"), [])
    }

    // MARK: Downloads

    func testMoreDangerousDownloadTypes() {
        for name in ["App.zip", "disk.iso", "boot.img", "tool.xip", "x.mobileconfig", "link.webloc",
                     "run.scpt", "go.applescript", "a.workflow", "lib.jar", "s.py", "pic.svg", "page.xhtml"] {
            XCTAssertTrue(DownloadSafety.isDangerous(filename: name), name)
        }
        XCTAssertFalse(DownloadSafety.isDangerous(filename: "photo.jpg"))
        XCTAssertFalse(DownloadSafety.isDangerous(filename: "notes.pdf"))
    }

    func testSafeFilenameStripsPathsAndBoundsLength() {
        XCTAssertEqual(DownloadSafety.safeFilename("../../etc/passwd"), "_.._etc_passwd")
        XCTAssertEqual(DownloadSafety.safeFilename(".hidden"), "hidden")
        XCTAssertEqual(DownloadSafety.safeFilename("a\nb:c.png"), "a_b_c.png")
        XCTAssertEqual(DownloadSafety.safeFilename("   "), "download")
        let long = String(repeating: "x", count: 400) + ".png"
        let safe = DownloadSafety.safeFilename(long)
        XCTAssertEqual(safe.count, DownloadSafety.maxFilenameLength)
        XCTAssertTrue(safe.hasSuffix(".png"))
        XCTAssertEqual(PageImage.filename(for: URL(string: "https://x.com/a/..%2Fevil.svg")!).contains("/"), false)
    }

    // MARK: Content rules

    @MainActor
    func testContentRuleListsAreValidJSONWithEscapedDots() throws {
        for json in [WebAdBlock.rulesJSON, YouTubeAdBlock.rulesJSON, PrimeVideoAdBlock.rulesJSON] {
            let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
            XCTAssertFalse(rules.isEmpty)
        }
        XCTAssertTrue(YouTubeAdBlock.rulesJSON.contains(#"doubleclick\\.net"#))
        XCTAssertTrue(PrimeVideoAdBlock.rulesJSON.contains(#"amazon\\.[^\/]+\/gp\/video"#)
                      || PrimeVideoAdBlock.rulesJSON.contains(#"amazon\\.[^/]+/gp/video"#))
        XCTAssertEqual(WebAdBlock.ruleIdentifier, "parallax.trackers")
        XCTAssertEqual(ContentRules.literal("a.b.c"), #"a\.b\.c"#)
    }

    @MainActor
    func testEveryContentRuleListCompiles() async throws {
        let store = try XCTUnwrap(WKContentRuleListStore.default())
        for (name, json) in [("trackers", WebAdBlock.rulesJSON), ("youtube", YouTubeAdBlock.rulesJSON),
                             ("prime", PrimeVideoAdBlock.rulesJSON)] {
            let id = "groyp.test.\(name).\(UUID().uuidString)"
            let error: String? = await withCheckedContinuation { cont in
                store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: json) { list, error in
                    cont.resume(returning: list == nil ? (error.map { String(describing: $0) } ?? "no list") : nil)
                }
            }
            XCTAssertNil(error, name)
            store.removeContentRuleList(forIdentifier: id) { _ in }
        }
    }

    func testTrackerFilterIsAnchoredToTheHost() throws {
        let regex = try NSRegularExpression(pattern: WebAdBlock.filter(for: "doubleclick.net"))
        func hits(_ url: String) -> Bool {
            regex.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)) != nil
        }
        XCTAssertTrue(hits("https://doubleclick.net/ad.js"))
        XCTAssertTrue(hits("https://stats.g.doubleclick.net/x"))
        XCTAssertTrue(hits("http://doubleclick.net:8080/x"))
        XCTAssertFalse(hits("https://doubleclick.net.evil.com/x"))
        XCTAssertFalse(hits("https://notdoubleclick.net/x"))
        XCTAssertFalse(hits("https://example.com/?u=https://doubleclick.net/"))
        XCTAssertFalse(WebAdBlock.filter(for: "doubleclick.net").contains("|"))
    }

    // MARK: Session blobs

    func testInteractionBlobOnlyDecodesData() throws {
        let good = try NSKeyedArchiver.archivedData(withRootObject: NSData(data: Data([1, 2, 3])), requiringSecureCoding: true)
        XCTAssertEqual(InteractionArchive.decode(good) as Data?, Data([1, 2, 3]))
        let other = try NSKeyedArchiver.archivedData(withRootObject: NSArray(array: ["x"]), requiringSecureCoding: true)
        XCTAssertNil(InteractionArchive.decode(other))
        XCTAssertNil(InteractionArchive.decode(Data("not an archive".utf8)))
        XCTAssertNil(InteractionArchive.decode(Data(count: InteractionArchive.maxBytes + 1)))
    }

    // MARK: Vault clean-up

    @MainActor
    func testVaultRemovalRunsOnce() {
        let defaults = UserDefaults(suiteName: "groyp.vault.\(UUID().uuidString)")!
        XCTAssertFalse(defaults.bool(forKey: VaultRemoval.doneKey))
        VaultRemoval.removeLeftovers(defaults: defaults)
        XCTAssertTrue(defaults.bool(forKey: VaultRemoval.doneKey))
    }
}
