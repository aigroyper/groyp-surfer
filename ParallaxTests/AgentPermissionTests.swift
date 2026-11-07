import XCTest
@testable import Parallax

final class AgentPermissionTests: XCTestCase {
    func testLocalCallerSkipsTheGate() {
        let choice = AgentPermission.decide(tool: "click", caller: .local, host: "example.com", allowedHosts: [], tunnelEval: false)
        XCTAssertEqual(choice, .allow)
    }

    func testTunnelReadsPassAndClicksAsk() {
        XCTAssertEqual(AgentPermission.decide(tool: "read_page", caller: .tunnel, host: "example.com", allowedHosts: [], tunnelEval: false), .allow)
        XCTAssertEqual(AgentPermission.decide(tool: "screenshot", caller: .tunnel, host: "example.com", allowedHosts: [], tunnelEval: false), .allow)
        XCTAssertEqual(AgentPermission.decide(tool: "click", caller: .tunnel, host: "example.com", allowedHosts: [], tunnelEval: false), .ask)
    }

    func testAllowedHostSkipsTheAsk() {
        let choice = AgentPermission.decide(tool: "navigate", caller: .tunnel, host: "example.com", allowedHosts: ["example.com"], tunnelEval: false)
        XCTAssertEqual(choice, .allow)
    }

    func testTunnelScriptIsOffUntilTheSettingIsOn() {
        XCTAssertEqual(AgentPermission.decide(tool: "eval", caller: .tunnel, host: "example.com", allowedHosts: ["example.com"], tunnelEval: false), .deny)
        XCTAssertEqual(AgentPermission.decide(tool: "eval", caller: .tunnel, host: "example.com", allowedHosts: ["example.com"], tunnelEval: true), .allow)
        XCTAssertEqual(AgentPermission.decide(tool: "eval", caller: .tunnel, host: "example.com", allowedHosts: [], tunnelEval: true), .ask)
    }

    func testHostStripsWWW() {
        XCTAssertEqual(AgentPermission.host(of: URL(string: "https://www.example.com/a")), "example.com")
        XCTAssertEqual(AgentPermission.host(of: nil), "")
    }

    func testPromptCarriesThePageAndTheIds() {
        let text = GrokPrompt.message(
            question: "buy the blue one",
            title: "Shop",
            pageURL: "https://shop.example/item",
            controls: [GrokPrompt.Control(id: "e1", kind: "button", label: "Add to cart")]
        )
        XCTAssertTrue(text.hasPrefix("buy the blue one"))
        XCTAssertTrue(text.contains("https://shop.example/item"))
        XCTAssertTrue(text.contains("e1 button Add to cart"))
        XCTAssertTrue(text.contains("Parallax connector"))
    }

    func testPromptWithoutAPageIsJustTheQuestion() {
        XCTAssertEqual(GrokPrompt.message(question: "  hello  ", title: nil, pageURL: nil, controls: []), "hello")
    }

    func testTokenSurvivesAndTunnelURLKeepsItsHost() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let first = AgentCredential.loadOrCreate(in: directory)
        XCTAssertEqual(AgentCredential.loadOrCreate(in: directory), first)
        let tunnel = directory.appendingPathComponent("tunnel.json")
        let body = try JSONSerialization.data(withJSONObject: ["url": "https://parallax.example/sse?token=old", "stable": true])
        try body.write(to: tunnel)
        let rotated = AgentCredential.rotate(in: directory)
        XCTAssertNotEqual(rotated, first)
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: tunnel)) as? [String: Any]
        let url = saved?["url"] as? String ?? ""
        XCTAssertTrue(url.hasPrefix("https://parallax.example/sse?"))
        XCTAssertTrue(url.contains("token=\(rotated)"))
        XCTAssertEqual(saved?["stable"] as? Bool, true)
        try? FileManager.default.removeItem(at: directory)
    }
}
