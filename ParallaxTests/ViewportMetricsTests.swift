import WebKit
import XCTest
@testable import Parallax

@MainActor
final class ViewportMetricsTests: XCTestCase {
    func testScriptIsDocumentStartInThePageWorld() {
        let script = ViewportMetrics.pageScript
        XCTAssertEqual(script.source, ViewportMetrics.pageSource)
        XCTAssertEqual(script.injectionTime, .atDocumentStart)
        XCTAssertTrue(script.isForMainFrameOnly)
        XCTAssertFalse(ViewportMetrics.pageSource.contains("window.parallax"))
    }

    /// A page script that runs Rumble's width check must see a positive outer width.
    func testZeroOuterWidthFallsBackBeforePageScripts() async throws {
        let defaults = UserDefaults(suiteName: "parallax.tests.viewport.\(UUID().uuidString)")!
        let settings = BrowserSettings(defaults: defaults)
        settings.blockYouTubeAds = false
        settings.blockPrimeVideoAds = false
        settings.offerToSavePasswords = false
        settings.suggestSavedLogins = false
        let store = TabStore(session: nil, prompter: ScriptedPrompter(), restore: false, settings: settings, passwords: .inMemory())
        let webView = store.tabs[0].webView
        webView.frame = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let html = """
        <!doctype html><meta charset="utf-8">
        <script>
          window.__outer = window.outerWidth;
          window.__inner = window.innerWidth;
          window.__height = window.outerHeight;
          window.__min = Math.min(window.innerWidth, window.outerWidth);
        </script>
        """
        webView.loadHTMLString(html, baseURL: URL(string: "https://example.test/"))
        var recorded: String?
        for _ in 0..<100 {
            recorded = try? await webView.evaluateJavaScript(
                "window.__outer == null ? '' : [window.__outer, window.__inner, window.__height, window.__min, window.innerHeight].join(',')"
            ) as? String
            if let recorded, !recorded.isEmpty { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let parts = (recorded ?? "").split(separator: ",").map { Double($0) ?? -1 }
        XCTAssertEqual(parts.count, 5, recorded ?? "page script did not run")
        let outer = parts[0], inner = parts[1], height = parts[2], minWidth = parts[3], liveInnerHeight = parts[4]
        XCTAssertGreaterThan(inner, 0, "web view reported no inner width")
        XCTAssertEqual(outer, inner)
        XCTAssertEqual(minWidth, inner)
        XCTAssertEqual(height, liveInnerHeight)
        XCTAssertGreaterThan(height, 0)
    }
}
