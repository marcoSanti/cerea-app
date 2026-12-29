#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// The fold of a session's stream, on recorded event sequences.
final class AgentTimelineTests: XCTestCase {
    private typealias F = Frames

    private func started() -> TimelineFold {
        var fold = TimelineFold()
        fold.apply([F.event("reset", [:], id: "e:-1"), F.message(F.user("u1", "Hi", messageId: "m1")),
                    F.message(F.assistant("a1", [F.part("p0", "Hel", complete: false)])),
                    F.ready(hasMore: true, before: "u1", id: "e:4"), F.event("caughtUp", [:])])
        return fold
    }

    func testASnapshotAndLivePartsBuildTheTranscript() {
        var fold = TimelineFold()
        fold.apply([F.event("reset", [:], id: "e:-1"), F.message(F.user("u1", "Hi"))])
        XCTAssertFalse(fold.loaded)
        XCTAssertTrue(fold.rebuilding)
        fold.apply([F.ready(id: "e:2"), F.event("caughtUp", [:]),
                    F.message(F.assistant("a1")),
                    F.event("partStart", ["messageId": "a1", "index": 0, "part": ["id": "p0", "type": "text"]]),
                    F.event("partDelta", ["messageId": "a1", "id": "p0", "text": "Hel"]),
                    F.event("partDelta", ["messageId": "a1", "id": "p0", "text": "lo"], id: "e:6"),
                    F.event("partEnd", ["messageId": "a1", "id": "p0", "complete": true])])
        XCTAssertTrue(fold.loaded)
        XCTAssertEqual(fold.texts, ["Hi", "Hello"])
        XCTAssertTrue(fold.messages[1].message.parts[0].complete)
        XCTAssertEqual(fold.lastEventID, "e:6")
    }

    /// The id is kept as it is, and an event without one leaves it.
    func testTheLastEventIDIsOpaque() {
        var fold = started()
        XCTAssertEqual(fold.lastEventID, "e:4")
        fold.apply([F.event("usage", ["used": 10, "max": 100])])
        XCTAssertEqual(fold.lastEventID, "e:4")
        fold.apply([F.event("queued", ["queued": []], id: "ep:9:a%201::k")])
        XCTAssertEqual(fold.lastEventID, "ep:9:a%201::k")
    }

    /// A resume sends whole messages: a delta already applied is not applied again.
    func testAResumeReplacesMessagesSoThatNoDeltaIsTwice() {
        var fold = started()
        fold.apply([F.event("partDelta", ["messageId": "a1", "id": "p0", "text": "lo"])])
        XCTAssertEqual(fold.texts, ["Hi", "Hello"])
        // The connection is cut and resumed from e:4.
        fold.connecting()
        fold.apply([F.message(F.assistant("a1", [F.part("p0", "Hello!")])), F.ready(hasMore: nil, id: "e:9")])
        XCTAssertEqual(fold.texts, ["Hi", "Hello!"])
        XCTAssertFalse(fold.caughtUp)
        // What a resume does not say stands.
        XCTAssertTrue(fold.hasMore)
        XCTAssertEqual(fold.before, "u1")
    }

    func testOlderPagesAreKeptOverAResetThatHoldsTheirNewestMessage() throws {
        var fold = started()
        let page = AgentMessagePage(items: [wire(F.user("u0", "Before")), wire(F.assistant("a0", [F.part("p0", "Yes")]))],
                                    hasMore: true, before: "u0")
        XCTAssertTrue(fold.prepend(page, asked: "u1"))
        XCTAssertEqual(fold.ids, ["u0", "a0", "u1", "a1"])
        // A tool call: the server resets, with a newest page that starts at u1.
        fold.apply([F.event("reset", [:], id: "e:-1"), F.message(F.user("u1", "Hi")),
                    F.message(F.assistant("a1", [F.part("p0", "Done")])), F.message(F.user("u2", "Next"))])
        // Nothing is shown half way.
        XCTAssertTrue(fold.rebuilding)
        fold.apply([F.ready(hasMore: true, before: "u1", id: "e:20")])
        XCTAssertEqual(fold.ids, ["u0", "a0", "u1", "a1", "u2"])
        XCTAssertEqual(fold.before, "u0")
        XCTAssertEqual(fold.texts[3], "Done")
    }

