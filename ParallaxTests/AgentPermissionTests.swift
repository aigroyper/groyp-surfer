import XCTest
@testable import Parallax

final class AgentPermissionTests: XCTestCase {
    func testEveryCallerAsksBeforeAClick() {
        XCTAssertEqual(AgentPermission.decide(tool: "click", host: "example.com", allowedHosts: []), .ask)
        XCTAssertEqual(AgentPermission.decide(tool: "read_page", host: "example.com", allowedHosts: []), .ask)
        XCTAssertEqual(AgentPermission.decide(tool: "scroll", host: "example.com", allowedHosts: []), .ask)
        XCTAssertEqual(AgentPermission.decide(tool: "wait", host: "example.com", allowedHosts: []), .ask)
        XCTAssertEqual(AgentPermission.decide(tool: "screenshot", host: "example.com", allowedHosts: []), .ask)
    }

    func testAllowedHostSkipsTheAsk() {
        let choice = AgentPermission.decide(tool: "navigate", host: "example.com", allowedHosts: ["example.com"])
        XCTAssertEqual(choice, .allow)
    }

    func testScriptsStayOff() {
        XCTAssertEqual(AgentPermission.decide(tool: "eval", host: "example.com", allowedHosts: ["example.com"]), .deny)
        XCTAssertEqual(AgentPermission.decide(tool: "eval", host: "example.com", allowedHosts: []), .deny)
    }

    func testAViaHeaderDoesNotChooseTheCaller() {
        XCTAssertEqual(AgentCaller.fromHTTP(via: nil), .local)
        XCTAssertEqual(AgentCaller.fromHTTP(via: "tunnel"), .local)
        XCTAssertEqual(AgentCaller.fromHTTP(via: "panel"), .local)
        XCTAssertEqual(AgentPermission.decide(tool: "click", host: "example.com", allowedHosts: []), .ask)
    }

    func testHostStripsWWW() {
        XCTAssertEqual(AgentPermission.host(of: URL(string: "https://www.example.com/a")), "example.com")
        XCTAssertEqual(AgentPermission.host(of: nil), "")
    }

    func testPromptCarriesThePageAndTheIds() {
        let page = String(repeating: "word ", count: 2_000)
        let text = GrokPrompt.message(
            question: "buy the blue one",
            title: "Shop",
            pageURL: "https://shop.example/item",
            pageText: page,
            controls: [GrokPrompt.Control(id: "e1", kind: "button", label: "Add to cart")]
        )
        XCTAssertTrue(text.hasPrefix("buy the blue one"))
        XCTAssertTrue(text.contains("https://shop.example/item"))
        XCTAssertTrue(text.contains("Page text:"))
        XCTAssertTrue(text.contains("e1 button Add to cart"))
        XCTAssertTrue(text.contains("Parallax panel"))
        XCTAssertFalse(text.contains("data:image"))
        XCTAssertFalse(text.contains("Selected text:"))
        XCTAssertLessThanOrEqual(text.count, page.count)
        XCTAssertTrue(text.hasSuffix("…") || text.contains("…\n"))
    }

    func testPromptOmitsEmptyPageText() {
        let text = GrokPrompt.message(
            question: "hi",
            title: "Shop",
            pageURL: "https://shop.example/item",
            pageText: "  \n",
            controls: []
        )
        XCTAssertFalse(text.contains("Page text:"))
        XCTAssertTrue(text.contains("Parallax panel"))
    }

    func testPromptCarriesTheSelection() {
        let text = GrokPrompt.message(
            question: "explain this",
            title: "Shop",
            pageURL: "https://shop.example/item",
            pageText: "A long page",
            selection: "the blue one",
            controls: []
        )
        XCTAssertTrue(text.contains("Selected text:\nthe blue one"))
        XCTAssertTrue(text.contains("The question is about that selection."))
        XCTAssertTrue(text.contains("Page text:"))
    }

    func testPromptWithoutAPageIsJustTheQuestion() {
        XCTAssertEqual(GrokPrompt.message(question: "  hello  ", title: nil, pageURL: nil, controls: []), "hello")
    }

    func testTokenSurvivesRotationAndIsNotWrittenIntoAURL() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let first = AgentCredential.loadOrCreate(in: directory)
        XCTAssertEqual(AgentCredential.loadOrCreate(in: directory), first)
        let rotated = AgentCredential.rotate(in: directory)
        XCTAssertNotEqual(rotated, first)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.map(\.lastPathComponent).sorted(), ["token.json"])
        let saved = try String(contentsOf: directory.appendingPathComponent("token.json"), encoding: .utf8)
        XCTAssertFalse(saved.contains("http"))
        try? FileManager.default.removeItem(at: directory)
    }
}
