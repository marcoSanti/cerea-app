#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

@MainActor
final class CodeFolderTests: CodeModelCase {
    private let ref = AgentRef(computer: "c1", agent: "s1")

    func testAFolderIsCompletedAndOpened() async {
        server.on("GET /workspaces/folders", json: ["items": [["path": "/home", "name": "home", "leadsToRoot": true]]])
        server.on("POST /workspaces", json: ["id": "w2", "name": "app", "path": "/home/ada/app"], status: 201)
        let model = AddFolderModel(context, computer: "c1")
        await model.complete()
        model.pick(model.suggestions[0])
        XCTAssertEqual(model.path, "/home/")
        model.path = "  /home/ada/app "
        let made = await model.add()
        XCTAssertEqual(made?.id, "w2")
        XCTAssertEqual(server.calls("POST /workspaces").first?.body["path"] as? String, "/home/ada/app")
        XCTAssertNil(server.calls("POST /workspaces").first?.body["title"])
    }

    func testARefusedFolderSaysWhy() async {
        server.on("POST /workspaces", .json(#"{"status":409,"code":"refused_by_computer","detail":"Outside the allowed folders."}"#, status: 409))
        let model = AddFolderModel(context, computer: "c1")
        model.path = "/etc"
        let made = await model.add()
        XCTAssertNil(made)
        XCTAssertEqual(model.problem, .server("Outside the allowed folders."))
    }

    func testAWorktreeWithChangesCanOnlyBeForced() async {
        server.on("DELETE /workspaces", Scripted.problem(409, "worktree_has_changes"), Scripted.done)
        let model = FolderActionsModel(context, computer: "c1", folder: "w1")
        let first = await model.remove(worktreeToo: true)
        XCTAssertFalse(first)
        XCTAssertTrue(model.mayForce)
        XCTAssertNil(server.calls("DELETE /workspaces")[0].query["force"])
        let second = await model.remove(worktreeToo: true, force: true)
        XCTAssertTrue(second)
        XCTAssertEqual(server.calls("DELETE /workspaces")[1].query["force"], "true")
    }

    func testAForkCopiesOnlyInTheSameFolder() async {
        server.on("GET /workspaces", json: ["items": [["id": "w1", "name": "a", "path": "/a"], ["id": "w2", "name": "b", "path": "/b"]]])
        server.on("GET /agents/engines/modes", json: ["items": [["id": "build", "label": "Build"]]])
        server.on("GET /agents/engines/models", json: ["items": []])
        server.on("POST /agents/handoff", json: ["computerId": "c1", "agent": ["id": "s2", "workspaceId": "w1", "engineId": "e", "title": "Fork: x", "state": "idle"]], status: 201)
        let model = ForkModel(context, ref: ref, engine: "e", folder: "w1", mode: "build", model: nil, upto: "m3", canCopy: true)
        await model.load()
        XCTAssertTrue(model.copies)
        XCTAssertFalse(model.ready)
        model.prompt = "Go on"
        model.choose(folder: "w2")
        XCTAssertFalse(model.copies)
        model.choose(folder: "w1")
        let made = await model.submit()
        XCTAssertEqual(made, AgentRef(computer: "c1", agent: "s2"))
        let body = server.calls("POST /agents/handoff").first?.body
        XCTAssertEqual(body?["native"] as? Bool, true)
        XCTAssertEqual(body?["uptoMessageId"] as? String, "m3")
        XCTAssertEqual(body?["carry"] as? Bool, true)
        XCTAssertNil(body?["targetComputerId"])
    }

    func testAConnectorThatIsRefusedStaysAsItWas() async {
        server.on("GET /agents/session-connectors", json: ["options": [["key": "a", "name": "A"], ["key": "b", "name": "B"]], "selected": ["a"]])
        server.on("PUT /agents/session-connectors", Scripted.problem(400, "invalid_request"))
        let model = SessionConnectorsModel(context, ref: ref)
        await model.load()
        await model.set("b", on: true)
        XCTAssertEqual(model.selected, ["a"])
        XCTAssertNotNil(model.problem)
        XCTAssertEqual(server.calls("PUT /agents/session-connectors").first?.body["keys"] as? [String], ["a", "b"])
    }

    func testAnExceptionIsRemovedAndTheRulesReadAgain() async {
        server.on("GET /agents/rules", json: ["rules": [], "exceptions": [["id": "r1", "permission": "bash", "patterns": ["ls *"]]]])
        server.on("DELETE /agents/rules", Scripted.done)
        let model = SessionRulesModel(context, ref: ref)
        await model.load()
        server.on("GET /agents/rules", json: ["rules": [], "exceptions": []])
        await model.remove("r1")
        XCTAssertEqual(model.rules?.exceptions.count, 0)
        XCTAssertEqual(server.calls("DELETE /agents/rules").first?.query["ruleId"], "r1")
    }
}
#endif
