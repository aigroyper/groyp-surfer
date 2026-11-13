import XCTest
import SwiftUI
@testable import Parallax

@MainActor
final class UIPanelAndTabMetricsTests: XCTestCase {
    // MARK: Tab widths

    func testTabsKeepFullWidthWhileTheyFit() {
        let width = TabMetrics.openWidth(available: 1200, openCount: 3, pinnedCount: 0)
        XCTAssertEqual(width, TabMetrics.openWidth)
    }

    func testTabsShrinkBeforeScrolling() {
        // 6 tabs in 900pt: (900 - 26) / 6 - 4 = 141.
        let width = TabMetrics.openWidth(available: 900, openCount: 6, pinnedCount: 0)
        XCTAssertEqual(width, 141)
        let content = TabMetrics.contentWidth(openCount: 6, pinnedCount: 0, open: width)
        XCTAssertLessThanOrEqual(content, 900)
    }

    func testTabsStopShrinkingAtTheMinimum() {
        let width = TabMetrics.openWidth(available: 600, openCount: 20, pinnedCount: 2)
        XCTAssertEqual(width, TabMetrics.minOpenWidth)
        XCTAssertGreaterThan(TabMetrics.contentWidth(openCount: 20, pinnedCount: 2, open: width), 600)
    }

    func testPinnedTabsTakeTheirSpaceFirst() {
        let without = TabMetrics.openWidth(available: 700, openCount: 4, pinnedCount: 0)
        let with = TabMetrics.openWidth(available: 700, openCount: 4, pinnedCount: 3)
        XCTAssertLessThan(with, without)
    }

    func testUnmeasuredStripUsesFullWidth() {
        XCTAssertEqual(TabMetrics.openWidth(available: 0, openCount: 5, pinnedCount: 0), TabMetrics.openWidth)
    }

    // MARK: Transcript rows

    private func turn(tools: [(String, String, String)]) -> PanelTranscript.Turn {
        var transcript = PanelTranscript()
        transcript.appendUser("q", turn: "t")
        for (name, detail, state) in tools {
            transcript.apply(.tool(id: "t", name: name, detail: detail, state: state))
        }
        return transcript.turns()[0]
    }

    func testSourcesAreDistinctWebAddressesTheTurnOpened() {
        let t = turn(tools: [
            ("Open", "https://example.com/a", "done"),
            ("Read page", "", "done"),
            ("Click", "e3", "done"),
            ("Open", "https://example.com/a", "done"),
            ("New tab", "https://news.example.org/", "done"),
            ("Open", "javascript:alert(1)", "done"),
            ("Open", "https://denied.example/", "denied"),
        ])
        XCTAssertEqual(PanelTranscriptView.sources(t).map(\.absoluteString),
                       ["https://example.com/a", "https://news.example.org/"])
    }

    func testToolStatusMapsBridgeStates() {
        XCTAssertEqual(PanelTranscriptView.ToolStatus("running"), .running)
        XCTAssertEqual(PanelTranscriptView.ToolStatus("denied"), .denied)
        XCTAssertEqual(PanelTranscriptView.ToolStatus("done"), .done)
        XCTAssertEqual(PanelTranscriptView.ToolStatus(""), .done)
    }

    func testErrorsAreNotReplies() {
        var transcript = PanelTranscript()
        transcript.appendUser("q", turn: "t")
        transcript.apply(.error(id: "t", text: "The assistant bridge isn't running."))
        let t = transcript.turns()[0]
        XCTAssertTrue(t.messages.isEmpty)
        XCTAssertEqual(t.errors.map(\.text), ["The assistant bridge isn't running."])
        XCTAssertEqual(t.responseText, "")
    }

    // MARK: Type scale

    func testOddSizesMapToATextStyle() {
        XCTAssertEqual(TypeScale.style(for: TypeScale.caption), .caption)
        XCTAssertEqual(TypeScale.style(for: TypeScale.footnote), .footnote)
        XCTAssertEqual(TypeScale.style(for: TypeScale.body), .body)
        XCTAssertEqual(TypeScale.style(for: TypeScale.callout), .callout)
        XCTAssertEqual(TypeScale.style(for: 28), .largeTitle)
    }
}