    func testOlderPagesAreDroppedWhenTheNewestDoNotReachThem() {
        var fold = started()
        fold.apply([F.event("reset", [:], id: "e:-1"), F.message(F.user("u7", "Much later")),
                    F.ready(hasMore: true, before: "u7", id: "e:30")])
        XCTAssertEqual(fold.ids, ["u7"])
        XCTAssertEqual(fold.before, "u7")
    }

    /// A connection lost half way through a snapshot gets another `reset`: what was held before the
    /// first one still counts.
    func testASecondResetBeforeReadyKeepsWhatWasHeld() {
        var fold = started()
        fold.apply([F.event("reset", [:], id: "e:-1"), F.event("reset", [:], id: "e:-1"),
                    F.message(F.assistant("a1", [F.part("p0", "Hello")])), F.ready(hasMore: true, before: "a1")])
        XCTAssertEqual(fold.ids, ["u1", "a1"])
        XCTAssertEqual(fold.before, "u1")
    }

    func testAPageAskedForBeforeAResetIsNotAdded() {
        var fold = started()
        fold.apply([F.event("reset", [:], id: "e:-1"), F.message(F.user("u9", "New")), F.ready(hasMore: true, before: "u9")])
        XCTAssertFalse(fold.prepend(AgentMessagePage(items: [wire(F.user("u0", "Old"))], hasMore: false), asked: "u1"))
        XCTAssertEqual(fold.ids, ["u9"])
    }

    func testUpdatesAreReplacedByTypeSubtypeAndIdAndKeepTheirPlace() {
        var fold = started()
        var first = F.call("t1", "bash", [:], message: "a1")
        first["afterPart"] = 1
        fold.apply([F.event("tool", first),
                    F.event("tool", F.call("t1", "bash", ["command": "ls"], message: "a1")),
                    F.event("tool", F.result("t1", "a b", message: "a1"))])
        let updates = fold.messages[1].message.updates
        XCTAssertEqual(updates.map(\.subtype), ["call", "result"])
        XCTAssertEqual(updates[0].afterPart, 1)
        XCTAssertEqual(updates[0].tool?.call?.parameters?["command"], .string("ls"))
    }

    func testAnApprovalIsReplacedWhereItIsAndALooseOneIsKeptBeside() {
        var fold = started()
        let revision = fold.askRevision
        // One of the session, with its message; one of a sub-agent, with none.
        fold.apply([F.event("approval", F.ask("q1", message: "a1")), F.event("approval", F.ask("q2", agent: "child"))])
        XCTAssertEqual(fold.messages[1].message.updates.count, 1)
        XCTAssertEqual(fold.looseAsks.map(\.id), ["q2"])
        XCTAssertGreaterThan(fold.askRevision, revision)
        fold.apply([F.event("approval", F.ask("q1", state: "closed")), F.event("approval", F.ask("q2", state: "closed", agent: "child"))])
        XCTAssertEqual(fold.messages[1].message.updates.compactMap(TimelineFold.ref).map(\.state), ["closed"])
        XCTAssertEqual(fold.looseAsks.compactMap(TimelineFold.ref).map(\.state), ["closed"])
        // The same id of another session is another ask.
        fold.apply([F.event("approval", F.ask("q1", agent: "child"))])
        XCTAssertEqual(fold.looseAsks.count, 2)
        XCTAssertEqual(fold.messages[1].message.updates.compactMap(TimelineFold.ref).map(\.state), ["closed"])
        // A reset drops them all.
        fold.apply([F.event("reset", [:]), F.ready()])
        XCTAssertTrue(fold.looseAsks.isEmpty)
    }

