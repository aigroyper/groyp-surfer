import AppKit
import WebKit
import XCTest
@testable import GroypSurfer

/// The proof that a Tor window's pages really go through Tor: the app's own `TorLauncher` runs the
/// bundled tor (inside the test host's sandbox, as in the app), and a web view on a Tor data store
/// loads check.torproject.org and an onion service.
///
/// Needs the network and takes up to a few minutes, so it runs only when asked:
///   TEST_RUNNER_GROYP_TOR_E2E=1 xcodebuild test … -only-testing:GroypSurferTests/TorWebKitTests
@MainActor
final class TorWebKitTests: XCTestCase {
    private static let onion = URL(string: "http://2gzyxa5ihm7nsggfxnu52rck2vv4rvmdlkiu3zzui5du4xyclen53wid.onion/")!

    override func setUp() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GROYP_TOR_E2E"] == "1",
                          "Set TEST_RUNNER_GROYP_TOR_E2E=1 to run the live Tor checks")
        try XCTSkipUnless(TorLauncher.isAvailable, "This build has no bundled Tor")
    }

    func testWebKitLoadsOnlyThroughTor() async throws {
        let tor = TorLauncher.shared
        tor.stop()
        let store = tor.makeDataStore()
        let config = WebViewFactory.makeConfiguration(dataStore: store)
        let webView = WebViewFactory.makeWebView(configuration: config)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = webView
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        // 1. Fails closed: with tor not running, the store's loads fail instead of going direct.
        let closed = await load(webView, URL(string: "https://check.torproject.org/api/ip")!, timeout: 30)
        XCTAssertNotNil(closed.error, "a Tor store must not load anything while tor isn't running")

        // 2. Start tor the way a Tor window does and wait for it.
        tor.start()
        let deadline = Date().addingTimeInterval(240)
        while !tor.isReady, Date() < deadline {
            if case .failed(let message) = tor.state { XCTFail("Tor failed: \(message)"); return }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTAssertTrue(tor.isReady, "tor didn't finish bootstrapping: \(tor.state)")
        guard tor.isReady else { return }

        // 3. check.torproject.org sees a Tor exit.
        let api = await load(webView, URL(string: "https://check.torproject.org/api/ip")!, timeout: 90)
        XCTAssertNil(api.error)
        let body = try await webView.evaluateJavaScript("document.body.innerText") as? String ?? ""
        let json = try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any]
        XCTAssertEqual(json?["IsTor"] as? Bool, true, "check.torproject.org said: \(body)")

        // 4. An onion address loads. Only tor can resolve it, so WebKit gave tor the host name
        //    (SOCKS v5 with a domain name) instead of looking it up on the Mac.
        let onion = await load(webView, Self.onion, timeout: 120)
        XCTAssertNil(onion.error, "onion load failed: \(String(describing: onion.error))")
        let title = try await webView.evaluateJavaScript("document.title") as? String ?? ""
        XCTAssertTrue(title.localizedCaseInsensitiveContains("Tor"), "onion page title: \(title)")

        // 5. tor warns (WarnUnsafeSocks, on by default) when an application hands it a bare IP
        //    address, which would mean the name was resolved outside Tor. It never did.
        XCTAssertFalse(tor.recentLog.contains { $0.contains("only an IP address") }, tor.recentLog.joined(separator: "\n"))

        // 6. WebRTC is gone in Tor web views.
        let rtc = try await webView.evaluateJavaScript(
            "[typeof RTCPeerConnection, typeof webkitRTCPeerConnection, typeof RTCDataChannel].join(',')") as? String
        XCTAssertEqual(rtc, "undefined,undefined,undefined")

        // 7. Groyp Surfer's own fetches for a Tor window (Copy Image, Save Image) go through tor too.
        let (data, _) = try await tor.makeURLSession().data(from: URL(string: "https://check.torproject.org/api/ip")!)
        let session = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(session?["IsTor"] as? Bool, true)
    }

    // MARK: Helpers

    private final class Waiter: NSObject, WKNavigationDelegate {
        var done: ((Error?) -> Void)?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done?(nil); done = nil }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { done?(error); done = nil }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            done?(error); done = nil
        }
    }

    private struct LoadResult { var error: Error? }

    private func load(_ webView: WKWebView, _ url: URL, timeout: TimeInterval) async -> LoadResult {
        let waiter = Waiter()
        webView.navigationDelegate = waiter
        defer { webView.navigationDelegate = nil }
        return await withCheckedContinuation { continuation in
            var finished = false
            let finish: (Error?) -> Void = { error in
                guard !finished else { return }
                finished = true
                continuation.resume(returning: LoadResult(error: error))
            }
            waiter.done = finish
            webView.load(URLRequest(url: url))
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                webView.stopLoading()
                finish(URLError(.timedOut))
            }
        }
    }
}
