import AppKit
import WebKit
import XCTest
@testable import GroypSurfer

/// Element fullscreen moves the WKWebView out of this host. These tests cover the layout
/// contract that keeps that move from collapsing the page, and the restore after it returns.
@MainActor
final class WebHostFullscreenTests: XCTestCase {
    func testAttachedWebViewUsesFrameLayoutWithoutHostConstraints() {
        let host = WebHostView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
        let webView = WebViewFactory.makeWebView(configuration: nil)
        host.attach(webView)
        let constraint = webView.topAnchor.constraint(equalTo: host.topAnchor)
        constraint.isActive = true
        webView.translatesAutoresizingMaskIntoConstraints = false

        host.attach(webView)

        XCTAssertEqual(webView.superview, host)
        XCTAssertTrue(webView.translatesAutoresizingMaskIntoConstraints)
        XCTAssertEqual(webView.autoresizingMask, [.width, .height])
        XCTAssertFalse(constraint.isActive)
        XCTAssertTrue(host.constraints.filter {
            ($0.firstItem as AnyObject?) === webView || ($0.secondItem as AnyObject?) === webView
        }.isEmpty)
        XCTAssertEqual(webView.frame, host.bounds)
    }

    func testOrphanedWebViewIsRestoredOnTheNextTurn() {
        let host = WebHostView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
        let webView = WebViewFactory.makeWebView(configuration: nil)
        host.attach(webView)
        webView.removeFromSuperview()

        host.attach(webView)
        XCTAssertNil(webView.superview, "A synchronous re-add during WebKit's removeFromSuperview cancels fullscreen")

        let restored = expectation(description: "web view restored")
        DispatchQueue.main.async {
            XCTAssertEqual(webView.superview, host)
            XCTAssertEqual(webView.frame, host.bounds)
            restored.fulfill()
        }
        wait(for: [restored], timeout: 1)
    }

    func testWebViewLivingInAnotherViewIsNotStolen() {
        let host = WebHostView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
        let webView = WebViewFactory.makeWebView(configuration: nil)
        host.attach(webView)
        let fullscreenWindow = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        fullscreenWindow.addSubview(webView)

        host.attach(webView)
        let settled = expectation(description: "left in the other view")
        DispatchQueue.main.async {
            XCTAssertEqual(webView.superview, fullscreenWindow)
            settled.fulfill()
        }
        wait(for: [settled], timeout: 1)
    }

    func testPlaceholderFillsTheHost() {
        let host = WebHostView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        let placeholder = NSView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        host.addSubview(placeholder)
        host.setFrameSize(NSSize(width: 640, height: 480))
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(placeholder.frame, host.bounds)
        XCTAssertEqual(placeholder.autoresizingMask, [.width, .height])
    }
}
