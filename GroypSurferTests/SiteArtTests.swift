import XCTest
@testable import GroypSurfer

final class SiteArtTests: XCTestCase {
    private let base = URL(string: "https://example.com/start")!

    func testParsesShareImageIconsAndThemeColor() {
        let html = """
        <html><head>
        <meta name="twitter:image" content="https://cdn.example.com/tw.png">
        <meta property='og:image' content="/og.jpg?a=1&amp;b=2">
        <meta name="theme-color" content="#0af" media="(prefers-color-scheme: light)">
        <meta name="theme-color" content="#000000">
        <link rel="icon" href="/favicon-32.png" sizes="32x32">
        <link rel="mask-icon" href="/mask.svg">
        <link rel="icon" type="image/svg+xml" href="/icon.svg">
        <link rel="apple-touch-icon" href="/touch.png">
        <link rel="icon" href="/big.png" sizes="192x192">
        </head><body><meta property="og:image" content="/late.jpg"></body></html>
        """
        let m = SiteMetadata.parse(html: html, base: base)
        XCTAssertEqual(m.images.map(\.absoluteString),
                       ["https://example.com/og.jpg?a=1&b=2", "https://cdn.example.com/tw.png"])
        XCTAssertEqual(m.icons.map(\.path), ["/big.png", "/touch.png", "/favicon-32.png"])
        XCTAssertEqual(m.themeColor, RGBA(0x00AAFF))
    }

    func testIgnoresNonWebSchemes() {
        let html = #"<meta property="og:image" content="file:///etc/passwd"><link rel=icon href="javascript:alert(1)">"#
        let m = SiteMetadata.parse(html: html, base: base)
        XCTAssertTrue(m.images.isEmpty)
        XCTAssertTrue(m.icons.isEmpty)
    }

    func testColorParsing() {
        XCTAssertEqual(SiteMetadata.color("rgb(255, 0, 0)"), RGBA(0xFF0000))
        XCTAssertEqual(SiteMetadata.color("#FFF"), RGBA(0xFFFFFF))
        XCTAssertNil(SiteMetadata.color("red"))
    }

    func testKeyIgnoresFragmentAndHostCase() {
        XCTAssertEqual(SiteArtStore.key(for: URL(string: "https://YouTube.com/#x")!),
                       SiteArtStore.key(for: URL(string: "https://youtube.com/")!))
        XCTAssertNotEqual(SiteArtStore.key(for: URL(string: "https://rumble.com/a")!),
                          SiteArtStore.key(for: URL(string: "https://rumble.com/b")!))
    }

    func testSaveRoundTripsBrandAndDropsMissingImages() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let rec = SiteArtStore.save(.init(hero: nil, icon: nil, brand: RGBA(0x1DB954)), key: "k", in: dir)
        XCTAssertEqual(rec.brand, "#1DB954")
        XCTAssertFalse(rec.hasHero)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("k.json").path))
    }
}
