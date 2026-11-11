import AppKit
import SwiftUI
import XCTest
@testable import Parallax

/// The settings close button used to be an overlay on the page scroll view.
/// That scroll view is an AppKit view and took the click, so the button never dismissed settings.
@MainActor
final class SettingsCloseTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "parallax.tests.settings-close"

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    func testCloseButtonClickDismissesSettings() async throws {
        let settings = BrowserSettings(defaults: defaults)
        settings.blockYouTubeAds = false
        settings.blockPrimeVideoAds = false
        settings.offerToSavePasswords = false
        settings.suggestSavedLogins = false
        let store = TabStore(session: nil, prompter: ScriptedPrompter(), restore: false, settings: settings, passwords: .inMemory())
        // New Tab has no connector or assistant startup work.
        store.showSettings(.newTab)

        let host = NSHostingView(rootView: SettingsPage(store: store))
        host.frame = NSRect(x: 0, y: 0, width: 980, height: 720)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.alphaValue = 0
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        var closeButton: NSView?
        for _ in 0..<30 {
            host.layoutSubtreeIfNeeded()
            closeButton = host.subviews.first {
                String(describing: type(of: $0)).contains("KeyViewProxy")
                    && $0.frame.width == 28 && $0.frame.height == 28
                    && $0.frame.minX > host.bounds.width - 80
            }
            if closeButton != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let button = try XCTUnwrap(closeButton, "Close Settings button was not in the view tree")
        let centerInHost = NSPoint(x: button.frame.midX, y: button.frame.midY)
        if let scroll = find(named: "HostingScrollView", in: host) {
            let scrollFrame = scroll.convert(scroll.bounds, to: host)
            XCTAssertFalse(scrollFrame.contains(centerInHost), "Close button sits on the page scroll view")
        }
        let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        click(window: window, at: center)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(store.isSettingsVisible)
    }

    private func find(named name: String, in view: NSView) -> NSView? {
        if String(describing: type(of: view)).contains(name) { return view }
        for sub in view.subviews {
            if let found = find(named: name, in: sub) { return found }
        }
        return nil
    }

    private func click(window: NSWindow, at point: NSPoint) {
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        window.sendEvent(event(.leftMouseDown))
        window.sendEvent(event(.leftMouseUp))
    }
}
