import XCTest
@testable import GroypSurfer

final class AgentGrantKeyTests: XCTestCase {
    func testTabsWithoutAWebsiteGetTheirOwnKey() {
        XCTAssertEqual(AgentPermission.grantHost(of: nil), AgentPermission.newTabKey)
        XCTAssertEqual(AgentPermission.grantHost(of: URL(string: "about:blank")), AgentPermission.newTabKey)
        XCTAssertEqual(AgentPermission.grantHost(of: URL(fileURLWithPath: "/tmp/a.html")), AgentPermission.localFilesKey)
        XCTAssertEqual(AgentPermission.grantHost(of: URL(string: "https://www.example.com/x")), "example.com")
        XCTAssertEqual(AgentPermission.displayName(AgentPermission.newTabKey), "New Tab pages")
        XCTAssertEqual(AgentPermission.displayName("example.com"), "example.com")
    }

    func testAlwaysAllowWorksOnANewTabPage() {
        XCTAssertEqual(AgentPermission.decide(tool: "read_page", host: AgentPermission.newTabKey, caller: .panel,
                                              grants: AgentGrants()), .ask)
        var grants = AgentGrants()
        grants.grant(.read, host: AgentPermission.newTabKey)
        XCTAssertEqual(AgentPermission.decide(tool: "read_page", host: AgentPermission.newTabKey, caller: .panel, grants: grants), .allow)
        XCTAssertEqual(AgentPermission.decide(tool: "read_page", host: "example.com", caller: .panel, grants: grants), .ask)
    }

    func testEverySiteCoversReadsOnly() {
        var grants = AgentGrants()
        grants.grant(.read, host: AgentGrants.everySite)
        XCTAssertTrue(grants.readsEverySite)
        for tool in ["read_page", "screenshot", "wait"] {
            XCTAssertEqual(AgentPermission.decide(tool: tool, host: "bank.example", caller: .panel, grants: grants), .allow, tool)
        }
        for tool in ["click", "type_text", "navigate", "press_key"] {
            XCTAssertEqual(AgentPermission.decide(tool: tool, host: "bank.example", caller: .panel, grants: grants), .ask, tool)
        }
        XCTAssertEqual(AgentPermission.decide(tool: "create_file", host: "", caller: .panel, grants: grants, mode: .computer), .ask)
    }

    @MainActor func testReadEverySiteSwitchIsPerProfileAndNeverPrivate() {
        let suite = "AgentGrantKeyTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = BrowserSettings(defaults: defaults)
        settings.setReadEverySite(true, profile: .personal)
        settings.setReadEverySite(true, profile: .private)
        XCTAssertTrue(settings.agentGrants(for: .personal).readsEverySite)
        XCTAssertFalse(settings.agentGrants(for: .work).readsEverySite)
        XCTAssertFalse(settings.agentGrants(for: .private).readsEverySite)
        settings.setReadEverySite(false, profile: .personal)
        XCTAssertFalse(settings.agentGrants(for: .personal).readsEverySite)
    }
}