    func testStateQueuedUsageAndSubagents() {
        var fold = started()
        fold.apply([F.event("state", ["state": "running", "serverNow": 1, "retry": ["attempt": 2, "message": "busy"]]),
                    F.event("queued", ["queued": [["messageId": "m2", "text": "then this", "files": 1]]]),
                    F.event("usage", ["used": 25, "max": 100]), F.event("subagent", ["agentId": "child"])])
        XCTAssertEqual(fold.state?.retry?.attempt, 2)
        XCTAssertEqual(fold.queued.map(\.messageId), ["m2"])
        XCTAssertEqual(fold.usage?.used, 25)
        XCTAssertEqual(fold.subagentRevision, 1)
        XCTAssertEqual(fold.apply(F.event("reauth_required", ["code": "reauth_required"])), .lapsed)
    }

    func testWhatItDoesNotKnowIsIgnored() {
        var fold = started()
        let before = fold.messages
        XCTAssertEqual(fold.apply(F.event("hologram", ["messageId": "a1"])), .ignored)
        XCTAssertEqual(fold.apply(ServerSentEvent(event: "message", data: "not json")), .ignored)
        XCTAssertEqual(fold.apply(F.event("partDelta", ["messageId": "nobody", "id": "p0", "text": "x"])), .ignored)
        XCTAssertEqual(fold.messages, before)
    }

    private func wire(_ value: [String: Any]) -> AgentWireMessage {
        try! JSONDecoder().decode(AgentWireMessage.self, from: Data(object(value).utf8))
    }
}
#endif

/// Sub-agents and started sessions under their session, per folder.
final class AgentNestingTests: XCTestCase {
    private func ref(_ id: String) -> AgentRef { AgentRef(computer: "c", agent: id) }
    private func row(_ id: String, folder: String = "f", by: String? = nil) -> AgentRow {
        var row = AgentRow(id: ref(id), title: id, computer: "laptop", folder: folder, folderID: folder)
        row.startedBy = by.map { ref($0) }
        return row
    }
    private func sub(_ id: String, of parent: String, folder: String = "f") -> AgentSubRow {
        AgentSubRow(id: ref(id), title: id, folderID: folder, parent: ref(parent))
    }
    private func tree(_ rows: [AgentRow], _ subs: [AgentSubRow], folder: String = "f", show: Bool = true) -> [AgentNode] {
        AgentNesting.folder(folder, computer: "c", rows: rows, subagents: subs, showSubagents: show)
    }

    func testAChainIsFlattenedUnderItsFirstAndAStrayKeepsItsFolderAndSaysWhoseItIs() {
        let rows = [row("a"), row("b", by: "a"), row("other", folder: "g")]
        let subs = [sub("s", of: "b"), sub("away", of: "other"), sub("lost", of: "nobody")]
        let nodes = tree(rows, subs)
        XCTAssertEqual(nodes.map(\.id.agent), ["a", "away", "lost"])
        XCTAssertEqual(nodes[0].children.map(\.id.agent), ["b", "s"])
        XCTAssertEqual(nodes[0].children.map(\.kind), [.started, .subagent])
        XCTAssertEqual([nodes[1].from, nodes[2].from], ["other", ""])
    }

    func testHiddenSubagentsAreLeftOutAndSessionsThatStartedEachOtherStayOnTheirOwn() {
        let rows = [row("a", by: "b"), row("b", by: "a")]
        XCTAssertEqual(tree(rows, [sub("s", of: "a")], show: false).map(\.id.agent), ["a", "b"])
    }

    func testOnlyTheFirstOnesAndTheOneOnScreenAreShown() {
        let node = tree([row("a")], (1...5).map { sub("s\($0)", of: "a") })[0]
        XCTAssertEqual(AgentNesting.visible(node, all: false, current: ref("s4")).map(\.id.agent), ["s1", "s2", "s4"])
        XCTAssertEqual(AgentNesting.visible(node, all: true, current: nil).count, 5)
    }
}
