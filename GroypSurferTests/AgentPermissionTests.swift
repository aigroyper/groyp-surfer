import XCTest
@testable import GroypSurfer

final class AgentPermissionTests: XCTestCase {
    private func decide(_ tool: String, _ host: String = "example.com", caller: AgentCaller = .panel,
                        grants: AgentGrants = AgentGrants()) -> AgentChoice {
        AgentPermission.decide(tool: tool, host: host, caller: caller, grants: grants)
    }

    func testEveryCallerAsksBeforeAClick() {
        for tool in ["click", "read_page", "scroll", "wait", "screenshot", "navigate", "type_text"] {
            XCTAssertEqual(decide(tool), .ask, tool)
            XCTAssertEqual(decide(tool, caller: .local), .ask, tool)
        }
    }

    func testAnActGrantCoversReadsAndActs() {
        let grants = AgentGrants(acts: ["example.com"])
        XCTAssertEqual(decide("navigate", grants: grants), .allow)
        XCTAssertEqual(decide("read_page", grants: grants), .allow)
        XCTAssertEqual(decide("click", "other.com", grants: grants), .ask)
    }

    func testAReadGrantCoversReadsOnly() {
        let grants = AgentGrants(reads: ["example.com"])
        XCTAssertEqual(decide("read_page", grants: grants), .allow)
        XCTAssertEqual(decide("screenshot", grants: grants), .allow)
        XCTAssertEqual(decide("wait", grants: grants), .allow)
        XCTAssertEqual(decide("click", grants: grants), .ask)
        XCTAssertEqual(decide("scroll", grants: grants), .ask)
        XCTAssertEqual(decide("read_page", "", grants: grants), .ask, "no host never matches a grant")
    }

    func testScriptsStayOff() {
        XCTAssertEqual(decide("eval", grants: AgentGrants(acts: ["example.com"])), .deny)
        XCTAssertEqual(decide("eval"), .deny)
        XCTAssertNil(AgentPermission.grantKind(for: "eval"))
    }

    func testTerminalAsksForTabsAndTheChat() {
        for tool in ["list_tabs", "read_grok", "ask_grok"] {
            XCTAssertEqual(decide(tool, "", caller: .local), .ask, tool)
            XCTAssertEqual(decide(tool, "", caller: .panel), .allow, tool)
            XCTAssertNil(AgentPermission.grantKind(for: tool), tool)
        }
        XCTAssertEqual(decide("status", caller: .local), .allow)
    }

    func testTheToolTableIsTheOnlyList() {
        let names = AgentTool.all.map(\.name)
        XCTAssertEqual(Set(names).count, names.count, "duplicate tool")
        XCTAssertEqual(AgentPermission.grantKind(for: "read_page"), .read)
        XCTAssertEqual(AgentPermission.grantKind(for: "click"), .act)
        XCTAssertTrue(AgentTool.named("screenshot")?.pageTool ?? false)
        XCTAssertFalse(AgentTool.named("list_tabs")?.watchesWindow ?? true)
    }

    @MainActor
    func testOldAllowListKeepsFullAccessInPersonalAndWork() {
        let defaults = UserDefaults(suiteName: "groyp.tests.grants.\(UUID().uuidString)")!
        defaults.set(["Example.com"], forKey: "settings.agent.allowedHosts")
        let settings = BrowserSettings(defaults: defaults)
        XCTAssertEqual(settings.agentGrants(for: .personal).acts, ["example.com"])
        XCTAssertEqual(settings.agentGrants(for: .work).acts, ["example.com"])
        XCTAssertTrue(settings.agentGrants(for: .private).isEmpty)
        XCTAssertNil(defaults.object(forKey: "settings.agent.allowedHosts"))

        settings.allowAgent(host: "news.test", kind: .read, profile: .work)
        settings.allowAgent(host: "secret.test", kind: .act, profile: .private)
        let reloaded = BrowserSettings(defaults: defaults)
        XCTAssertEqual(reloaded.agentGrants(for: .work).reads, ["news.test"])
        XCTAssertEqual(reloaded.agentAllowedHosts, ["example.com", "news.test"])
        reloaded.revokeAgent(host: "example.com")
        XCTAssertEqual(reloaded.agentAllowedHosts, ["news.test"])
    }

    @MainActor
    func testLocalKeyLeavesUserDefaults() {
        let defaults = UserDefaults(suiteName: "groyp.tests.localkey.\(UUID().uuidString)")!
        defaults.set("old-secret", forKey: "settings.assistant.localKey")
        let settings = BrowserSettings(defaults: defaults)
        XCTAssertEqual(settings.assistantLocalKey, "old-secret")
        XCTAssertNil(defaults.object(forKey: "settings.assistant.localKey"))
        XCTAssertEqual(BrowserSettings(defaults: defaults).assistantLocalKey, "old-secret")
        settings.assistantLocalKey = ""
        XCTAssertEqual(BrowserSettings(defaults: defaults).assistantLocalKey, "")
    }

    func testServerTokenCheck() {
        XCTAssertTrue(AgentServer.tokenMatches("abc", "abc"))
        XCTAssertFalse(AgentServer.tokenMatches("abd", "abc"))
        XCTAssertFalse(AgentServer.tokenMatches("ab", "abc"))
        XCTAssertFalse(AgentServer.tokenMatches("abcd", "abc"))
        XCTAssertFalse(AgentServer.tokenMatches(nil, "abc"))
        XCTAssertFalse(AgentServer.tokenMatches("", ""))
    }

    func testHostStripsWWW() {
        XCTAssertEqual(AgentPermission.host(of: URL(string: "https://www.example.com/a")), "example.com")
        XCTAssertEqual(AgentPermission.host(of: nil), "")
    }

    func testPromptCarriesThePageAndTheIds() {
        let page = String(repeating: "word ", count: 2_000)
        let text = AssistantBrief.message(
            question: "buy the blue one",
            title: "Shop",
            pageURL: "https://shop.example/item",
            pageText: page,
            controls: [AssistantBrief.Control(id: "e1", kind: "button", label: "Add to cart")]
        )
        XCTAssertTrue(text.hasPrefix("buy the blue one"))
        XCTAssertTrue(text.contains("https://shop.example/item"))
        XCTAssertTrue(text.contains("Page text:"))
        XCTAssertTrue(text.contains("e1 button Add to cart"))
        XCTAssertTrue(text.contains("Groyp Surfer panel"))
        XCTAssertFalse(text.contains("data:image"))
        XCTAssertFalse(text.contains("Selected text:"))
        XCTAssertLessThanOrEqual(text.count, page.count)
        XCTAssertTrue(text.hasSuffix("…") || text.contains("…\n"))
    }

    func testPromptOmitsEmptyPageText() {
        let text = AssistantBrief.message(
            question: "hi",
            title: "Shop",
            pageURL: "https://shop.example/item",
            pageText: "  \n",
            controls: []
        )
        XCTAssertFalse(text.contains("Page text:"))
        XCTAssertTrue(text.contains("Groyp Surfer panel"))
    }

    func testPromptCarriesTheSelection() {
        let text = AssistantBrief.message(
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
        XCTAssertEqual(AssistantBrief.message(question: "  hello  ", title: nil, pageURL: nil, controls: []), "hello")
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
