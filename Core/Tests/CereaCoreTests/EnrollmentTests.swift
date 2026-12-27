import XCTest
@testable import CereaCore

final class EnrollmentTests: XCTestCase {
    func testTheCommandWithNothingChanged() {
        XCTAssertEqual(AgentEnrollment().command(server: "https://chat.example.org/chat/"), """
        curl -fsSL 'https://chat.example.org/chat/galopin/install.sh' | sh &&
        ~/.local/bin/galopin enroll \\
          --cerea 'https://chat.example.org/chat' \\
          --default-group &&
        ~/.local/bin/galopin run
        """)
        XCTAssertEqual(AgentEnrollment().advancedChanged, 0)
    }

    func testEveryChoiceHasItsFlagAndTypedValuesStayOneArgument() {
        var choices = AgentEnrollment()
        choices.engine = .goose
        choices.billToDefault = false
        choices.maxTerminals = 2
        choices.allowProjectConfig = true
        choices.allowCommandShell = false
        choices.allowBackgroundSubagents = false
        choices.noAgentTools = true
        choices.allowOpencodeProvider = true
        choices.workspaceRoots = " /home/me/my projects \n\n/srv/o'brien"
        choices.allowFileWrite = false
        choices.fileDeny = "*.secret"
        choices.noDefaultFileDeny = true
        XCTAssertEqual(choices.flags, [
            "--engine goose", "--max-terminals 2", "--allow-project-config", "--no-command-shell",
            "--no-background-subagents", "--no-agent-tools",
            "--workspace-root '/home/me/my projects'", "--workspace-root '/srv/o'\"'\"'brien'", "--no-file-write",
            "--file-deny '*.secret'", "--no-default-file-deny",
        ])
        XCTAssertTrue(choices.command(server: "https://c.example").hasPrefix(
            "curl -fsSL 'https://c.example/galopin/install.sh' | sh -s -- --engine goose &&\n"))
        XCTAssertEqual(choices.advancedChanged, 10)
        choices.engine = .opencode
        XCTAssertTrue(choices.flags.contains("--allow-opencode-provider"))
    }

    func testVibesSearchIsDisabledOnlyWithItsOwnProviders() {
        var choices = AgentEnrollment()
        choices.engine = .vibe
        choices.noVibeSearch = true
        XCTAssertEqual(choices.flags, ["--engine vibe", "--default-group"])
        choices.allowOpencodeProvider = true
        XCTAssertEqual(choices.flags, ["--engine vibe", "--default-group", "--allow-opencode-provider", "--no-vibe-search"])
        XCTAssertEqual(choices.advancedChanged, 3)
        choices.engine = .opencode
        XCTAssertEqual(choices.flags, ["--default-group", "--allow-opencode-provider"])
        // Ticked before the engine was changed: goose has no providers of its own.
        choices.engine = .goose
        XCTAssertEqual(choices.flags, ["--engine goose", "--default-group"])
        XCTAssertEqual(choices.advancedChanged, 1)
    }

    func testOwnProvidersNeverMeetAProjectsOwnSetup() {
        var choices = AgentEnrollment()
        choices.allowOpencodeProvider = true
        choices.engine = .goose
        choices.allowProjectConfig = true
        choices.engine = .opencode
        XCTAssertFalse(choices.allowOpencodeProvider)
        XCTAssertEqual(choices.flags, ["--default-group", "--allow-project-config"])
        choices.allowOpencodeProvider = true
        XCTAssertEqual(choices.flags, ["--default-group", "--allow-project-config"])
    }

    func testOffSwitchesTheirDependents() {
        var choices = AgentEnrollment()
        choices.allowTerminal = false
        choices.maxTerminals = 3
        choices.noFiles = true
        choices.allowFileWrite = false
        choices.installOpencode = true
        XCTAssertEqual(choices.flags, ["--default-group", "--no-terminal", "--no-files"])
        XCTAssertTrue(choices.command(server: "https://c.example").contains("| sh -s -- --with-opencode &&"))
        XCTAssertEqual(AgentEnrollment.download("SHA256SUMS", server: "https://c.example/"),
                       "https://c.example/galopin/SHA256SUMS")
    }
}
