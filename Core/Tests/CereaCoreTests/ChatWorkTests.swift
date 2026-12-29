#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// The helpers and tasks of a chat, their transcripts, and the memory cards.
final class ChatWorkTests: APITestCase {
    private func reply(_ updates: [String], status: String = "done") throws -> [LiveBlock] {
        let json = #"{"id":"a","role":"assistant","status":"\#(status)","parts":[],"updates":[\#(updates.joined(separator: ","))]}"#
        let message = try JSONDecoder().decode(Message.self, from: Data(json.utf8))
        return TranscriptBuilder().messages(tree: MessageTree([message]), path: [message])[0].blocks
    }

    private let call = #"{"type":"tool","subtype":"call","id":"u","afterPart":0,"tool":{"uuid":"u","builtin":true,"call":{"name":"delegate","parameters":{"title":"Look"}}}}"#

    private func agent(_ status: String) -> String {
        #"{"type":"subAgent","id":"u","afterPart":0,"subAgent":{"uuid":"u","title":"Look","model":"m","status":"\#(status)","activity":"Reading","steps":[{"tool":"web_search","label":"Searched","outcome":"refused"}]}}"#
    }

    private func first(_ blocks: [LiveBlock]) -> LiveSubAgent? {
        if blocks.count == 1, case .subAgent(let agent) = blocks[0] { return agent }
        return nil
    }

    func testAHelpersCardStandsForItsCallAndSaysWhatItFound() throws {
        let result = #"{"type":"tool","subtype":"result","id":"u","afterPart":0,"tool":{"uuid":"u","result":{"status":"success","outputs":[{"text":"Found it."}]}}}"#
        let done = try XCTUnwrap(first(try reply([call, agent("done"), result])))
        XCTAssertEqual(done.answer, "Found it.")
        XCTAssertEqual(done.phase, .done)
        XCTAssertEqual(done.model, "m")
        XCTAssertTrue(done.steps[0].refused)
        XCTAssertNil(done.activity)
        XCTAssertEqual(first(try reply([call, agent("running")], status: "running"))?.phase, .working)
        XCTAssertEqual(first(try reply([call, agent("running")], status: "running"))?.activity, "Reading")
        XCTAssertEqual(first(try reply([call, agent("running")]))?.phase, .stopped, "nobody is writing it any more")
        XCTAssertEqual(first(try reply([call, agent("waiting")]))?.phase, .waiting)
        XCTAssertNil(first(try reply([call, agent("background"), result]))?.answer)
    }

    func testMemoryCardsAndWhatUndoingAsks() throws {
        let blocks = try reply([#"{"type":"memory","id":"1","afterPart":0,"memory":{"uuid":"x","action":"remembered","text":"Likes tea","memoryId":"m1"}}"#])
        guard case .memory(let memory) = blocks.first else { return XCTFail() }
        XCTAssertEqual(MemoryUndo(memory)?.path, ["memories", "m1"])
        func undo(_ json: String) throws -> MemoryUndo? { MemoryUndo(try JSONDecoder().decode(MemoryUpdate.self, from: Data(json.utf8))) }
        XCTAssertEqual(try undo(#"{"uuid":"1","action":"forgot","text":"t","scope":"project","projectId":"p"}"#)?.path, ["projects", "p", "memory"])
        XCTAssertEqual(try undo(#"{"uuid":"1","action":"forgot","text":"t"}"#)?.text, "t")
        XCTAssertEqual(try undo(#"{"uuid":"1","action":"file_added","text":"f","documentId":"d","projectId":"p"}"#)?.path, ["projects", "p", "files", "d"])
        XCTAssertEqual(try undo(#"{"uuid":"1","action":"file_added","text":"f","documentId":"d","scope":"knowledge_base","knowledgeBaseId":"k"}"#)?.path, ["knowledge-bases", "k", "documents", "d"])
        XCTAssertNil(try undo(#"{"uuid":"1","action":"file_replaced","text":"f","documentId":"d","projectId":"p"}"#))
        XCTAssertNil(try undo(#"{"uuid":"1","action":"remembered","text":"t"}"#))
        XCTAssertNil(try undo(#"{"uuid":"1","action":"remembered","text":"t","memoryId":"m","scope":"project"}"#), "no project named")
    }

    private func subAgent(_ uuid: String, _ status: String) -> [String: Any] {
        ["uuid": uuid, "messageId": "a", "title": uuid, "model": "m", "kind": "delegate", "status": status,
         "truncated": false, "createdAt": "x", "updatedAt": "t1"]
    }

    private func task(_ id: String, _ state: String, movedFrom: String? = nil) -> [String: Any] {
        var out: [String: Any] = ["id": id, "conversationId": "c", "title": id, "state": state, "runs": 1,
                                  "createdAt": "x", "updatedAt": "x"]
        out["movedFrom"] = movedFrom
        return out
    }

    @MainActor func testListsAChatsWorkAndStopsATask() async throws {
        let stopped = Counter()
        let agents = object(["items": [subAgent("one", "done"), subAgent("moved", "done")]])
        let running = object(["items": [task("t", "running", movedFrom: "moved")]])
        let cancelled = object(["items": [task("t", "cancelled", movedFrom: "moved")]])
        let one = object(task("t", "cancelled"))
        routes { request in
            switch request.route {
            case "/conversations/c/subagents": return .json(agents)
            case "/conversations/c/tasks": return .json(stopped.value == 0 ? running : cancelled)
            case "/conversations/c/tasks/t/cancel": _ = stopped.next(); return .json(one)
            default: return nil
            }
        }
        let model = ChatWorkModel(PageContext(client: client, engine: nil), conversation: "c")
        await model.load()
        XCTAssertEqual(model.phase, .loaded)
        XCTAssertEqual(model.subAgents.map(\.uuid), ["one"], "one moved to the background is its task")
        XCTAssertTrue(model.running)
        await model.stop(task: "t")
        XCTAssertEqual(model.tasks.first?.state.known, .cancelled)
        XCTAssertFalse(model.running)
    }

    @MainActor func testReadsATranscriptOverPagesAndAgain() async throws {
        let first = object(["subAgent": subAgent("u", "done"),
                            "transcript": ["items": [["kind": "asked", "text": "do"]], "nextCursor": "n"]])
        let second = object(["subAgent": subAgent("u", "done"),
                             "transcript": ["items": [["kind": "wrote", "text": "done"]], "nextCursor": NSNull()]])
        let same = object(["subAgent": subAgent("u", "done"), "unchanged": true,
                           "transcript": ["items": [], "nextCursor": NSNull()]])
        routes { request in
            guard request.route == "/conversations/c/subagents/u" else { return nil }
            if request.query["since"] != nil { return .json(same) }
            return .json(request.query["cursor"] == nil ? first : second)
        }
        let model = WorkTranscriptModel(PageContext(client: client, engine: nil), conversation: "c", subject: .subAgent("u"))
        await model.load()
        XCTAssertEqual(model.entries.map(\.text), ["do", "done"])
        await model.load()
        XCTAssertEqual(model.entries.count, 2, "unchanged keeps what is held")
    }
}
#endif
