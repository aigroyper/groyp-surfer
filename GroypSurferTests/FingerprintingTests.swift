import XCTest
import WebKit
@testable import GroypSurfer

/// Settings ▸ Privacy ▸ Protect against fingerprinting.
@MainActor
final class FingerprintingTests: XCTestCase {
    func testOnByDefaultPerProfile() {
        let defaults = UserDefaults(suiteName: "groyp.tests.fp.\(UUID().uuidString)")!
        let settings = BrowserSettings(defaults: defaults)
        XCTAssertTrue(settings.protectFingerprinting)
        settings.protectFingerprinting = false
        XCTAssertFalse(BrowserSettings(defaults: defaults).protectFingerprinting)
        XCTAssertTrue(BrowserSettings.profileKeys.contains(BrowserSettings.Keys.fingerprinting))
    }

    func testSwitchSetsOnlyTheFingerprintingBit() throws {
        try XCTSkipUnless(Fingerprinting.isAvailable, "this WebKit has no fingerprinting switch")
        let preferences = WKWebpagePreferences()
        XCTAssertEqual(Fingerprinting.isOn(preferences), false)
        XCTAssertTrue(Fingerprinting.apply(true, to: preferences))
        XCTAssertEqual(Fingerprinting.isOn(preferences), true)
        Fingerprinting.apply(false, to: preferences)
        XCTAssertEqual(Fingerprinting.isOn(preferences), false)
    }

    func testFontSwitch() throws {
        let preferences = WKPreferences()
        try XCTSkipIf(Fingerprinting.allowsUserInstalledFonts(preferences) == nil)
        Fingerprinting.applyFonts(true, to: preferences)
        XCTAssertEqual(Fingerprinting.allowsUserInstalledFonts(preferences), false)
        Fingerprinting.applyFonts(false, to: preferences)
        XCTAssertEqual(Fingerprinting.allowsUserInstalledFonts(preferences), true)
    }

    private static let probe = """
        <canvas id=c width=220 height=40></canvas><script>
        const x = document.getElementById('c').getContext('2d');
        x.font = '16px Helvetica'; x.fillStyle = '#f60'; x.fillRect(4, 4, 90, 20); x.fillStyle = '#069'; x.fillText('Groyp Surfer probe', 6, 26);
        </script>
        """

    private func readings(_ webView: WKWebView) async throws -> [String: Any] {
        try await webView.callAsyncJavaScript("""
            const c = document.getElementById('c');
            return { a: c.toDataURL(), b: c.toDataURL(), sw: screen.width, sh: screen.height, iw: innerWidth };
            """, contentWorld: .page) as? [String: Any] ?? [:]
    }

    /// A real tab: the page sees noisy canvas readback that is stable within the page, and the
    /// window's width as the screen's. Off, it sees the plain values.
    func testTabPagesAreProtectedAndCanBeTurnedOff() async throws {
        try XCTSkipUnless(Fingerprinting.isAvailable)
        let settings = BrowserSettings(defaults: UserDefaults(suiteName: "groyp.tests.fp.tab.\(UUID().uuidString)")!)
        let store = TabStore(session: nil, prompter: ScriptedPrompter(), restore: false, settings: settings)
        let tab = try XCTUnwrap(store.selectedTab)
        tab.webView.frame = CGRect(x: 0, y: 0, width: 900, height: 600)

        func load() async throws -> [String: Any] {
            tab.webView.loadHTMLString(Self.probe, baseURL: URL(string: "https://fp.example/"))
            for _ in 0..<100 {
                try await Task.sleep(nanoseconds: 50_000_000)
                let ready = try? await tab.webView.callAsyncJavaScript(
                    "return document.readyState === 'complete' && !!document.getElementById('c')", contentWorld: .page) as? Bool
                if ready == true { break }
            }
            return try await readings(tab.webView)
        }

        let on = try await load()
        XCTAssertEqual(on["a"] as? String, on["b"] as? String, "the same canvas reads the same within a page")
        XCTAssertEqual(on["sw"] as? Int, 900, "screen reports the window, not the display")
        XCTAssertEqual(Fingerprinting.allowsUserInstalledFonts(tab.webView.configuration.preferences), false)

        store.settings.protectFingerprinting = false
        let off = try await load()
        XCTAssertNotEqual(off["sw"] as? Int, 900)
        XCTAssertNotEqual(off["a"] as? String, on["a"] as? String, "without noise the canvas reads differently")
        XCTAssertEqual(Fingerprinting.allowsUserInstalledFonts(tab.webView.configuration.preferences), true)
    }
}
