import XCTest
@testable import GroypSurfer

final class ExtensionLibraryTests: XCTestCase {
    private var temp: URL!

    override func setUpWithError() throws {
        temp = FileManager.default.temporaryDirectory.appendingPathComponent("ext-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: temp)
    }

    func testManifestRootAtTopOrOneFolderDown() throws {
        let top = temp.appendingPathComponent("top", isDirectory: true)
        try FileManager.default.createDirectory(at: top, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: top.appendingPathComponent("manifest.json"))
        XCTAssertEqual(ExtensionLibrary.manifestRoot(in: top)?.standardizedFileURL, top.standardizedFileURL)

        // A zip that wraps the extension in one folder (and macOS's __MACOSX folder).
        let wrapped = temp.appendingPathComponent("wrapped", isDirectory: true)
        let inner = wrapped.appendingPathComponent("my-ext", isDirectory: true)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: wrapped.appendingPathComponent("__MACOSX"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: inner.appendingPathComponent("manifest.json"))
        XCTAssertEqual(ExtensionLibrary.manifestRoot(in: wrapped)?.standardizedFileURL, inner.standardizedFileURL)

        let empty = temp.appendingPathComponent("empty", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        XCTAssertNil(ExtensionLibrary.manifestRoot(in: empty))
    }

    func testFindsSafariWebExtensionsInApps() throws {
        let app = temp.appendingPathComponent("Vault.app", isDirectory: true)
        func appex(_ name: String, point: String) throws {
            let contents = app.appendingPathComponent("Contents/PlugIns/\(name).appex/Contents", isDirectory: true)
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            let plist: NSDictionary = ["NSExtension": ["NSExtensionPointIdentifier": point]]
            XCTAssertTrue(plist.write(to: contents.appendingPathComponent("Info.plist"), atomically: true))
        }
        try appex("Vault Extension", point: ExtensionLibrary.safariExtensionPoint)
        try appex("Vault Widget", point: "com.apple.widgetkit-extension")

        let found = ExtensionLibrary.safariExtensionBundles(in: [temp])
        XCTAssertEqual(found.map(\.lastPathComponent), ["Vault Extension.appex"])
        XCTAssertEqual(ExtensionLibrary.containingApp(of: found[0])?.lastPathComponent, "Vault.app")
    }

    func testPlainLanguageAccess() {
        XCTAssertEqual(ExtensionLibrary.describe(pattern: "<all_urls>"), "All websites")
        XCTAssertEqual(ExtensionLibrary.describe(pattern: "*://*/*"), "All websites")
        XCTAssertEqual(ExtensionLibrary.describe(pattern: "https://*.example.com/*"), "example.com")
        XCTAssertEqual(ExtensionLibrary.siteSummary(["https://a.com/*", "*://*/*"]), "Read and change data on all websites")
        XCTAssertEqual(ExtensionLibrary.siteSummary(["https://a.com/*", "https://b.com/*"]), "Read and change data on a.com, b.com")
        XCTAssertNil(ExtensionLibrary.siteSummary([]))
        XCTAssertEqual(ExtensionLibrary.describe(permission: "tabs"), "Read your browsing history")
        XCTAssertEqual(ExtensionLibrary.describe(permission: "somethingNew"), "somethingNew")
    }

    func testRecordRoundTrips() throws {
        var record = ExtensionRecord(id: "x", source: .folder, path: "/tmp/x")
        record.origin = "/Users/me/ext"
        record.grantedPatterns = ["<all_urls>"]
        let data = try JSONEncoder().encode([record])
        XCTAssertEqual(try JSONDecoder().decode([ExtensionRecord].self, from: data), [record])
    }
}
