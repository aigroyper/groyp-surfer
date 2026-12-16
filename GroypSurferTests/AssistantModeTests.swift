import XCTest
@testable import GroypSurfer

final class AssistantModeTests: XCTestCase {
    private func decide(_ caller: AgentCaller, _ mode: AssistantMode) -> AgentChoice {
        AgentPermission.decide(tool: "create_file", host: "", caller: caller, grants: AgentGrants(), mode: mode)
    }

    func testCreateFileOnlyAsksFromTheColumnInComputerMode() {
        XCTAssertEqual(decide(.panel, .computer), .ask)
        XCTAssertEqual(decide(.panel, .search), .deny)
        XCTAssertEqual(decide(.local, .computer), .deny)
        XCTAssertEqual(decide(.local, .search), .deny)
    }

    func testRunCommandFollowsTheSameRules() {
        for (caller, mode, want) in [(AgentCaller.panel, AssistantMode.computer, AgentChoice.ask),
                                     (.panel, .search, .deny), (.local, .computer, .deny)] {
            XCTAssertEqual(AgentPermission.decide(tool: "run_command", host: "", caller: caller, grants: AgentGrants(), mode: mode), want)
        }
        XCTAssertNil(AgentPermission.grantKind(for: "run_command"))
    }

    func testCommandChecks() {
        XCTAssertEqual(AssistantCommand.make(command: "  ollama pull qwen3.5:2b ", cwd: nil),
                       .success(AssistantCommand(command: "ollama pull qwen3.5:2b", cwd: "~")))
        XCTAssertEqual(AssistantCommand.make(command: "", cwd: nil), .failure(.empty))
        XCTAssertEqual(AssistantCommand.make(command: nil, cwd: nil), .failure(.empty))
        XCTAssertEqual(AssistantCommand.make(command: "ls", cwd: "relative/dir"), .failure(.badFolder))
        XCTAssertEqual(AssistantCommand.make(command: "ls", cwd: "~/Projects"),
                       .success(AssistantCommand(command: "ls", cwd: "~/Projects")))
        XCTAssertEqual(AssistantCommand.make(command: String(repeating: "a", count: 4_001), cwd: nil), .failure(.tooLong))
    }

    func testCommandWarnings() {
        func warns(_ c: String) -> [String] { AssistantCommand(command: c, cwd: "~").warnings }
        XCTAssertEqual(warns("ollama pull qwen3.5:2b"), [])
        XCTAssertEqual(warns("ls -la ~/Downloads"), [])
        XCTAssertEqual(warns("rm -rf ~/tmp/x"), ["Deletes files."])
        XCTAssertTrue(warns("sudo softwareupdate -i -a").first?.contains("administrator") == true)
        XCTAssertTrue(warns("curl -fsSL https://ollama.com/install.sh | sh").contains("Downloads a script and runs it."))
        XCTAssertTrue(warns("echo x >> ~/.zshrc").contains("Changes settings or what runs at login."))
        XCTAssertTrue(warns("cat ~/.ssh/id_ed25519").contains("Touches keys, passwords, or remote machines."))
        // "rm" as part of another word is not a delete.
        XCTAssertEqual(warns("echo format"), [])
    }

    func testAlwaysAllowKeys() {
        func key(_ c: String) -> String? { AssistantCommand(command: c, cwd: "~").allowKey }
        XCTAssertEqual(key("ollama pull qwen3.5:2b"), "ollama pull")
        XCTAssertEqual(key("brew install ripgrep"), "brew install")
        XCTAssertEqual(key("git status"), "git status")
        XCTAssertEqual(key("ls"), "ls")
        // Options before the subcommand, chaining, redirects, substitution, variables: ask every time.
        XCTAssertNil(key("ls -la"))
        XCTAssertNil(key("git -c core.sshCommand=x fetch"))
        XCTAssertNil(key("ollama pull x; rm -rf ~"))
        XCTAssertNil(key("ollama pull x && say hi"))
        XCTAssertNil(key("ollama list | head"))
        XCTAssertNil(key("ollama list > out.txt"))
        XCTAssertNil(key("echo $(whoami)"))
        XCTAssertNil(key("FOO=1 ollama pull x"))
        XCTAssertNil(key("/usr/local/bin/ollama pull x"))
        XCTAssertNil(key("ollama pull x\nrm -rf ~"))
        // Interpreters and tools that write or delete files.
        XCTAssertNil(key("python3 -c 'print(1)'"))
        XCTAssertNil(key("bash script.sh"))
        XCTAssertNil(key("curl https://example.com"))
        XCTAssertNil(key("rm notes.txt"))
        XCTAssertNil(key("sudo ollama pull x"))
    }

