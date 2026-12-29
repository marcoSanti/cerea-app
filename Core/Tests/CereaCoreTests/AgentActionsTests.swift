#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// The session actions of one call each.
@MainActor
final class AgentActionsTests: AgentsEngineCase {
    private var repository = true

    private func ready() async {
        agents.edit { fake in
            var computer = FakeAgents.computer("c1", "Laptop")
            computer["agents"] = ["used": true, "detail": [
                "capabilities": ["files": true, "terminal": true, "git": false, "fileUpload": true],
                "policy": ["fileWrite": "denied"],
                "engines": [["id": "claude", "capabilities": ["compact": true, "revert": true, "revertFiles": true]]],
            ]]
            fake.computers = [computer]
            fake.folders["c1"] = [["id": "w1", "name": "code", "path": "/home/ada/code", "isGitRepo": self.repository]]
            fake.other = { route, _, _ in
                ["POST /agents/compact", "POST /agents/revert"].contains(route) ? .init(status: 204) : nil
            }
        }
        serve()
        make()
        await openSession()
    }

    func testAbilitiesComeFromTheComputerAndItsOwner() async {
        await ready()
        let computer = engine.state.computers[0]
        XCTAssertFalse(computer.abilities.git)
        XCTAssertFalse(computer.abilities.write)
        XCTAssertFalse(computer.abilities.upload)
        XCTAssertTrue(computer.abilities.files)
        // Not named by the computer: it can't.
        XCTAssertFalse(computer.abilities.search)
        XCTAssertFalse(computer.abilities.download)
        XCTAssertEqual(engine.state.open?.abilities,
                       SessionAbilities(compact: true, undo: true, restoresFiles: true, redo: true))
    }

    func testUndoRestoresFilesOnlyInARepository() async {
        repository = false
        await ready()
        XCTAssertEqual(engine.state.open?.abilities,
                       SessionAbilities(compact: true, undo: true, restoresFiles: false, redo: true))
    }

    func testAChosenModeIsSent() async {
        await ready()
        await until("modes") { $0.open?.modes.isEmpty == false }
        engine.setMode("code", of: ref)
        await wait("the change") { self.agents.calls("PATCH /agents").contains { $0.body["mode"] as? String == "code" } }
    }

    func testStopAndSendStopsBeforeItSends() async {
        await ready()
        XCTAssertTrue(engine.stopAndSend("go on", to: ref))
        await wait("the send") { !self.sends.isEmpty }
        XCTAssertEqual(agents.calls("POST /agents/stop").count, 1)
    }

    func testARefusedStopSendsNothing() async {
        await ready()
        agents.edit { $0.fail["POST /agents/stop"] = .init(status: 409, code: "computer_offline") }
        XCTAssertTrue(engine.stopAndSend("go on", to: ref))
        await until("the notice") { $0.notice?.what == .stop }
        XCTAssertTrue(sends.isEmpty)
        XCTAssertEqual(returned, [UnsentText(chatID: ref.draftKey, text: "go on")])
    }

    func testUndoTakesBackAndTheNextMessageEndsThat() async {
        await ready()
        engine.undo("m-1", of: ref)
        await until("undone") { $0.open?.undone == true }
        XCTAssertEqual(agents.calls("POST /agents/revert").first?.body["messageId"] as? String, "m-1")
        await until("read anew") { $0.open?.phase == .ready }
        XCTAssertTrue(engine.send("again", to: ref))
        await until("no more") { $0.open?.undone == false }
    }

    func testCompactionThatFailsIsSaid() async {
        await ready()
        agents.edit { $0.fail["POST /agents/compact"] = .init(status: 409, code: "not_supported_by_computer") }
        engine.compact(ref)
        await until("the notice") { $0.notice == AgentsNotice(id: $0.notice?.id ?? 0, what: .compact, problem: .notSupported) }
    }

    func testCommandsAreReadOnce() async {
        await ready()
        agents.edit { $0.commands = [["name": "review", "description": "Reviews the change"]] }
        engine.loadCommands(ref)
        engine.loadCommands(ref)
        await until("the commands") { $0.open?.commands == [AgentSlash(name: "review", detail: "Reviews the change")] }
        XCTAssertEqual(agents.calls("GET /agents/commands").count, 1)
    }
}
#endif
