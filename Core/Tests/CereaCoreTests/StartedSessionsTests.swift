#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

private final class AskedRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [(route: String, query: [String: String])] = []
    func add(_ route: String, _ query: [String: String]) { lock.lock(); list.append((route, query)); lock.unlock() }
    var all: [(route: String, query: [String: String])] { lock.lock(); defer { lock.unlock() }; return list }
}

private func started(_ agent: String, chat: String = "c1") -> String {
    #"{"computerId":"m1","computer":"Laptop","agentId":"\#(agent)","title":"T","conversationId":"\#(chat)","state":"brand_new","computerOffline":false,"usedByAnotherConversation":false}"#
}

@MainActor
final class StartedSessionsQuestionTests: XCTestCase {
    private let asked = AskedRequests()

    private func context(revision: Int = 6, agents: Bool = true, status: Int = 200,
                         items: String = "") throws -> PageContext {
        let asked = asked
        return try XCTUnwrap(PageContext.sample(features: ["agents": agents], revision: revision) { _, path, query in
            asked.add(path, query)
            return (status, #"{"items":[\#(items)],"status":\#(status),"code":"not_found"}"#)
        })
    }

    private let ids = (0..<250).map { String(format: "%024x", $0) }

    func testAsksAboutAHundredAtATime() async throws {
        XCTAssertEqual(StartedScope.projects(ids).parts.count, 3)
        XCTAssertEqual(StartedScope.all.parts, [.all])
        let question = StartedSessionsQuestion(try context(), .chats(ids))
        XCTAssertTrue(question.checking)
        XCTAssertEqual(question.decision, .nothing, "nothing is sent before the answer")
        await question.check()
        let sizes = asked.all.map { $0.query["conversationIds"]!.split(separator: ",").count }
        XCTAssertEqual(sizes.sorted(), [50, 100, 100])
    }

    func testNoSessionsAskNothing() async throws {
        let question = StartedSessionsQuestion(try context(), .all)
        await question.check()
        XCTAssertEqual(question.phase, .ready)
        XCTAssertEqual(question.decision, .nothing)
        XCTAssertEqual(asked.all.first?.query, ["all": "true"])
    }

    func testListedSessionsAreDeletedUnlessKept() async throws {
        let question = StartedSessionsQuestion(try context(items: started("s1") + "," + started("s2", chat: "c2")),
                                               .chats(["c1", "c2"]))
        await question.check()
        XCTAssertFalse(question.keep)
        XCTAssertEqual(question.items.first?.state?.raw, "brand_new")
        XCTAssertNil(question.items.first?.state?.known)
        XCTAssertEqual(question.decision.agents, .delete)
        XCTAssertEqual(question.decision.going(chats: ["c2"]), [AgentRef(computer: "m1", agent: "s2")])
        XCTAssertEqual(question.decision.going().count, 2)
        question.keep = true
        XCTAssertEqual(question.decision.agents, .keep)
        XCTAssertEqual(question.decision.going(), [])
    }

    func testAFailedCheckKeepsUntilUnticked() async throws {
        let question = StartedSessionsQuestion(try context(status: 404), .projects(["p1"]))
        await question.check()
        XCTAssertEqual(question.phase, .failed)
        XCTAssertTrue(question.keep)
        XCTAssertEqual(question.decision.agents, .keep)
        question.keep = false
        XCTAssertEqual(question.decision.agents, .delete)
        XCTAssertTrue(question.decision.unlisted)
    }

    func testAnEntryThatCannotBeReadFailsTheCheck() async throws {
        let question = StartedSessionsQuestion(try context(items: started("s1") + #",{"agentId":"s2"}"#), .all)
        await question.check()
        XCTAssertEqual(question.phase, .failed)
        XCTAssertEqual(question.items, [])
    }

    func testAnOlderServerOrNoAgentsAsksNothing() async throws {
        for context in [try context(revision: 5), try context(agents: false)] {
            let question = StartedSessionsQuestion(context, .all)
            XCTAssertFalse(question.checking)
            await question.check()
            XCTAssertEqual(question.decision, .nothing)
        }
        // A chat still being made is not asked about.
        XCTAssertFalse(StartedSessionsQuestion(try context(), .chats(["new-1"])).checking)
        XCTAssertFalse(StartedSessionsQuestion(nil, .all).checking)
        XCTAssertEqual(asked.all.count, 0)
    }
}

@MainActor
final class StartedSessionsAPITests: APITestCase {
    func testTheCheckStopsAtItsLimit() async throws {
        routes { r in
            guard r.route == "/agents/started" else { return nil }
            Thread.sleep(forTimeInterval: 3)
            return .json(#"{"items":[]}"#)
        }
        let context = PageContext(client: client, engine: nil)
        context.features = ["agents": true]
        context.revision = 6
        let question = StartedSessionsQuestion(context, .all, limit: 0.3, patience: 0.05)
        let began = Date()
        await question.check()
        XCTAssertLessThan(Date().timeIntervalSince(began), 2)
        XCTAssertEqual(question.phase, .failed)
        XCTAssertTrue(question.keep)
        XCTAssertTrue(question.slow)
    }

    func testTheChoiceIsSentOnlyWhenThereIsOne() async throws {
        let asked = AskedRequests()
        routes { r in
            asked.add(r.method + " " + r.route, r.query)
            return .json("{}")
        }
        try await client.delete(conversation: "a")
        try await client.delete(conversation: "a", agents: .keep)
        try await client.delete(project: "p", keepConversations: false, agents: .delete)
        try await client.deleteAllConversations()
        try await client.detachAgent(AgentRef(computer: "m1", agent: "s1"))
        XCTAssertEqual(asked.all.map(\.query), [[:], ["agents": "keep"], ["agents": "delete"],
                                                ["confirm": "delete-all"], ["computerId": "m1", "agentId": "s1"]])
        XCTAssertEqual(asked.all.last?.route, "DELETE /agents/conversations")
    }
}

/// Which sessions belong to which chat, and what becomes of them.
@MainActor
final class OwnedSessionsTests: AgentsEngineCase {
    private let archived: [String: Any] = ["computerId": "c1", "agentId": "s1", "conversationId": "chat1", "archived": true]

    /// A server of the revision from which chats own sessions: what it is read before sign-in is kept.
    private func newer() throws {
        fake.set { $0.revision = 6 }
        let clock = clock
        client = CereaClient(session: try SignInSession(server: fake.address, store: TokenStore(directory: dir + "/sign-in"),
                                                        now: { clock.now }, sleep: { clock.sleep($0) }))
    }

    private func rows() -> [String: AgentRow] {
        Dictionary(uniqueKeysWithValues: engine.state.sessions.map { ($0.id.agent, $0) })
    }

    func testArchivedAndKeptSessionsAreInheritedDownTheChain() async throws {
        var started = FakeAgents.agent("s2", "Started by s1")
        started["startedBy"] = ["agentId": "s1"]
        var kept = FakeAgents.agent("s3", "Kept")
        kept["startedBy"] = ["agentId": "s1"]
        var below = FakeAgents.agent("s4", "Below the kept one")
        below["startedBy"] = ["agentId": "s3"]
        var working = FakeAgents.agent("s5", "At work", state: "running")
        working["startedBy"] = ["agentId": "s1"]
        agents.agents["c1"] = [FakeAgents.agent("s1", "Root"), started, kept, below, working,
                               FakeAgents.agent("sub", "Sub", parent: "s2"), FakeAgents.agent("sub5", "Sub", parent: "s5")]
        agents.links = [archived, ["computerId": "c1", "agentId": "s3", "conversationId": "", "detached": true]]
        try newer()
        serve(); make()
        await until { $0.sessions.count == 5 }
        XCTAssertEqual(agents.calls("GET /agents/conversations").last?.query["includeArchived"], "true")
        XCTAssertEqual(agents.calls("GET /agents/conversations").last?.query["includeDetached"], "true")
        let rows = rows()
        for id in ["s1", "s2"] {
            XCTAssertEqual(rows[id]?.chatID, "chat1")
            XCTAssertEqual(rows[id]?.putAway, true)
            XCTAssertEqual(rows[id]?.ownRow, false)
            XCTAssertEqual(rows[id]?.canKeep, true)
        }
        for id in ["s3", "s4"] {
            XCTAssertNil(rows[id]?.chatID)
            XCTAssertEqual(rows[id]?.putAway, false)
            XCTAssertEqual(rows[id]?.canKeep, false)
        }
        XCTAssertEqual(rows["s5"]?.putAway, false, "it works")
        XCTAssertEqual(rows["s5"]?.ownRow, true, "its chat has no row")
        XCTAssertEqual(engine.state.subagents.map(\.id.agent), ["sub5"])

        // Unarchived, they are its chat's again.
        agents.edit { $0.links = [["computerId": "c1", "agentId": "s1", "conversationId": "chat1"]] }
        engine.chatsChanged()
        await until { $0.sessions.allSatisfy { !$0.putAway } && $0.subagents.count == 2 }
    }

    func testAnOlderServerIsNotAskedForMore() async throws {
        agents.links = [["computerId": "c1", "agentId": "s1", "conversationId": "chat1"]]
        serve(); make()
        await until { $0.sessions.first?.chatID == "chat1" }
        XCTAssertEqual(agents.calls("GET /agents/conversations").last?.query["includeArchived"], nil)
        XCTAssertEqual(rows()["s1"]?.canKeep, false)
        XCTAssertEqual(rows()["s1"]?.putAway, false)
        XCTAssertEqual(rows()["s1"]?.ownRow, false)
    }

    func testDeletedSessionsLeaveAtOnceAndReturnWhenTheDeleteFails() async throws {
        agents.agents["c1"] = [FakeAgents.agent("s1", "Root"), FakeAgents.agent("sub", "Sub", parent: "s1")]
        serve(); make()
        await until { $0.sessions.count == 1 && $0.subagents.count == 1 }
        engine.hide([ref])
        await until { $0.sessions.isEmpty && $0.subagents.isEmpty }
        engine.settle([ref], deleted: false)
        await until { $0.sessions.count == 1 && $0.subagents.count == 1 }
        // Gone with their chat: also from a computer that is not read again.
        agents.edit { $0.computers = [FakeAgents.computer("c1", "Laptop", online: false)] }
        engine.readComputers()
        await until { $0.computers.first?.status == .offline }
        engine.hide([ref])
        engine.settle([ref], deleted: true)
        await until { $0.sessions.isEmpty }
    }

    func testKeepingASessionAsItsOwn() async throws {
        agents.links = [["computerId": "c1", "agentId": "s1", "conversationId": "chat1"]]
        let agents = agents
        agents.other = { route, _, _ in
            guard route == "DELETE /agents/conversations" else { return nil }
            agents.links = [["computerId": "c1", "agentId": "s1", "conversationId": "", "detached": true]]
            return .init(status: 204)
        }
        try newer()
        serve(); make()
        await until { $0.sessions.first?.canKeep == true }
        engine.keepAsOwn(ref)
        await until { $0.sessions.first.map { $0.chatID == nil && !$0.canKeep } == true }
        agents.edit { $0.fail["DELETE /agents/conversations"] = .init(status: 500, code: "internal") }
        engine.keepAsOwn(ref)
        await until { $0.notice?.what == .keepOwn }
    }
}

/// A delete of chats, with the engine of the chats.
@MainActor
final class DeleteWithSessionsTests: EngineTestCase {
    private let shown = SessionsDecision(agents: .delete, items: [
        StartedAgent(computerId: "m1", agentId: "s1", conversationId: "a"),
    ])

    func testTheChoiceGoesWithTheDeleteAndAFailedOneDeletesNothing() async throws {
        let asked = AskedRequests()
        fake.set { [chats] server in
            server.routes = { r in
                if r.method == "DELETE" {
                    asked.add(r.route, r.query)
                    if r.route.hasSuffix("conversations/b") { return .json(#"{"code":"internal","status":500}"#, status: 500) }
                }
                return chats.handle(r)
            }
        }
        await signIn()
        let failed = await engine.act(.delete, on: ["b"], sessions: shown)
        XCTAssertEqual(failed, ["b"])
        XCTAssertEqual(asked.all.last?.query, ["agents": "delete"])
        XCTAssertFalse(engine.isDeleted("b"))
        engine.dismissNotice()
        var told: [String] = []
        engine.delete("b") { told.append("b") }
        await until { $0.notice != nil && $0.sidebar.chats.contains { $0.id == "b" } }
        XCTAssertEqual(asked.all.count, 2)
        XCTAssertEqual(asked.all.last?.query, [:], "nothing was asked, so nothing is sent")
        engine.delete("a", sessions: shown) { told.append("a") }
        await until { $0.sidebar.chats.map(\.id) == ["b"] }
        for _ in 0..<500 where asked.all.count < 3 { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(asked.all.last?.query, ["agents": "delete"])
        for _ in 0..<500 where told.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(told, ["a"], "a chat whose delete failed keeps its draft")
    }
}
#endif
