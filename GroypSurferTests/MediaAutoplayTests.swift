import AppKit
import WebKit
import XCTest
@testable import GroypSurfer

@MainActor
final class MediaAutoplayTests: XCTestCase {
    func testAllowPolicyIsTheWebKitAllowValue() {
        let preferences = WKWebpagePreferences()
        XCTAssertEqual(policy(preferences), 0)
        MediaAutoplay.allowAudiblePlayback(preferences)
        XCTAssertEqual(policy(preferences), MediaAutoplay.allowPolicy)
    }

    func testEveryWebViewAllowsAudiblePlayback() {
        let made = WebViewFactory.makeConfiguration()
        XCTAssertEqual(policy(made.defaultWebpagePreferences), MediaAutoplay.allowPolicy)
        XCTAssertEqual(made.mediaTypesRequiringUserActionForPlayback, [])

        let popupConfig = WKWebViewConfiguration()
        XCTAssertEqual(policy(popupConfig.defaultWebpagePreferences), 0)
        let popup = WebViewFactory.makeWebView(configuration: popupConfig)
        XCTAssertEqual(policy(popup.configuration.defaultWebpagePreferences), MediaAutoplay.allowPolicy)
        XCTAssertEqual(popup.configuration.mediaTypesRequiringUserActionForPlayback, [])
    }

    /// Opening a page and calling play() with sound must succeed with no click on that document.
    func testAudiblePlaybackDoesNotWaitForAClick() async throws {
        let result = try await playResult(html: audibleHTML(), allow: true)
        XCTAssertEqual(result, "ok")
    }

    private func audibleHTML() -> String {
        // 8 kHz mono 16-bit silence.
        let silent = "data:audio/wav;base64,\(silentWAVBase64())"
        return """
        <!doctype html><meta charset="utf-8"><body>
        <audio id="a" src="\(silent)"></audio>
        <script>
          window.__r = "boot";
          const a = document.getElementById("a");
          a.muted = false;
          a.volume = 1;
          setTimeout(() => { if (window.__r === "boot") window.__r = "timeout"; }, 1500);
          a.play().then(() => { window.__r = "ok"; }).catch((e) => { window.__r = e.name; });
        </script>
        </body>
        """
    }

    private func silentWAVBase64() -> String {
        var bytes = [UInt8]()
        func append(_ s: String) { bytes.append(contentsOf: s.utf8) }
        func append32(_ v: UInt32) { bytes.append(contentsOf: withUnsafeBytes(of: v.littleEndian) { Array($0) }) }
        func append16(_ v: UInt16) { bytes.append(contentsOf: withUnsafeBytes(of: v.littleEndian) { Array($0) }) }
        let sampleCount = 16
        let dataBytes = sampleCount * 2
        append("RIFF")
        append32(UInt32(36 + dataBytes))
        append("WAVE")
        append("fmt ")
        append32(16)
        append16(1)
        append16(1)
        append32(8000)
        append32(16000)
        append16(2)
        append16(16)
        append("data")
        append32(UInt32(dataBytes))
        bytes.append(contentsOf: repeatElement(0, count: dataBytes))
        return Data(bytes).base64EncodedString()
    }

    private func playResult(html: String, allow: Bool) async throws -> String {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        if allow { MediaAutoplay.allowAudiblePlayback(configuration) }
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 480, height: 320), configuration: configuration)
        let window = NSWindow(contentRect: webView.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = webView
        window.orderBack(nil)
        webView.loadHTMLString(html, baseURL: URL(string: "https://example.test/watch"))
        var recorded = ""
        for _ in 0..<40 {
            let value = try? await webView.evaluateJavaScript("window.__r || ''") as? String
            recorded = value ?? ""
            if recorded == "ok" || recorded == "NotAllowedError" || recorded == "NotSupportedError" || recorded == "timeout" {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        return recorded
    }

    private func policy(_ preferences: WKWebpagePreferences) -> Int {
        (preferences.value(forKey: "_autoplayPolicy") as? NSNumber)?.intValue ?? -1
    }
}
