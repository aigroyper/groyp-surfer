import WebKit
import XCTest
@testable import GroypSurfer

/// Per-site JavaScript switch, and screen sharing's prompt answers.
@MainActor
final class SiteJavaScriptTests: XCTestCase {
    func testJavaScriptOnByDefaultAndOffIsRemembered() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("sites-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = SiteSettingsStore(fileURL: file)
        XCTAssertTrue(store.policy(for: "example.com").allowsJavaScript)
        store.setJavaScript(false, host: "www.example.com")
        XCTAssertFalse(store.policy(for: "example.com").allowsJavaScript)
        XCTAssertEqual(store.customizedHosts, ["example.com"])
        XCTAssertFalse(SiteSettingsStore(fileURL: file).policy(for: "example.com").allowsJavaScript, "saved")
        store.setJavaScript(true, host: "example.com")
        XCTAssertTrue(store.customizedHosts.isEmpty, "on is the default and isn't stored")
    }

    func testOldSavedPoliciesStillDecode() throws {
        let old = #"{"camera":"allow","microphone":"ask","popups":"ask","location":"ask","notifications":"ask","zoom":1,"audioMuted":false,"allowHTTP":false}"#
        let policy = try JSONDecoder().decode(SitePolicy.self, from: Data(old.utf8))
        XCTAssertTrue(policy.allowsJavaScript)
        XCTAssertEqual(policy.camera, .allow)
        var off = SitePolicy()
        off.javascript = .deny
        let round = try JSONDecoder().decode(SitePolicy.self, from: JSONEncoder().encode(off))
        XCTAssertFalse(round.allowsJavaScript)
    }

    /// The switch really stops page scripts: the same preference TabWebController sets.
    func testScriptsDontRunWhenOff() async throws {
        for allowed in [true, false] {
            let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
            webView.configuration.defaultWebpagePreferences.allowsContentJavaScript = allowed
            let done = expectation(description: "load")
            let delegate = LoadWaiter { done.fulfill() }
            webView.navigationDelegate = delegate
            webView.loadHTMLString("<p id=p>static</p><script>document.getElementById('p').textContent='ran'</script>", baseURL: nil)
            await fulfillment(of: [done], timeout: 10)
            withExtendedLifetime(delegate) {}
            // An isolated-world read works either way; page scripts don't.
            let text = try await webView.evaluateJavaScript("document.getElementById('p').textContent", in: nil, contentWorld: .defaultClient)
            XCTAssertEqual(text as? String, allowed ? "ran" : "static")
        }
    }

    func testScreenShareAnswers() {
        XCTAssertEqual(ScreenSharing.options.count, 3)
        XCTAssertEqual(ScreenSharing.decision(forOption: 0), .deny)
        XCTAssertEqual(ScreenSharing.decision(forOption: 1), .screen)
        XCTAssertEqual(ScreenSharing.decision(forOption: 2), .window)
        XCTAssertEqual(ScreenSharing.decision(forOption: 99), .deny)
        XCTAssertTrue(ScreenSharing.message(systemAudio: true).contains("sound"))
    }

    func testScreenCaptureTurnedOnAndDelegateAnswers() throws {
        let config = WebViewFactory.makeConfiguration()
        let getter = NSSelectorFromString("_screenCaptureEnabled")
        try XCTSkipUnless(config.preferences.responds(to: getter))
        XCTAssertEqual(config.preferences.value(forKey: "_screenCaptureEnabled") as? Bool, true)
        let controller = TabWebController(host: nil)
        let selector = NSSelectorFromString("_webView:requestDisplayCapturePermissionForOrigin:initiatedByFrame:withSystemAudio:decisionHandler:")
        XCTAssertTrue(controller.responds(to: selector), "WebKit refuses getDisplayMedia without this method")
        XCTAssertTrue(controller.responds(to: NSSelectorFromString("_webView:mediaCaptureStateDidChange:")))
        let webView = WKWebView(frame: .zero, configuration: config)
        XCTAssertEqual(ScreenSharing.state(of: webView), 0)
        XCTAssertFalse(ScreenSharing.isSharing(webView))
    }
}

private final class LoadWaiter: NSObject, WKNavigationDelegate {
    let done: () -> Void
    init(_ done: @escaping () -> Void) { self.done = done }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done() }
}
