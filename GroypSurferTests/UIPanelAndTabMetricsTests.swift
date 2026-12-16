import XCTest
import SwiftUI
@testable import GroypSurfer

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

    func testHoverCardSitsDirectlyUnderItsTab() {
        let tab = CGRect(x: 300, y: 6, width: 200, height: 30)
        let o = TabHoverCard.origin(below: tab, in: CGSize(width: 1200, height: 800))
        XCTAssertEqual(o.x, 300, "flush with the tab's left edge")
        XCTAssertEqual(o.y, 40, "just under the tab")
    }

    func testHoverCardNamesTheBareHost() {
        XCTAssertEqual(TabHoverCard.site(of: URL(string: "https://x.com/home")!), "x.com")
        XCTAssertEqual(TabHoverCard.site(of: URL(string: "https://www.wikipedia.org/")!), "wikipedia.org")
        XCTAssertEqual(TabHoverCard.site(of: URL(string: "http://localhost:3000/settings")!), "localhost")
    }

    func testHoverCardStaysInsideTheWindow() {
        let window = CGSize(width: 800, height: 600)
        let right = TabHoverCard.origin(below: CGRect(x: 700, y: 6, width: 90, height: 30), in: window)
        XCTAssertEqual(right.x + TabHoverCard.width, window.width - 8)
        let left = TabHoverCard.origin(below: CGRect(x: -20, y: 6, width: 90, height: 30), in: window)
        XCTAssertEqual(left.x, 8)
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