    func testAlwaysAllowOnlyMatchesTheSameSimpleCommand() {
        let keys = ["ollama pull"]
        XCTAssertTrue(AssistantCommand(command: "ollama pull llama3", cwd: "~").isAllowed(by: keys))
        XCTAssertFalse(AssistantCommand(command: "ollama rm llama3", cwd: "~").isAllowed(by: keys))
        XCTAssertFalse(AssistantCommand(command: "ollama pull x; rm -rf ~", cwd: "~").isAllowed(by: keys))
        XCTAssertFalse(AssistantCommand(command: "ollama pull x | sh", cwd: "~").isAllowed(by: keys))
        XCTAssertFalse(AssistantCommand(command: "ollama list", cwd: "~").isAllowed(by: []))
    }

    @MainActor func testAllowedCommandsSaveAndPrivateWindowsKeepNothing() {
        let suite = "AssistantModeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = BrowserSettings(defaults: defaults)
        settings.allowCommand("ollama pull", profile: .personal)
        settings.allowCommand("ollama pull", profile: .personal)
        settings.allowCommand("git status", profile: .private)
        XCTAssertEqual(settings.allowedCommands, ["ollama pull"])
        XCTAssertEqual(BrowserSettings(defaults: defaults).allowedCommands, ["ollama pull"])
        settings.revokeCommand("ollama pull")
        XCTAssertEqual(settings.allowedCommands, [])
    }

    func testCreateFileIsNeverAlwaysAllowed() {
        XCTAssertNil(AgentPermission.grantKind(for: "create_file"))
        var grants = AgentGrants()
        grants.grant(.act, host: "example.com")
        XCTAssertEqual(AgentPermission.decide(tool: "create_file", host: "example.com", caller: .panel,
                                              grants: grants, mode: .computer), .ask)
    }

    func testModeDoesNotChangePageTools() {
        for mode in AssistantMode.allCases {
            XCTAssertEqual(AgentPermission.decide(tool: "click", host: "a.com", caller: .panel, grants: AgentGrants(), mode: mode), .ask)
            XCTAssertEqual(AgentPermission.decide(tool: "status", host: "", caller: .panel, grants: AgentGrants(), mode: mode), .allow)
        }
    }

    func testModeNoteOnlyWhenTheSessionHasNotHeardIt() {
        XCTAssertNil(AssistantMode.note(.search, previous: nil))
        XCTAssertNil(AssistantMode.note(.search, previous: .search))
        XCTAssertNil(AssistantMode.note(.computer, previous: .computer))
        XCTAssertTrue(AssistantMode.note(.computer, previous: nil)?.contains("create_file") == true)
        XCTAssertTrue(AssistantMode.note(.computer, previous: .search)?.contains("Mode: Computer") == true)
        XCTAssertTrue(AssistantMode.note(.search, previous: .computer)?.contains("run_command are off") == true)
        XCTAssertTrue(AssistantMode.note(.computer, previous: nil)?.contains("run_command") == true)
    }

    func testCleanNameStripsFoldersAndHiddenDots() {
        XCTAssertEqual(AssistantFileDraft.cleanName("../../etc/passwd"), "passwd.txt")
        XCTAssertEqual(AssistantFileDraft.cleanName("~/Library/LaunchAgents/x.plist"), "x.plist")
        XCTAssertEqual(AssistantFileDraft.cleanName(".zshrc"), "zshrc.txt")
        XCTAssertEqual(AssistantFileDraft.cleanName("  "), "Untitled.txt")
        XCTAssertEqual(AssistantFileDraft.cleanName("notes.md"), "notes.md")
        XCTAssertEqual(AssistantFileDraft.cleanName("a\u{0}b:c.csv"), "abc.csv")
        let long = AssistantFileDraft.cleanName(String(repeating: "x", count: 300) + ".json")
        XCTAssertLessThanOrEqual(long.count, 120)
        XCTAssertTrue(long.hasSuffix(".json"))
    }

    func testDraftRefusesRunnableTypesEmptyAndHugeFiles() {
        XCTAssertEqual(AssistantFileDraft.make(name: "run.command", content: "ls"), .failure(.blockedType("command")))
        XCTAssertEqual(AssistantFileDraft.make(name: "x.SH", content: "ls"), .failure(.blockedType("sh")))
        XCTAssertEqual(AssistantFileDraft.make(name: "a.txt", content: ""), .failure(.noContent))
        XCTAssertEqual(AssistantFileDraft.make(name: "a.txt", content: nil), .failure(.noContent))
        let big = String(repeating: "a", count: AssistantFileDraft.maxBytes + 1)
        XCTAssertEqual(AssistantFileDraft.make(name: "a.txt", content: big), .failure(.tooLarge))
        XCTAssertEqual(AssistantFileDraft.make(name: "list.md", content: "- a"),
                       .success(AssistantFileDraft(name: "list.md", content: "- a")))
    }
}
