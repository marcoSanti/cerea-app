import XCTest
@testable import CereaCore

final class AgentModesTests: XCTestCase {
    private func choices(_ ids: String...) -> [AgentChoice] { ids.map { AgentChoice(id: $0, name: $0) } }

    private func offered(_ modes: [AgentChoice], _ current: String?, _ engine: String = "opencode",
                         _ permissions: AgentPermissions? = .auto, subagent: Bool = false) -> [String] {
        AgentModes.offered(modes, current: current, engine: engine, permissions: permissions, subagent: subagent).map(\.id)
    }

    func testBuildAndPlanAreThePermissionsOwn() {
        XCTAssertEqual(offered(choices("build", "plan"), "build"), [])
        XCTAssertEqual(offered(choices("build", "plan"), "plan", "opencode", .plan), [])
        XCTAssertEqual(offered(choices("build", "plan"), nil), [])
        XCTAssertEqual(offered([], nil), [])
    }

    func testAnAgentOfTheUsersOwnCanBePickedAndLeft() {
        let modes = choices("build", "plan", "docs")
        XCTAssertEqual(offered(modes, "build"), ["docs"])
        XCTAssertEqual(offered(modes, "docs"), ["build", "docs"])
        XCTAssertEqual(offered(modes, "docs", "opencode", .plan), ["plan", "docs"])
    }

    func testWithoutPermissionsOrInASubagentAllAreOffered() {
        XCTAssertEqual(offered(choices("build", "plan"), "build", "opencode", nil), ["build", "plan"])
        XCTAssertEqual(offered(choices("build", "plan"), "build", subagent: true), ["build", "plan"])
        XCTAssertEqual(offered(choices("build"), "build", "opencode", nil), [])
    }

    func testAnotherEnginesModesOnlyToLeaveAnUnusualOne() {
        let vibe = choices("ask", "auto-approve"), goose = choices("approve", "auto")
        for engine in ["acp:@mistralai/mistral-vibe", "acp:mistral-vibe", "vibe"] {
            XCTAssertEqual(offered(vibe, "ask", engine), [], engine)
            XCTAssertEqual(offered(vibe, "auto-approve", engine), ["ask", "auto-approve"], engine)
        }
        XCTAssertEqual(offered(goose, "approve", "acp:goose"), [])
        XCTAssertEqual(offered(goose, "auto", "acp:goose"), ["approve", "auto"])
        XCTAssertEqual(offered(goose, "plan", "acp:goose"), [])
        XCTAssertEqual(offered(choices("default", "plan"), "plan", "acp:claude"), ["default"])
    }

    func testANewSessionChoosesOnlyWhatThePermissionsDoNot() {
        func start(_ modes: [AgentChoice], _ permissions: AgentPermissions) -> [String] {
            AgentModes.toStart(modes, permissions: permissions,
                               current: AgentsSpace.mode(for: permissions, of: modes)).map(\.id)
        }
        XCTAssertEqual(start(choices("build", "plan"), .auto), [])
        XCTAssertEqual(start(choices("build", "plan", "docs"), .auto), ["build", "docs"])
        XCTAssertEqual(start(choices("build", "plan", "docs"), .plan), ["plan", "docs"])
        XCTAssertEqual(start(choices("ask", "auto"), .plan), ["ask", "auto"])
        // Without a plan agent it starts in build, which is then in the list.
        XCTAssertEqual(start(choices("build", "docs"), .plan), ["build", "docs"])
    }

    func testWhatThePermissionsSwitchTo() {
        let modes = choices("build", "plan", "docs")
        XCTAssertEqual(AgentModes.toFollow(.plan, current: "build", of: modes), "plan")
        XCTAssertEqual(AgentModes.toFollow(.auto, current: "plan", of: modes), "build")
        XCTAssertEqual(AgentModes.toFollow(.plan, current: nil, of: modes), "plan")
        XCTAssertEqual(AgentModes.toFollow(.ask, current: "build", of: modes), "build")
        XCTAssertNil(AgentModes.toFollow(.plan, current: "docs", of: modes))
        XCTAssertNil(AgentModes.toFollow(.plan, current: "ask", of: choices("ask", "approve")))
    }
}
