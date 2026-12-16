import AppKit
import SwiftUI
import XCTest
@testable import GroypSurfer

/// Assistant replies are AppKit text views. SwiftUI text in the transcript scroll view
/// ignores a drag, so a sentence cannot be copied.
@MainActor
final class PanelSelectionTests: XCTestCase {
    func testDragSelectsAssistantTextInsideTheTranscriptScroll() async throws {
        let host = NSHostingView(rootView:
            ScrollView {
                PanelMessage(source: "Alpha beta gamma delta epsilon.")
                    .frame(width: 360, alignment: .leading)
                    .padding(16)
            }
            .frame(width: 400, height: 240)
        )
        host.frame = NSRect(x: 0, y: 0, width: 400, height: 240)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.alphaValue = 0
        window.orderBack(nil)
        window.makeKey()
        defer { window.orderOut(nil) }

        var textView: NSTextView?
        for _ in 0..<40 {
            host.layoutSubtreeIfNeeded()
            textView = findText(in: host)
            if let textView, textView.bounds.width > 80, textView.string.contains("beta") { break }
            try await Task.sleep(for: .milliseconds(40))
        }
        let view = try XCTUnwrap(textView, "assistant text was not selectable")
        XCTAssertTrue(view.isSelectable)
        XCTAssertFalse(view.isEditable)

        let ns = view.string as NSString
        let beta = ns.range(of: "beta")
        XCTAssertNotEqual(beta.location, NSNotFound)
        let layout = try XCTUnwrap(view.layoutManager)
        let container = try XCTUnwrap(view.textContainer)
        layout.ensureLayout(for: container)
        let glyph = layout.glyphRange(forCharacterRange: beta, actualCharacterRange: nil)
        var rect = layout.boundingRect(forGlyphRange: glyph, in: container)
        rect.origin.x += view.textContainerOrigin.x
        rect.origin.y += view.textContainerOrigin.y
        XCTAssertGreaterThan(rect.width, 4)
        let start = view.convert(NSPoint(x: rect.minX + 1, y: rect.midY), to: nil)
        let end = view.convert(NSPoint(x: max(rect.minX + 2, rect.maxX - 1), y: rect.midY), to: nil)

        // mouseDown tracks until mouseUp, so the drag and the release have to be queued first.
        NSApp.postEvent(mouse(.leftMouseDragged, at: end, window: window), atStart: false)
        NSApp.postEvent(mouse(.leftMouseUp, at: end, window: window), atStart: false)
        window.sendEvent(mouse(.leftMouseDown, at: start, window: window))

        let selected = view.selectedRange()
        let piece = selected.length > 0 ? ns.substring(with: selected) : ""
        XCTAssertTrue(piece.contains("beta"), "drag selected \(piece.debugDescription) range \(selected)")
    }

    private func findText(in view: NSView) -> NSTextView? {
        if let text = view as? NSTextView, text.identifier == PanelTextView.identifier { return text }
        for sub in view.subviews {
            if let found = findText(in: sub) { return found }
        }
        return nil
    }

    private func mouse(_ type: NSEvent.EventType, at point: NSPoint, window: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(
            with: type,
            location: point,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        )!
    }
}
