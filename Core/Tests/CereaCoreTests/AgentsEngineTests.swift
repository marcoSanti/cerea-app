#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

@MainActor
final class AgentsListTests: AgentsEngineCase {
    func testSessionsOfOneComputerDoNotWaitForAnother() async throws {
        agents.computers = [FakeAgents.computer("c1", "Laptop"), FakeAgents.computer("c2", "Server"),
                            FakeAgents.computer("c3", "Away", online: false)]
        agents.agents["c2"] = [FakeAgents.agent("s9", "Slow one")]
        let gate = DispatchSemaphore(value: 0)
        agents.gates["GET /agents c2"] = gate
        serve(); make()
        await until { $0.sessions.map(\.title) == ["Fix the build"] }
        XCTAssertEqual(engine.state.computers.map(\.status), [.online, .online, .offline])
        XCTAssertTrue(agents.calls("GET /agents").allSatisfy { $0.query["computerId"] != "c3" })
        gate.signal()
        await until { $0.sessions.count == 2 }
    }

    func testAListThatIsNotWholeKeepsWhatIsHeld() async throws {
        agents.agents["c1"] = [FakeAgents.agent("s1", "One"), FakeAgents.agent("s2", "Two")]
        serve(); make()
        await until { $0.sessions.count == 2 }
        agents.edit { $0.partial = ["c1"]; $0.agents["c1"] = [FakeAgents.agent("s1", "One, renamed")] }
        engine.reload()
        await until { $0.sessions.contains { $0.title == "One, renamed" } }
        XCTAssertEqual(engine.state.sessions.count, 2)
        agents.edit { $0.partial = [] }
        engine.reload()
        await until { $0.sessions.count == 1 }
    }

    /// A failed session marks its own row only; beside others it does not hide what they do.
    func testAFailedSessionDoesNotMarkItsChat() async throws {
        agents.agents["c1"] = [FakeAgents.agent("f1", "Alone", state: "error"),
                               FakeAgents.agent("f2", "Beside one that works", state: "error"),
                               FakeAgents.agent("w2", "Works", state: "running"),
                               FakeAgents.agent("w3", "Works too", state: "running"),
                               FakeAgents.agent("n3", "Asks", state: "waiting_approval")]
        agents.links = [("f1", "chat1"), ("f2", "chat2"), ("w2", "chat2"), ("w3", "chat3"), ("n3", "chat3")].map {
            ["computerId": "c1", "agentId": $0.0, "conversationId": $0.1]
        }
        serve(); make()
        await until { $0.sessions.count == 5 && $0.sessions.allSatisfy { $0.chatID != nil } }
        let rows = Dictionary(uniqueKeysWithValues: engine.state.sessions.map { ($0.id.agent, $0.mark) })
        XCTAssertEqual(rows["f1"], .failed)
        XCTAssertEqual(rows["f2"], .failed)
        XCTAssertEqual(engine.state.chatMarks, ["chat2": .working, "chat3": .needsYou])
    }

    func testMarksChatsAndSubAgents() async throws {
        var started = FakeAgents.agent("s2", "Started by s1")
        started["startedBy"] = ["agentId": "s1"]
        var elsewhere = FakeAgents.agent("s3", "Started from another computer", state: "error")
        elsewhere["startedBy"] = ["agentId": "s1", "computerId": "other"]
        agents.agents["c1"] = [FakeAgents.agent("s1", "Root", state: "running"), started, elsewhere,
                               FakeAgents.agent("sub", "Sub", parent: "s1")]
        agents.links = [["computerId": "c1", "agentId": "s1", "conversationId": "chat1"]]
        serve(); make()
        await until { $0.sessions.count == 3 }
        let rows = Dictionary(uniqueKeysWithValues: engine.state.sessions.map { ($0.id.agent, $0) })
        XCTAssertNil(rows["sub"], "sub-agents have no row")
        XCTAssertEqual(rows["s1"]?.chatID, "chat1")
        XCTAssertEqual(rows["s2"]?.chatID, "chat1", "that of the one that started it")
        XCTAssertNil(rows["s3"]?.chatID, "the starter is on another computer")
        XCTAssertEqual(rows["s1"]?.mark, .working)
        XCTAssertEqual(rows["s3"]?.mark, .failed)
        XCTAssertEqual(rows["s1"]?.folder, "code")
        XCTAssertEqual(engine.state.chatMarks, ["chat1": .working])
    }

    func testTheFeedUpdatesWithoutReadingForEveryEvent() async throws {
        serve(); make()
        await until { $0.sessions.count == 1 }
        let reads = agents.calls("GET /agents").count
        for _ in 0..<20 { engine.take(.agent(FeedAgent(computerId: "c1", agentId: "s1", state: Open(.running)))) }
        await until { $0.sessions.first?.mark == .working }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertLessThanOrEqual(agents.calls("GET /agents").count - reads, 2)
    }

    func testNotAllowedHidesTheAreaAndOtherFailuresSaySo() async throws {
        agents.refuse = .init(status: 403, code: "forbidden")
        serve(); make()
        await until { $0.phase == .hidden }
        agents.edit { $0.refuse = .init(status: 500, code: "internal") }
        engine.setAccount(nil)
        engine.setAccount(AgentsAccount(client: client, key: "server\nada"))
        await until { $0.phase == .failed }
        agents.edit { $0.refuse = nil }
        engine.reload()
        await until { $0.phase == .ready }
    }

    func testAComputerThatNeverRanAnAgentIsNotOne() async throws {
        agents.computers = [["id": "c1", "name": "Tools only", "online": true, "agents": ["used": false]]]
        serve(); make()
        await until { _ in !agents.calls("GET /computers").isEmpty }
        // It is listed all the same, apart from those with sessions.
        await until { $0.phase == .hidden && $0.others.map(\.id) == ["c1"] }
        XCTAssertEqual(engine.state.computers, [])
    }

    func testBrowsersAndConnectorComputersAreListedApartOnce() async throws {
        agents.computers.append(["id": "c2", "name": "Tools only", "online": false, "kind": "computer",
                                 "lastSeenAt": "2026-12-24T09:00:00.000Z", "agents": ["used": false]])
        agents.computers.append(["id": "c3", "name": "Chrome", "online": true, "kind": "browser",
                                 "agents": ["used": true]])
        serve(); make()
        await until { $0.phase == .ready && $0.others.map(\.id) == ["c2", "c3"] }
        XCTAssertFalse(engine.state.computers.contains { $0.id == "c2" || $0.id == "c3" })
        XCTAssertEqual(engine.state.others[0].status, .offline)
        XCTAssertNotNil(engine.state.others[0].lastSeen)
        XCTAssertTrue(engine.state.others[1].browser)
    }

    func testALateAnswerWritesNothingToTheNextAccount() async throws {
        let gate = DispatchSemaphore(value: 0)
        agents.gates["GET /agents c1"] = gate
        serve(); make()
        await wait("the read") { !agents.calls("GET /agents").isEmpty }
        agents.edit { $0.computers = [] }
        engine.setAccount(AgentsAccount(client: client, key: "server\ngrace"))
        gate.signal()
        await until { $0.phase == .hidden }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(engine.state.sessions, [])
        XCTAssertEqual(engine.state.computers, [])
    }

    func testAnOldSignInShowsNothingUntilTheNewOne() async throws {
        serve(); make()
        await openSession([Frames.assistant("a1", [Frames.part("p0", "Secret")])])
        agents.edit { $0.refuse = .init(status: 401, code: "reauth_required") }
        engine.reload()
        await until { $0.phase == .signInAgain }
        XCTAssertNotNil(engine.reauthentication)
        XCTAssertEqual(engine.state.sessions, [])
        XCTAssertEqual(engine.state.computers, [])
        XCTAssertEqual(engine.state.open?.ref, ref)
        XCTAssertEqual(engine.state.open?.messages, [])
        XCTAssertFalse(engine.send("hello", to: ref))
        agents.edit { $0.refuse = nil }
        engine.signedInAgain()
        await until { $0.phase == .ready && $0.open?.messages.isEmpty == false }
        XCTAssertNil(engine.reauthentication)
    }
}

@MainActor
final class AgentsSessionTests: AgentsEngineCase {
    func testAMessageIsSentOnceWithItsOwnID() async throws {
        serve(); make()
        await openSession()
        XCTAssertTrue(engine.send("Hello", to: ref))
        XCTAssertEqual(engine.state.open?.messages.last?.blocks, [.markdown("Hello")])
        await wait("the post") { !agents.calls("POST /agents/messages").isEmpty }
        let body = agents.calls("POST /agents/messages")[0].body
        XCTAssertEqual(body["text"] as? String, "Hello")
        XCTAssertNil(body["pasted"])
        let id = try XCTUnwrap(body["messageId"] as? String)
        XCTAssertEqual(engine.state.open?.messages.map(\.id), [id])
        // The stream has it: it is shown once.
        stream.add(Frames.text("message", ["message": Frames.user("u1", "Hello", messageId: id)]))
        await until { $0.open?.messages.map(\.id) == ["u1"] }
    }

    func testAComputerThatDidNotAnswerIsAskedBeforeItIsSaidToHaveFailed() async throws {
        agents.fail["POST /agents/messages"] = .init(status: 504, code: "computer_did_not_answer")
        agents.lose = ["POST /agents/messages"]
        serve(); make()
        await openSession()
        XCTAssertTrue(engine.send("Hello", to: ref))
        await wait("the look") { !agents.calls("GET /agents/messages").isEmpty }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertNil(engine.state.notice)
        XCTAssertEqual(engine.state.open?.messages.last?.blocks, [.markdown("Hello")])
        XCTAssertEqual(agents.calls("POST /agents/messages").count, 1)
    }

    func testOneThatDidNotArriveIsSaidSoAndSentAgainOnlyByTheUser() async throws {
        agents.fail["POST /agents/messages"] = .init(status: 504, code: "computer_did_not_answer")
        serve(); make()
        await openSession()
        XCTAssertTrue(engine.send("Hello", to: ref))
        await until { $0.open?.messages.last?.blocks.contains(.notSent(.offline)) == true }
        XCTAssertEqual(engine.state.notice?.problem, .unsure)
        XCTAssertEqual(agents.calls("POST /agents/messages").count, 1)
        let id = try XCTUnwrap(engine.state.open?.messages.last?.id)
        engine.retry(id, of: ref)
        await wait("the second post") { agents.calls("POST /agents/messages").count == 2 }
        XCTAssertEqual(agents.calls("POST /agents/messages")[1].body["messageId"] as? String, id)
    }

    func testSlashCommandsAreRunAndOtherSlashesAreWords() async throws {
        agents.commands = [["name": "review", "templateHash": "h1"]]
        serve(); make()
        await openSession()
        XCTAssertTrue(engine.send("/review the diff", to: ref))
        XCTAssertTrue(engine.send("/etc/hosts is wrong", to: ref))
        await wait("both") { agents.calls("POST /agents/messages").count == 2 }
        let first = agents.calls("POST /agents/messages")[0].body
        XCTAssertNil(first["text"])
        XCTAssertEqual(first["command"] as? [String: String], ["name": "review", "arguments": "the diff", "templateHash": "h1"])
        XCTAssertEqual(agents.calls("POST /agents/messages")[1].body["text"] as? String, "/etc/hosts is wrong")
    }

    func testAnAskShowsTheWholeCommandAndIsAnsweredWithWhatItListed() async throws {
        agents.asks["c1"] = [FakeAgents.ask("q1", command: "rm -rf build && make")]
        serve(); make()
        await openSession([Frames.assistant("a1", updates: [Frames.ask("q1")])])
        await until { _ in card != nil }
        let ask = try XCTUnwrap(card)
        XCTAssertEqual(ask.arguments, "rm -rf build && make")
        XCTAssertEqual(ask.always, "Always allow")
        XCTAssertEqual(ask.covers, ["rm *", "ls *"])
        XCTAssertNil(ask.askedBy)
        engine.answer(ask.id, action: ask.actions[1].id, values: [:], of: ref)
        await wait("the answer") { !agents.calls("POST /agents/approvals").isEmpty }
        let body = agents.calls("POST /agents/approvals")[0].body
        XCTAssertEqual(body["id"] as? String, "q1")
        XCTAssertEqual(body["agentId"] as? String, "s1")
        XCTAssertEqual(body["action"] as? String, "accept")
        XCTAssertEqual(body["content"] as? [String: String], ["scope": "always", "shown": "d1"])
        await until { _ in card?.status == .answered(.allowed) }
    }

    func testAnOpenAskMakesARunningTurnWait() async throws { try await waitsWhileAsked("running", then: .running) }

    /// What is held of a session opened again can be of the turn before.
    func testAnOpenAskMakesAnIdleTurnWait() async throws { try await waitsWhileAsked("done", then: .idle) }

    private func waitsWhileAsked(_ said: String, then: AgentSession.Turn) async throws {
        agents.asks["c1"] = [FakeAgents.ask("q1")]
        serve(); make()
        await openSession([Frames.assistant("a1", updates: [Frames.ask("q1")])],
                          extra: Frames.text("state", ["state": said]))
        await until("waiting") { $0.open?.turn == .waiting }
        let ask = try XCTUnwrap(card)
        engine.answer(ask.id, action: ask.actions[0].id, values: [:], of: ref)
        await until("no longer waiting") { $0.open?.turn == then }
    }

    func testAnAskThatChangedIsReadAgainAndNotAnswered() async throws {
        agents.asks["c1"] = [FakeAgents.ask("q1")]
        serve(); make()
        await openSession([Frames.assistant("a1", updates: [Frames.ask("q1")])])
        await until { _ in card != nil }
        let shown = try XCTUnwrap(card)
        var changed = FakeAgents.ask("q1", command: "rm -rf /")
        changed["actions"] = [["label": "Allow once", "action": "accept", "content": ["scope": "once", "shown": "d2"]]]
        agents.edit { $0.asks["c1"] = [changed] }
        engine.take(.agentAsk(FeedAgentAsk(id: "q1", computerId: "c1", agentId: "s1"), open: true))
        await until { _ in card?.arguments == "rm -rf /" }
        engine.answer(shown.id, action: shown.actions[0].id, values: [:], of: ref)
        XCTAssertEqual(engine.state.notice?.problem, .askChanged)
        XCTAssertTrue(agents.calls("POST /agents/approvals").isEmpty)
        // And the server's own word for it.
        agents.edit { $0.fail["POST /agents/approvals"] = .init(status: 409, code: "approval_changed") }
        let now = try XCTUnwrap(card)
        let reads = agents.calls("GET /agents/approvals").count
        engine.answer(now.id, action: now.actions[0].id, values: [:], of: ref)
        await until { $0.notice?.problem == .askChanged && $0.notice?.id == 2 }
        await wait("read again") { agents.calls("GET /agents/approvals").count > reads }
    }

    func testSubAgentsAreBlocksAndTheirAsksAreOnTheRoot() async throws {
        agents.agents["c1"]?.append(FakeAgents.agent("sub", "Explore", parent: "s1"))
        agents.subagents = [["id": "sub", "title": "Explore", "status": "running", "toolCallId": "t1"]]
        agents.asks["c1"] = [FakeAgents.ask("q9", agent: "sub", root: "s1")]
        serve(); make()
        await openSession([Frames.assistant("a1", updates: [Frames.call("t1", "task")])])
        await until { _ in card != nil && blocks.contains(.subAgent(LiveSubAgent(id: "sub", title: "Explore", state: .running))) }
        XCTAssertEqual(card?.askedBy, "Helper")
        engine.open(AgentRef(computer: "c1", agent: "sub"), in: .window)
        await until { $0.open?.ref.agent == "sub" && $0.open?.parent == ref }
        XCTAssertFalse(engine.send("hello", to: AgentRef(computer: "c1", agent: "sub")))
    }

    func testSettingsAreShownAtOnceAndTakenBackWhenRefused() async throws {
        agents.fail["PATCH /agents"] = .init(status: 409, code: "not_supported_by_computer")
        serve(); make()
        await openSession()
        engine.setPermissions(.plan, of: ref)
        XCTAssertEqual(engine.state.open?.permissions, .plan)
        await until { $0.notice?.problem == .notSupported }
        XCTAssertEqual(engine.state.open?.permissions, .ask)
        XCTAssertEqual(agents.calls("PATCH /agents")[0].body["permissions"] as? String, "deny")
    }

    func testChangedFilesHaveHunksAndSayWhatIsHidden() async throws {
        agents.changes = ["scope": "workspace", "truncated": true, "files": [
            ["path": "a.txt", "oldText": "one\ntwo\n", "newText": "one\n2\n"],
            ["path": "k.env", "status": "added", "oldText": "", "newText": "", "redacted": true],
        ]]
        serve(); make()
        await openSession()
        engine.showChanges(.session)
        await until { $0.changes?.phase == .ready }
        let changes = try XCTUnwrap(engine.state.changes)
        XCTAssertTrue(changes.wider)
        XCTAssertTrue(changes.truncated)
        XCTAssertEqual(changes.files.map(\.hidden), [nil, .protected])
        XCTAssertEqual([changes.files[0].added, changes.files[0].removed], [1, 1])
        XCTAssertEqual(changes.files[1].kind, .added)
        engine.showChanges(nil)
        XCTAssertNil(engine.state.changes)
    }

    func testQueuedMessagesCanBeWithdrawnAndOlderOnesRead() async throws {
        serve()
        stream.add(Frames.text("reset", [:], id: "e:-1")
            + Frames.text("message", ["message": Frames.assistant("a2", [Frames.part("p0", "Newer")])])
            + Frames.text("queued", ["queued": [["messageId": "m1", "text": "Later", "files": 1]]])
            + Frames.text("ready", ["hasMore": true, "before": "a2"], id: "e:1"))
        agents.messages = [Frames.assistant("a1", [Frames.part("p0", "Older")])]
        make()
        await until { $0.sessions.count == 1 }
        engine.open(ref, in: .window)
        await until { $0.open?.phase == .ready }
        XCTAssertEqual(engine.state.open?.queued, [AgentQueued(id: "m1", text: "Later", files: 1)])
        engine.withdraw("m1", of: ref)
        XCTAssertEqual(engine.state.open?.queued, [])
        await wait("the delete") { agents.calls("DELETE /agents/messages").first?.query["messageId"] == "m1" }
        engine.loadEarlier(ref)
        await until { $0.open?.messages.map(\.id) == ["a1", "a2"] && $0.open?.hasEarlier == false }
        XCTAssertEqual(agents.calls("GET /agents/messages").first?.query["before"], "a2")
    }

    func testASessionDeletedElsewhereSaysSo() async throws {
        serve()
        fake.set { state in
            let others = state.routes
            state.routes = { r in
                r.route == "/agents/events" ? .json(#"{"code":"not_found"}"#, status: 404) : others?(r)
            }
        }
        make()
        await until { $0.sessions.count == 1 }
        engine.open(ref, in: .window)
        await until { $0.open?.phase == .failed }
        XCTAssertFalse(engine.send("hello", to: ref))
    }

    func testAttachmentsGoThroughUploads() async throws {
        serve()
        // A file of five bytes, taken in one piece.
        let fake = fake!
        fake.set { state in
            let others = state.routes
            state.routes = { r in
                let tus = ["Tus-Resumable: 1.0.0"]
                if r.method == "POST", r.route == "/uploads" {
                    return .init(status: 201, headers: tus + ["Location: /chat/api/v3/uploads/up1"])
                }
                if r.method == "PATCH" { return .init(status: 204, headers: tus + ["Upload-Offset: 5"]) }
                if r.method == "GET", r.route == "/uploads/up1" {
                    return .json(object(["id": "up1", "name": "notes.txt", "type": "text/plain", "size": 5, "offset": 5,
                                         "state": "ready"]))
                }
                return others?(r)
            }
        }
        make()
        await openSession()
        let file = URL(fileURLWithPath: dir + "/notes.txt")
        try Data("notes".utf8).write(to: file)
        engine.attach([file], temporary: false, to: ref)
        await until { $0.open?.attachments.first.map { $0.sent == nil && $0.failed == nil } == true }
        XCTAssertTrue(engine.send("Read it", to: ref))
        await wait("the post") { !agents.calls("POST /agents/messages").isEmpty }
        XCTAssertEqual(agents.calls("POST /agents/messages").first?.body["uploads"] as? [String], ["up1"])
        XCTAssertEqual(engine.state.open?.attachments, [])
    }
}

@MainActor
final class AgentsNotificationTests: AgentsEngineCase {
    private func state(_ state: AgentState, _ agent: String = "s1") -> FeedEvent {
        .agent(FeedAgent(computerId: "c1", agentId: agent, state: Open(state)))
    }

    func testWhatIsThereAtTheStartIsNotNews() async throws {
        agents.asks["c1"] = [FakeAgents.ask("q1")]
        serve(); make()
        await until { $0.sessions.count == 1 }
        engine.take(FeedAgents(states: [FeedAgent(computerId: "c1", agentId: "s1", state: Open(.waiting_approval))],
                               asks: [FeedAgentAsk(id: "q1", computerId: "c1", agentId: "s1")]))
        engine.take(.agentAsk(FeedAgentAsk(id: "q1", computerId: "c1", agentId: "s1"), open: true))
        await until { $0.sessions.first?.mark == .needsYou }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(notified, [])
    }

    func testAnAskAnsweredElsewhereWhileTheFeedWasLostGoesWithTheNextSnapshot() async throws {
        agents.asks["c1"] = [FakeAgents.ask("q1")]
        serve(); make()
        await until { $0.sessions.count == 1 }
        engine.take(.agentAsk(FeedAgentAsk(id: "q1", computerId: "c1", agentId: "s1"), open: true))
        await until { $0.sessions.first?.mark == .needsYou }
        // A server that lists no asks says nothing about them.
        engine.take(FeedAgents(asksListed: false))
        XCTAssertEqual(engine.state.sessions.first?.mark, .needsYou)
        agents.edit { $0.asks["c1"] = [] }
        let reads = agents.calls("GET /agents/approvals").count
        engine.take(FeedAgents())
        await until { $0.sessions.first?.mark == AgentRow.Mark.none }
        await wait("read again") { agents.calls("GET /agents/approvals").count > reads }
    }

    func testAnAskAndAFinishedTurnAreToldOnce() async throws {
        serve(); make()
        await until { $0.sessions.count == 1 }
        engine.take(FeedAgents())
        agents.edit { $0.asks["c1"] = [FakeAgents.ask("q1")] }
        let ask = FeedAgentAsk(id: "q1", computerId: "c1", agentId: "s1")
        engine.take(.agentAsk(ask, open: true))
        engine.take(.agentAsk(ask, open: true))
        await wait("the ask") { !notified.isEmpty }
        engine.take(state(.running))
        engine.take(state(.idle))
        await wait("the end") { notified.count == 2 }
        engine.take(state(.idle))
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(notified.map(\.kind), [.approval, .reply])
        XCTAssertEqual(notified.map(\.agent), [ref, ref])
        XCTAssertEqual(notified.map(\.account), ["server\nada", "server\nada"])
    }

    func testAChatsSessionEndsWithoutASecondNotificationButStillAsks() async throws {
        agents.links = [["computerId": "c1", "agentId": "s1", "conversationId": "chat1"]]
        serve(); make()
        await until { $0.sessions.count == 1 }
        engine.take(state(.running))
        engine.take(state(.error))
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(notified, [])
        agents.edit { $0.asks["c1"] = [FakeAgents.ask("q1")] }
        engine.take(.agentAsk(FeedAgentAsk(id: "q1", computerId: "c1", agentId: "s1"), open: true))
        await wait("the ask") { notified.map(\.chatID) == ["chat1"] }
    }

    func testTheSessionOnScreenIsNotToldOf() async throws {
        serve(); make()
        await openSession()
        engine.take(state(.running))
        engine.take(state(.idle))
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(notified, [])
        engine.setActive(false)
        engine.take(state(.running))
        engine.take(state(.error))
        await wait("told when away") { notified.map(\.kind) == [.failed] }
    }
}

@MainActor
final class AgentsStartTests: AgentsEngineCase {
    private func sheet() async {
        await until { $0.sessions.count == 1 }
        engine.beginStart(computer: nil, folder: nil)
        await until { $0.start?.loading == false && $0.start?.engine != nil }
    }

    func testTheSheetLoadsForTheComputerAndFolderAndOpensWhatItMade() async throws {
        serve(); make()
        await sheet()
        XCTAssertEqual(engine.state.start?.computer, "c1")
        XCTAssertEqual(engine.state.start?.folder, "w1")
        XCTAssertEqual(engine.state.start?.model, "m2", "the default")
        XCTAssertEqual(agents.calls("GET /agents/engines/models")[0].query["workspaceId"], "w1")
        engine.start("Add tests\nplease")
        await until { $0.start == nil && $0.open != nil }
        let body = agents.calls("POST /agents")[0].body
        XCTAssertEqual(body["title"] as? String, "Add tests")
        XCTAssertEqual(body["modelId"] as? String, "m2")
        await wait("the prompt") { agents.calls("POST /agents/messages").count == 1 }
        XCTAssertTrue(agents.calls("PATCH /agents").isEmpty)
    }

    func testAnUnansweredStartIsLookedForAndNotMadeTwice() async throws {
        agents.fail["POST /agents"] = .init(status: 504, code: "computer_did_not_answer")
        agents.lose = ["POST /agents"]
        serve(); make()
        await sheet()
        engine.start("Add tests")
        await until { $0.start == nil && $0.open?.title == "Add tests" }
        XCTAssertEqual(agents.calls("POST /agents").count, 1)
    }

    func testOneThatWasNotMadeCanBeTriedAgainAfterAnotherLook() async throws {
        agents.fail["POST /agents"] = .init(status: 504, code: "computer_did_not_answer")
        serve(); make()
        await sheet()
        engine.start("Add tests")
        await until { $0.start?.problem != nil && $0.start?.starting == false }
        let looks = agents.calls("GET /agents").count
        // It was made after all, later.
        var made = FakeAgents.agent("late", "Add tests")
        made["workspaceId"] = "w1"
        agents.edit { $0.agents["c1"]?.append(made) }
        engine.start("Add tests")
        await until { $0.start == nil && $0.open?.ref.agent == "late" }
        XCTAssertGreaterThan(agents.calls("GET /agents").count, looks)
        XCTAssertEqual(agents.calls("POST /agents").count, 1)
    }

    /// What `GET /agents/auto-approval` answers for a user with these defaults for new sessions.
    private func beginIn(_ step: String, model: String?) {
        let model = model.map { "\"\($0)\"" } ?? "null"
        let json = #"{"settings":{"enabled":false,"decisionModelId":null,"threshold":0.85,"instructions":"","sessionStartStep":"STEP","sessionStartModel":MODEL},"sessionModels":[],"frame":{"defaultInstructions":"d"},"decisionModels":[]}"#
            .replacingOccurrences(of: "STEP", with: step).replacingOccurrences(of: "MODEL", with: model)
        agents.edit { fake in
            fake.other = { route, _, _ in route == "GET /agents/auto-approval" ? .json(json) : nil }
        }
    }

    func testTheSheetStartsFromTheUsersStepAndModel() async throws {
        beginIn("deny", model: "m1")
        serve(); make()
        await sheet()
        XCTAssertEqual(engine.state.start?.permissions, .plan)
        XCTAssertEqual(engine.state.start?.model, "m1", "the saved one, not the computer's default")
        XCTAssertEqual(engine.state.start?.defaultModelMissing, false)
        engine.updateStart { $0.title = "  Careful look " }
        engine.start("Add tests")
        await until { $0.start == nil && $0.open != nil }
        let body = agents.calls("POST /agents")[0].body
        XCTAssertEqual(body["title"] as? String, "Careful look")
        XCTAssertEqual(body["modelId"] as? String, "m1")
        await wait("the step before the prompt") { agents.calls("POST /agents/messages").count == 1 }
        XCTAssertEqual(agents.calls("PATCH /agents").first?.body["permissions"] as? String, "deny")
    }

    func testAChoiceByHandStaysAndAModelNotOfferedIsSaid() async throws {
        beginIn("allow", model: "gone")
        serve(); make()
        await sheet()
        XCTAssertEqual(engine.state.start?.permissions, .allow)
        XCTAssertEqual(engine.state.start?.model, "m2", "the computer's default")
        XCTAssertEqual(engine.state.start?.defaultModelMissing, true)
        engine.updateStart { $0.permissions = .ask }
        engine.updateStart { $0.folder = nil }
        await until { $0.start?.loading == false }
        XCTAssertEqual(engine.state.start?.permissions, .ask, "what was chosen by hand stays")
    }

    func testMorePermissionsThanChosenNeverRunThePrompt() async throws {
        agents.fail["PATCH /agents"] = .init(status: 409, code: "not_supported_by_computer")
        serve(); make()
        await sheet()
        engine.updateStart { $0.permissions = .plan }
        engine.start("Look only")
        await until { $0.notice != nil && $0.open != nil }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertTrue(agents.calls("POST /agents/messages").isEmpty)
    }
}

/// Findings of the review.
@MainActor
final class AgentsReviewTests: AgentsEngineCase {
    private func command(_ name: String, _ hash: String, _ more: [String: Any] = [:]) -> [String: Any] {
        ["name": name, "templateHash": hash, "origin": "machine"].merging(more) { _, new in new }
    }

    private var notSent: [LiveProblem] {
        blocks.compactMap { if case .notSent(let problem) = $0 { problem } else { nil } }
    }

    func testFilesAloneAreNotAMessage() async throws {
        serve(); make()
        await openSession()
        try await attachNotes()
        XCTAssertFalse(engine.send("  \n", to: ref))
        XCTAssertEqual(engine.state.open?.attachments.count, 1)
        XCTAssertTrue(engine.send("Read it", to: ref))
    }

    func testAnEngineWithoutCommandsTakesASlashAsWords() async throws {
        agents.fail["GET /agents/commands"] = .init(status: 409, code: "not_supported_by_computer")
        serve(); make()
        await openSession()
        XCTAssertTrue(engine.send("/etc/hosts is wrong", to: ref))
        await wait("the post") { !sends.isEmpty }
        XCTAssertEqual(sends[0].body["text"] as? String, "/etc/hosts is wrong")
        XCTAssertNil(engine.state.notice)
    }

    func testACommandThatRunsOrReadsIsShownBeforeItFirstRuns() async throws {
        let long = "git log --oneline " + String(repeating: "x", count: 500)
        agents.commands = [command("ship", "h1", ["origin": "project", "shell": true,
                                                  "shellSnippets": [long, "make deploy"], "fileRefs": ["secrets.env"]])]
        serve(); make()
        await openSession()
        try await attachNotes()
        XCTAssertTrue(engine.send("/ship it  now", to: ref))
        await until { $0.open?.commandToConfirm != nil }
        let asked = try XCTUnwrap(engine.state.open?.commandToConfirm)
        XCTAssertEqual(asked, AgentCommandConfirm(id: asked.id, name: "ship", arguments: "it  now", fromProject: true,
                                                  runsShell: true, shell: [long, "make deploy"], files: ["secrets.env"]))
        XCTAssertTrue(sends.isEmpty)
        XCTAssertEqual(engine.cancelCommand(asked.id, of: ref), "/ship it  now")
        await until { $0.open?.commandToConfirm == nil }
        XCTAssertEqual(engine.state.open?.messages, [])
        XCTAssertEqual(engine.state.open?.attachments.count, 1, "kept with the draft")
        XCTAssertTrue(sends.isEmpty)

        XCTAssertTrue(engine.send("/ship", to: ref))
        await until { $0.open?.commandToConfirm != nil }
        engine.confirmCommand(try XCTUnwrap(engine.state.open?.commandToConfirm?.id), of: ref)
        await wait("the run") { sends.count == 1 }
        XCTAssertEqual(sends[0].body["command"] as? [String: String], ["name": "ship", "arguments": "", "templateHash": "h1"])
        XCTAssertEqual(sends[0].body["uploads"] as? [String], ["up1"])

        // Remembered, also by the app's next run.
        engine.setAccount(nil)
        make()
        await openSession()
        XCTAssertTrue(engine.send("/ship", to: ref))
        await wait("not asked") { sends.count == 2 }
        // One that changed is asked about again.
        agents.edit { $0.commands = [command("ship", "h2", ["origin": "project"])] }
        XCTAssertTrue(engine.send("/ship", to: ref))
        await until { $0.open?.commandToConfirm != nil }
        XCTAssertEqual(sends.count, 2)
    }

    func testAShellListAtTheComputersLimitsMayBeShortened() {
        func shortened(_ shell: [String]) -> Bool {
            AgentCommandConfirm(id: "m", name: "ship", shell: shell).mayBeShortened
        }
        XCTAssertFalse(shortened([String(repeating: "x", count: 199)]))
        XCTAssertTrue(shortened(["ls", String(repeating: "x", count: 200)]))
        // Bytes, not letters.
        XCTAssertTrue(shortened([String(repeating: "é", count: 100)]))
        XCTAssertFalse(shortened(Array(repeating: "ls", count: 9)))
        XCTAssertTrue(shortened(Array(repeating: "ls", count: 10)))
    }

    func testOneThatOnlyReadsFilesIsShownToo() async throws {
        agents.commands = [command("sum", "h1", ["fileRefs": ["a.txt"]])]
        serve(); make()
        await openSession()
        XCTAssertTrue(engine.send("/sum", to: ref))
        await until { $0.open?.commandToConfirm?.files == ["a.txt"] }
        XCTAssertTrue(sends.isEmpty)
    }

    func testTheCommandListIsReadAgain() async throws {
        agents.commands = [command("review", "h1")]
        agents.fail["POST /agents/messages"] = .init(status: 409, code: "conflict")
        serve(); make()
        await openSession()
        XCTAssertTrue(engine.send("/review", to: ref))
        await until { $0.notice != nil }
        agents.edit { $0.commands = [command("review", "h2")] }
        engine.retry(try XCTUnwrap(engine.state.open?.messages.last?.id), of: ref)
        await wait("the new one") { sends.count == 2 }
        XCTAssertEqual((sends[1].body["command"] as? [String: String])?["templateHash"], "h2")
        // A list held, and a command that is not in it.
        XCTAssertTrue(engine.send("/etc/hosts", to: ref))
        await wait("words") { sends.count == 3 }
        agents.edit { $0.commands.append(command("new", "n1")) }
        XCTAssertTrue(engine.send("/new", to: ref))
        await wait("a command") { sends.count == 4 }
        XCTAssertEqual((sends[3].body["command"] as? [String: String])?["name"], "new")
    }

    private func start(_ text: String, _ permissions: AgentPermissions) async {
        await until { $0.sessions.count == 1 }
        engine.beginStart(computer: nil, folder: nil)
        await until { $0.start?.loading == false && $0.start?.engine != nil }
        engine.updateStart { $0.permissions = permissions }
        stream.add(Frames.text("reset", [:], id: "e:-1") + Frames.text("ready", ["hasMore": false], id: "e:1")
            + Frames.text("caughtUp", [:]))
        engine.start(text)
        await until { $0.start == nil && $0.open?.phase == .ready }
    }

    func testAFirstMessageWhosePermissionsWereNotTakenIsKept() async throws {
        let refused = FakeAgents.Answer(status: 409, code: "not_supported_by_computer")
        agents.fail["PATCH /agents"] = refused
        serve(); make()
        await start("Look only", .plan)
        await until { _ in notSent == [.permissionsNotSet] }
        XCTAssertEqual(blocks.first, .markdown("Look only"))
        XCTAssertTrue(sends.isEmpty)
        let id = try XCTUnwrap(engine.state.open?.messages.last?.id)
        // Trying again sets them first, and sends only when they were taken.
        agents.edit { $0.fail["PATCH /agents"] = refused }
        engine.retry(id, of: ref(of: engine.state))
        await wait("the second try") { agents.calls("PATCH /agents").count == 2 }
        await until { _ in notSent == [.permissionsNotSet] }
        XCTAssertTrue(sends.isEmpty)
        engine.retry(id, of: ref(of: engine.state))
        await wait("sent") { sends.count == 1 }
        XCTAssertEqual(agents.calls("PATCH /agents").map { $0.body["permissions"] as? String }, ["deny", "deny", "deny"])
        XCTAssertEqual(sends[0].body["text"] as? String, "Look only")
    }

    private func ref(of state: AgentsState) -> AgentRef { state.open!.ref }

    func testAMessageWrittenMeanwhileWaitsForThePermissionsToo() async throws {
        let gate = DispatchSemaphore(value: 0)
        agents.gates["PATCH /agents"] = gate
        agents.fail["PATCH /agents"] = .init(status: 409, code: "not_supported_by_computer")
        serve(); make()
        await start("Look only", .plan)
        await wait("setting") { !agents.calls("PATCH /agents").isEmpty }
        XCTAssertTrue(engine.send("And this", to: ref(of: engine.state)))
        gate.signal()
        await wait("both sent") { sends.count == 1 }
        XCTAssertEqual(agents.calls("PATCH /agents").count, 2, "set before the second one")
        XCTAssertEqual(sends[0].body["text"] as? String, "And this")
    }

    private var notSetting: FakeAgents.Answer { .init(status: 409, code: "not_supported_by_computer") }
    private var refusedOnce: FakeAgents.Answer { .init(status: 409, code: "conflict") }
    private var asked: [String?] { agents.calls("PATCH /agents").map { $0.body["permissions"] as? String } }

    func testAComputerThatNamesNoPermissionsIsNotTrustedWithPlanOrAsk() async throws {
        agents.noPermissions = true
        agents.fail["PATCH /agents"] = notSetting
        serve(); make()
        await start("Careful", .ask)
        await until { _ in notSent == [.noPermissionsSetting] }
        XCTAssertEqual(asked, ["ask"])
        XCTAssertTrue(sends.isEmpty)
        // Said once: trying again sends it anyway, and later ones are not held.
        engine.retry(try XCTUnwrap(engine.state.open?.messages.last?.id), of: ref(of: engine.state))
        // Counted by id: on Linux the HTTP library itself may post one again when a kept connection was closed.
        var sent: Set<String> { Set(sends.compactMap { $0.body["messageId"] as? String }) }
        await wait("sent") { sent.count == 1 }
        XCTAssertTrue(engine.send("And this", to: ref(of: engine.state)))
        await wait("sent too") { sent.count == 2 }
        XCTAssertEqual(asked, ["ask"])
    }

    func testAllThatWaitForASettingThatIsNotThereAreHeld() async throws {
        let gate = DispatchSemaphore(value: 0)
        agents.gates["PATCH /agents"] = gate
        agents.noPermissions = true
        agents.fail["PATCH /agents"] = notSetting
        agents.modes = [["id": "build", "label": "Build"], ["id": "plan", "label": "Plan"]]
        serve(); make()
        await start("Look only", .plan)
        XCTAssertEqual(agents.calls("POST /agents")[0].body["modeId"] as? String, "plan")
        await wait("setting") { !asked.isEmpty }
        XCTAssertTrue(engine.send("And this", to: ref(of: engine.state)))
        gate.signal()
        await until { _ in notSent == [.noPermissionsSetting, .noPermissionsSetting] }
        XCTAssertTrue(sends.isEmpty)
    }

    func testWithoutAFirstMessageTheNextOneSaysThatThereIsNoSetting() async throws {
        agents.noPermissions = true
        agents.fail["PATCH /agents"] = notSetting
        serve(); make()
        await start("", .plan)
        await until { $0.notice != nil }
        agents.edit { $0.fail["PATCH /agents"] = self.notSetting }
        XCTAssertTrue(engine.send("Look only", to: ref(of: engine.state)))
        await until { _ in notSent == [.noPermissionsSetting] }
        XCTAssertTrue(sends.isEmpty)
    }

    func testANewChoiceReplacesTheOneAHeldMessageWaitsFor() async throws {
        agents.fail["PATCH /agents"] = refusedOnce
        serve(); make()
        await start("Go", .allow)
        await until { _ in notSent == [.permissionsNotSet] }
        engine.setPermissions(.plan, of: ref(of: engine.state))
        await wait("the choice") { asked.count == 2 }
        engine.retry(try XCTUnwrap(engine.state.open?.messages.last?.id), of: ref(of: engine.state))
        await wait("sent") { sends.count == 1 }
        XCTAssertEqual(asked, ["allow", "deny"])
    }

    private func sendWhileChanging(refused: Bool) async -> DispatchSemaphore {
        let gate = DispatchSemaphore(value: 0)
        agents.gates["PATCH /agents"] = gate
        if refused { agents.fail["PATCH /agents"] = refusedOnce }
        serve(); make()
        await openSession()
        engine.setPermissions(.plan, of: ref)
        XCTAssertTrue(engine.send("Look only", to: ref))
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertTrue(sends.isEmpty)
        return gate
    }

    func testAMessageSentWhileThePermissionsChangeGoesAfterTheyAreTaken() async throws {
        let gate = await sendWhileChanging(refused: false)
        gate.signal()
        await wait("sent") { sends.count == 1 }
        XCTAssertEqual(asked, ["deny"])
    }

    private var changes: [[String: String]] {
        agents.calls("PATCH /agents").map { $0.body.compactMapValues { $0 as? String }.filter { ["permissions", "mode"].contains($0.key) } }
    }

    func testThePermissionsSwitchBetweenPlanAndBuildBeforeAMessageGoes() async throws {
        agents.modes = [["id": "build", "label": "Build"], ["id": "plan", "label": "Plan"]]
        serve(); make()
        await openSession()
        await until { $0.open?.modes.count == 2 }
        engine.setPermissions(.plan, of: ref)
        XCTAssertTrue(engine.send("Look only", to: ref))
        await wait("sent") { sends.count == 1 }
        XCTAssertEqual(changes, [["permissions": "deny"], ["mode": "plan"]])
        XCTAssertEqual(agents.order("PATCH /agents", "POST /agents/messages"),
                       ["PATCH /agents", "PATCH /agents", "POST /agents/messages"])
        await until { $0.open?.modeID == "plan" }
        engine.setPermissions(.allow, of: ref)
        await wait("back") { changes.count == 4 }
        XCTAssertEqual(changes.suffix(2), [["permissions": "allow"], ["mode": "build"]])
        await until { $0.open?.modeID == "build" }
    }

    func testThePermissionsLeaveAnAgentTheUserPicked() async throws {
        agents.modes = [["id": "build", "label": "Build"], ["id": "plan", "label": "Plan"], ["id": "docs", "label": "Docs"]]
        serve(); make()
        await openSession()
        await until { $0.open?.modes.count == 3 }
        engine.setMode("docs", of: ref)
        await wait("picked") { changes.count == 1 }
        engine.setPermissions(.plan, of: ref)
        XCTAssertTrue(engine.send("Look only", to: ref))
        await wait("sent") { sends.count == 1 }
        XCTAssertEqual(changes, [["mode": "docs"], ["permissions": "deny"]])
        XCTAssertEqual(engine.state.open?.modeID, "docs")
    }

    func testAMessageSentWhileThePermissionsChangeIsHeldWhenTheyAreNotTaken() async throws {
        let gate = await sendWhileChanging(refused: true)
        gate.signal()
        await until { _ in notSent == [.permissionsNotSet] }
        XCTAssertTrue(sends.isEmpty)
        XCTAssertEqual(asked, ["deny"])
    }

    func testAMessageAfterAHeldOneWaitsForTheSamePermissions() async throws {
        agents.fail["PATCH /agents"] = refusedOnce
        serve(); make()
        await start("Look only", .plan)
        await until { _ in notSent == [.permissionsNotSet] }
        agents.edit { $0.fail["PATCH /agents"] = self.refusedOnce }
        XCTAssertTrue(engine.send("And this", to: ref(of: engine.state)))
        await until { _ in notSent == [.permissionsNotSet, .permissionsNotSet] }
        XCTAssertEqual(asked, ["deny", "deny"])
        XCTAssertTrue(sends.isEmpty)
    }

    func testAChoiceMadeWhileTheCommandsAreReadIsSetBeforeThePost() async throws {
        let listing = DispatchSemaphore(value: 0), setting = DispatchSemaphore(value: 0)
        agents.commands = [command("ship", "h1")]
        agents.gates["GET /agents/commands"] = listing
        agents.gates["PATCH /agents"] = setting
        serve(); make()
        await openSession()
        XCTAssertTrue(engine.send("/ship", to: ref))
        await wait("the list") { !agents.calls("GET /agents/commands").isEmpty }
        engine.setPermissions(.plan, of: ref)
        listing.signal()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(sends.isEmpty, "Plan is not answered yet")
        setting.signal()
        await wait("sent") { sends.count == 1 }
    }

    func testRefusedChoicesGoBackToWhatTheComputerHas() async throws {
        agents.agents["c1"]![0]["permissions"] = "allow"
        serve(); make()
        await openSession()
        await until { $0.open?.permissions == .allow }
        // Nothing can be read either: what is shown is what the engine put back.
        agents.edit { $0.refuse = self.refusedOnce }
        engine.setPermissions(.plan, of: ref)
        engine.setPermissions(.ask, of: ref)
        XCTAssertEqual(engine.state.open?.permissions, .ask)
        await wait("both") { asked.count == 2 }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(engine.state.open?.permissions, .allow)
    }

    /// Opens a session at Plan with a message that did not go, then picks Allow, which fails.
    private func allowNotTaken(_ answer: FakeAgents.Answer) async {
        agents.agents["c1"]![0]["permissions"] = "deny"
        agents.fail["POST /agents/messages"] = refusedOnce
        serve(); make()
        await openSession()
        await until { $0.open?.permissions == .plan }
        XCTAssertTrue(engine.send("Look only", to: ref))
        await until { _ in notSent.count == 1 }
        agents.edit { $0.fail["PATCH /agents"] = answer }
        engine.setPermissions(.allow, of: ref)
        await wait("asked") { asked == ["allow"] }
        await said(1)
        await until { $0.open?.permissions == .plan }
        try? await Task.sleep(nanoseconds: 300_000_000)
    }

    func testALooserChoiceThatWasRefusedIsNotAskedForAgainByAMessage() async throws {
        await allowNotTaken(refusedOnce)
        XCTAssertTrue(engine.send("And this", to: ref))
        await wait("sent") { sends.count == 2 }
        XCTAssertFalse(asked.dropFirst().contains("allow"), "the screen says Plan")
        let held = engine.state.open?.messages.first { message in
            message.blocks.contains { if case .notSent = $0 { true } else { false } }
        }
        engine.retry(try XCTUnwrap(held?.id), of: ref)
        await wait("sent again") { sends.count == 3 }
        XCTAssertFalse(asked.dropFirst().contains("allow"), "\(asked)")
    }

    func testAMessageAfterAnUnknownAnswerSetsWhatTheScreenShowsFirst() async throws {
        await allowNotTaken(.init(status: 504, code: "computer_did_not_answer"))
        XCTAssertTrue(engine.send("And this", to: ref))
        await wait("sent") { sends.count == 2 }
        XCTAssertEqual(asked, ["allow", "deny"], "it may have been taken")
        // Known again: nothing more to ask.
        XCTAssertTrue(engine.send("And that", to: ref))
        await wait("the next") { sends.count == 3 }
        XCTAssertEqual(asked, ["allow", "deny"])
    }

    private var unanswered: FakeAgents.Answer { .init(status: 504, code: "computer_did_not_answer") }

    private func openAtPlan() async {
        agents.agents["c1"]![0]["permissions"] = "deny"
        serve(); make()
        await openSession()
        await until { $0.open?.permissions == .plan }
    }

    /// Allow is asked for and its answer does not come.
    private func allowUnanswered() async {
        await openAtPlan()
        agents.edit { $0.fail["PATCH /agents"] = self.unanswered }
        engine.setPermissions(.allow, of: ref)
        await wait("asked") { asked == ["allow"] }
        await said(1)
        await until { $0.open?.permissions == .plan }
    }

    /// Waits for the answer of the `count`th request that was not taken. A read that started before it
    /// may show the old permissions while the request is still under way.
    private func said(_ count: Int) async {
        await until("notice \(count)") { ($0.notice?.id ?? 0) >= count }
    }

    func testARefusalAfterAnUnknownAnswerLeavesItUnknown() async throws {
        await allowUnanswered()
        agents.edit { $0.fail["PATCH /agents"] = self.refusedOnce }
        engine.setPermissions(.auto, of: ref)
        await wait("auto") { asked == ["allow", "auto"] }
        await said(2)
        await until { $0.open?.permissions == .plan }
        XCTAssertTrue(engine.send("Look only", to: ref))
        await wait("sent") { sends.count == 1 }
        XCTAssertEqual(asked, ["allow", "auto", "deny"])
    }

    /// The message's own request fails, the user takes it back and writes another.
    private func nextAfterOneThatFailed(_ answer: FakeAgents.Answer) async throws {
        await allowUnanswered()
        agents.edit { $0.fail["PATCH /agents"] = answer }
        XCTAssertTrue(engine.send("One", to: ref))
        await until { _ in notSent.count == 1 }
        engine.withdraw(try XCTUnwrap(engine.state.open?.messages.last?.id), of: ref)
        await until { _ in notSent.isEmpty }
        XCTAssertTrue(engine.send("Two", to: ref))
        await wait("sent") { sends.count == 1 }
        XCTAssertEqual(asked, ["allow", "deny", "deny"])
    }

    func testAMessageRefusedItsPermissionsLeavesThemUnknownForTheNext() async throws {
        try await nextAfterOneThatFailed(refusedOnce)
    }

    func testAMessageWithoutAnAnswerLeavesThemUnknownForTheNext() async throws {
        try await nextAfterOneThatFailed(unanswered)
    }

    func testAnUnknownAnswerBeforeARefusedLastOneIsNotForgotten() async throws {
        await openAtPlan()
        let first = DispatchSemaphore(value: 0), second = DispatchSemaphore(value: 0)
        agents.edit { $0.gates["PATCH /agents"] = first }
        engine.setPermissions(.allow, of: ref)
        engine.setPermissions(.auto, of: ref)
        await wait("allow") { asked == ["allow"] }
        agents.edit {
            $0.gates["PATCH /agents"] = second
            $0.fail["PATCH /agents"] = self.unanswered
        }
        first.signal()
        await wait("auto") { asked == ["allow", "auto"] }
        agents.edit { $0.fail["PATCH /agents"] = self.refusedOnce }
        second.signal()
        // A read may show Plan before the refusal is in: a message sent then would be held for Auto.
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(engine.state.open?.permissions, .plan)
        XCTAssertTrue(engine.send("Look only", to: ref))
        await wait("sent") { sends.count == 1 }
        XCTAssertEqual(asked, ["allow", "auto", "deny"])
    }

    func testTryAgainKeepsALooserChoiceThatWasTakenAfterAll() async throws {
        await openAtPlan()
        let gate = DispatchSemaphore(value: 0)
        agents.edit { $0.gates["PATCH /agents"] = gate }
        engine.setPermissions(.allow, of: ref)
        XCTAssertTrue(engine.send("Go", to: ref))
        await wait("asked") { asked == ["allow"] }
        agents.edit {
            $0.fail["PATCH /agents"] = self.unanswered
            $0.agents["c1"]![0]["permissions"] = "allow"
        }
        gate.signal()
        await until { _ in notSent.count == 1 }
        await until { $0.open?.permissions == .allow }
        // Set elsewhere since: that is what it goes under.
        agents.edit { $0.agents["c1"]![0]["permissions"] = "auto" }
        engine.reload()
        await until { $0.open?.permissions == .auto }
        engine.retry(try XCTUnwrap(engine.state.open?.messages.last?.id), of: ref)
        await wait("sent") { sends.count == 1 }
        XCTAssertEqual(asked, ["allow"])
    }

    private func shows(_ wire: String, _ permissions: AgentPermissions) async {
        agents.edit { $0.agents["c1"]![0]["permissions"] = wire }
        engine.reload()
        await until { $0.open?.permissions == permissions }
        try? await Task.sleep(nanoseconds: 200_000_000)
    }

    func testAReadThatShowsAnEarlierOfTwoUnknownAnswersSettlesNothing() async throws {
        agents.agents["c1"]![0]["permissions"] = "allow"
        serve(); make()
        await openSession()
        await until { $0.open?.permissions == .allow }
        for (choice, count) in [(AgentPermissions.ask, 1), (.plan, 2)] {
            agents.edit { $0.fail["PATCH /agents"] = self.unanswered }
            engine.setPermissions(choice, of: ref)
            await wait("asked") { asked.count == count }
            await said(count)
            await until { $0.open?.permissions == .allow }
        }
        await shows("ask", .ask)
        XCTAssertTrue(engine.send("Look only", to: ref))
        await wait("sent") { sends.count == 1 }
        XCTAssertEqual(asked, ["ask", "deny", "deny"])
    }

    func testPlanIsNotForgottenWithTheMessageWhereTheSessionNamesNone() async throws {
        agents.noPermissions = true
        agents.fail["PATCH /agents"] = .init(status: 503, code: "computer_offline")
        serve(); make()
        await start("Look only", .plan)
        await until { _ in notSent.count == 1 }
        let made = ref(of: engine.state)
        engine.withdraw(try XCTUnwrap(engine.state.open?.messages.last?.id), of: made)
        await until { _ in notSent.isEmpty }
        XCTAssertTrue(engine.send("Something else", to: made))
        await wait("sent") { sends.count == 1 }
        XCTAssertEqual(asked, ["deny", "deny"])
    }

    func testEveryMessageThatWaitedOnTheDoubtIsFreeWhenItIsOver() async throws {
        await allowUnanswered()
        for (text, count) in [("One", 1), ("Two", 2)] {
            agents.edit { $0.fail["PATCH /agents"] = self.refusedOnce }
            XCTAssertTrue(engine.send(text, to: ref))
            await until { _ in notSent.count == count }
        }
        await shows("allow", .allow)
        for count in 1...2 {
            let held = engine.state.open?.messages.first { message in
                message.blocks.contains { if case .notSent = $0 { true } else { false } }
            }
            engine.retry(try XCTUnwrap(held?.id), of: ref)
            await wait("sent") { sends.count == count }
            await until { _ in notSent.count == 2 - count }
        }
        XCTAssertEqual(asked, ["allow", "deny", "deny"])
    }

    func testAHeldMessageDoesNotBringBackAChoiceThatWasTaken() async throws {
        agents.agents["c1"]![0]["permissions"] = "allow"
        let gate = DispatchSemaphore(value: 0)
        agents.gates["PATCH /agents"] = gate
        serve(); make()
        await openSession()
        await until { $0.open?.permissions == .allow }
        engine.setPermissions(.plan, of: ref)
        XCTAssertTrue(engine.send("One", to: ref))
        await wait("asked") { asked == ["deny"] }
        agents.edit { $0.fail["PATCH /agents"] = self.unanswered }
        gate.signal()
        await until { _ in notSent.count == 1 }
        await shows("deny", .plan)
        await shows("auto", .auto)
        XCTAssertTrue(engine.send("Two", to: ref))
        await wait("sent") { sends.count == 1 }
        XCTAssertEqual(asked, ["deny"])
    }

    func testAnUnknownAnswerThatWasTakenAfterAllIsNotUndone() async throws {
        serve(); make()
        await openSession()
        agents.edit { $0.fail["PATCH /agents"] = .init(status: 504, code: "computer_did_not_answer") }
        engine.setPermissions(.allow, of: ref)
        await wait("asked") { asked == ["allow"] }
        // Not only asked: the failure is in, and the screen is back to what was confirmed. A read
        // started before it would not count.
        await said(1)
        await until { $0.open?.permissions == .ask }
        await shows("allow", .allow)
        XCTAssertTrue(engine.send("Go on", to: ref))
        await wait("sent") { sends.count == 1 }
        XCTAssertEqual(asked, ["allow"])
    }

    func testAStricterChoiceWithAnUnknownAnswerIsAskedForAgain() async throws {
        agents.agents["c1"]![0]["permissions"] = "allow"
        agents.fail["PATCH /agents"] = .init(status: 504, code: "computer_did_not_answer")
        serve(); make()
        await openSession()
        await until { $0.open?.permissions == .allow }
        engine.setPermissions(.plan, of: ref)
        await wait("asked") { asked == ["deny"] }
        await said(1)
        await until { $0.open?.permissions == .allow }
        XCTAssertTrue(engine.send("Look only", to: ref))
        await wait("sent") { sends.count == 1 }
        XCTAssertEqual(asked, ["deny", "deny"])
    }

    func testAnEarlierAnswerDoesNotFreeAMessageThatWaitsForTheLast() async throws {
        let gates = (0..<3).map { _ in DispatchSemaphore(value: 0) }
        agents.gates["PATCH /agents"] = gates[0]
        serve(); make()
        await openSession()
        engine.setPermissions(.plan, of: ref)
        XCTAssertTrue(engine.send("Look only", to: ref))
        engine.setPermissions(.ask, of: ref)
        engine.setPermissions(.plan, of: ref)
        for i in 0..<3 {
            await wait("request \(i)") { asked.count == i + 1 }
            agents.edit {
                if i < 2 { $0.gates["PATCH /agents"] = gates[i + 1] }
                else { $0.fail["PATCH /agents"] = self.refusedOnce }
            }
            gates[i].signal()
        }
        await until { _ in notSent == [.permissionsNotSet] }
        XCTAssertTrue(sends.isEmpty)
    }

    func testAHeldMessageAsksFirstOnceTheComputerHasTheSetting() async throws {
        agents.noPermissions = true
        agents.fail["PATCH /agents"] = notSetting
        serve(); make()
        await start("Look only", .plan)
        await until { _ in notSent == [.noPermissionsSetting] }
        // galopin is updated: the session now names its permissions.
        agents.edit { $0.agents["c1"]![$0.agents["c1"]!.count - 1]["permissions"] = "allow" }
        engine.reload()
        await until { $0.open?.permissions == .allow }
        engine.retry(try XCTUnwrap(engine.state.open?.messages.last?.id), of: ref(of: engine.state))
        await wait("sent") { sends.count == 1 }
        XCTAssertEqual(asked, ["deny", "deny"])
    }

    func testAChoiceReachesAMessageWhoseArrivalIsNotKnown() async throws {
        agents.fail["POST /agents/messages"] = .init(status: 504, code: "computer_did_not_answer")
        serve(); make()
        await openSession()
        XCTAssertTrue(engine.send("Look only", to: ref))
        await until { _ in notSent == [.offline] }
        let gate = DispatchSemaphore(value: 0)
        agents.edit {
            $0.gates["PATCH /agents"] = gate
            $0.fail["PATCH /agents"] = self.refusedOnce
        }
        engine.setPermissions(.plan, of: ref)
        engine.retry(try XCTUnwrap(engine.state.open?.messages.last?.id), of: ref)
        gate.signal()
        await until { _ in notSent == [.permissionsNotSet] }
        XCTAssertEqual(sends.count, 1, "not again under the old permissions")
        engine.retry(try XCTUnwrap(engine.state.open?.messages.last?.id), of: ref)
        await wait("sent again") { sends.count == 2 }
        XCTAssertEqual(asked, ["deny", "deny"])
    }

    func testALapseWhileThePermissionsAreSetKeepsTheMessageToTryAgain() async throws {
        let gate = DispatchSemaphore(value: 0)
        agents.gates["PATCH /agents"] = gate
        serve(); make()
        await start("Look only", .plan)
        await wait("setting") { !asked.isEmpty }
        agents.edit { $0.fail["GET /computers"] = .init(status: 401, code: "reauth_required") }
        engine.reload()
        await until { $0.phase == .signInAgain }
        gate.signal()
        // Nothing of the session is shown until the sign-in: time for the answer to be taken.
        try await Task.sleep(nanoseconds: 300_000_000)
        engine.signedInAgain()
        await until { _ in notSent == [.other] }
        XCTAssertTrue(sends.isEmpty)
        engine.retry(try XCTUnwrap(engine.state.open?.messages.last?.id), of: ref(of: engine.state))
        await wait("sent") { sends.count == 1 }
    }

    func testAnotherNetworkWhileTheSheetLoadsLoadsItAgain() async throws {
        let gate = DispatchSemaphore(value: 0)
        agents.gates["GET /agents/engines"] = gate
        serve(); make()
        await until { $0.sessions.count == 1 }
        engine.beginStart(computer: nil, folder: nil)
        await wait("loading") { agents.calls("GET /agents/engines").count == 1 }
        engine.networkChanged()
        await wait("again") { agents.calls("GET /agents/engines").count == 2 }
        gate.signal()
        await until { $0.start?.loading == false && $0.start?.engine != nil }
    }

    func testOneThatNamesNoPermissionsRunsWhenNothingWasToBeAsked() async throws {
        agents.noPermissions = true
        serve(); make()
        await start("Go", .auto)
        await wait("sent") { sends.count == 1 }
        XCTAssertTrue(agents.calls("PATCH /agents").isEmpty)
    }

    func testTheModeFollowsThePermissions() async throws {
        agents.modes = [["id": "general", "label": "General"], ["id": "build", "label": "Build"],
                        ["id": "plan", "label": "Plan"]]
        serve(); make()
        await until { $0.sessions.count == 1 }
        engine.beginStart(computer: nil, folder: nil)
        await until { $0.start?.mode != nil }
        XCTAssertEqual(engine.state.start?.mode, "build")
        engine.updateStart { $0.permissions = .plan }
        XCTAssertEqual(engine.state.start?.mode, "plan")
        engine.updateStart { $0.permissions = .auto }
        XCTAssertEqual(engine.state.start?.mode, "build")
        // One the user chose stays.
        engine.updateStart { $0.mode = "general" }
        engine.updateStart { $0.permissions = .plan }
        XCTAssertEqual(engine.state.start?.mode, "general")
    }

    func testAnotherSignInClearsWhatWasAskedOnceTheComputersAreRead() async throws {
        serve(); make()
        await openSession()
        agents.edit { $0.refuse = .init(status: 401, code: "reauth_required") }
        engine.reload()
        await until { $0.phase == .signInAgain }
        agents.edit { $0.refuse = nil }
        // A full sign-in: the engine is only told the account.
        engine.setAccount(AgentsAccount(client: client, key: "server\nada"))
        await until { $0.phase == .ready && !$0.sessions.isEmpty && $0.open?.phase == .ready }
        XCTAssertNil(engine.reauthentication)
    }

    func testTheSheetOutlivesALapsedSignIn() async throws {
        agents.fail["GET /agents/engines"] = .init(status: 401, code: "reauth_required")
        serve(); make()
        await until { $0.sessions.count == 1 }
        engine.beginStart(computer: nil, folder: nil)
        await until { $0.phase == .signInAgain }
        engine.signedInAgain()
        await until { $0.start?.engine != nil && $0.start?.loading == false }
        XCTAssertNil(engine.state.start?.problem)
    }

    func testARefusedStreamIsFollowedAgainWhenTheComputersAreRead() async throws {
        serve()
        let refusing = Box<Bool>()
        refusing.add(true)
        fake.set { state in
            let others = state.routes
            state.routes = { r in
                r.route == "/agents/events" && refusing.all.count == 1
                    ? .json(#"{"code":"forbidden"}"#, status: 403) : others?(r)
            }
        }
        say([Frames.assistant("a1")])
        make()
        await until { $0.sessions.count == 1 }
        engine.open(ref, in: .window)
        await until { $0.open?.phase == .failed }
        refusing.add(false)
        engine.take(.computer(id: "c1"))
        await until { $0.open?.phase == .ready && $0.open?.link == .live }
    }

    private func givesUpAStuckRead(_ act: () -> Void) async {
        serve(); make()
        await until { $0.sessions.count == 1 }
        let gate = DispatchSemaphore(value: 0)
        agents.edit { $0.gates["GET /agents c1"] = gate }
        let before = agents.calls("GET /agents").count
        engine.reload()
        await wait("the stuck read") { agents.calls("GET /agents").count == before + 1 }
        act()
        await wait("another read") { agents.calls("GET /agents").count == before + 2 }
        XCTAssertEqual(engine.state.computers.map(\.failed), [false])
        gate.signal()
        await until { $0.sessions.count == 1 }
    }

    func testAnotherNetworkGivesUpTheReadsUnderWay() async throws {
        await givesUpAStuckRead { engine.networkChanged() }
    }

    func testSleepGivesUpTheReadsUnderWay() async throws {
        await givesUpAStuckRead { engine.suspend(); engine.resume() }
    }
}

/// The agent screens' engine as the app attaches it to the chats'.
@MainActor
final class AgentsInChatEngineTests: EngineTestCase {
    func testItIsToldWhoIsSignedInAndOfTheFeedsNews() async throws {
        let agents = FakeAgents(), chats = chats
        let say = Box<String>()
        fake.set { state in
            state.routes = { r in
                if r.route == "/events" {
                    return eventStream { out in
                        out.write(frame("snapshot", #"{"replies":[],"approvals":[],"tasks":[],"agents":[],"agentApprovals":[]}"#))
                        while !out.server.isStopping {
                            if let text = say.all.first {
                                out.write(text)
                                return out.waitForHangUp()
                            }
                            Thread.sleep(forTimeInterval: 0.01)
                        }
                    }
                }
                return agents.handle(r) ?? chats.handle(r)
            }
        }
        var told: [LiveNotification] = []
        var environment = AgentsEnvironment { told.append($0) }
        environment.pacing = TestPacing(holds: { $0 >= 10 }).pacing
        let screens = AgentsEngine(environment: environment)
        engine.agents = screens
        XCTAssertEqual(screens.state.phase, .hidden)
        await signIn()
        for _ in 0..<1000 where screens.state.sessions.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(screens.state.sessions.map(\.title), ["Fix the build"])

        agents.edit { $0.asks["c1"] = [FakeAgents.ask("q1")] }
        say.add(frame("agent_approval", #"{"id":"q1","computerId":"c1","agentId":"s1","state":"open"}"#))
        for _ in 0..<1000 where told.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(told.map(\.agent), [AgentRef(computer: "c1", agent: "s1")])
        XCTAssertEqual(told.first?.account, engine.accountKey)

        engine.signOut()
        XCTAssertEqual(screens.state, AgentsState())
    }

    /// A session's ask was answered elsewhere and the feed said nothing: the "Needs You" list reads
    /// again what the count comes from, and again when that one read fails.
    func testTheNeedsYouListCorrectsASessionsMarkUntilItAgrees() async throws {
        let agents = FakeAgents(), chats = chats
        agents.asks["c1"] = [FakeAgents.ask("q1")]
        fake.set { state in state.routes = { agents.handle($0) ?? chats.handle($0) } }
        var environment = AgentsEnvironment()
        environment.pacing = TestPacing(holds: { $0 >= 10 }).pacing
        let screens = AgentsEngine(environment: environment)
        engine.agents = screens
        await signIn()
        let ref = AgentRef(computer: "c1", agent: "s1")
        screens.watch([ref])
        func marked() -> Bool { screens.state.chatSessions[ref]?.asks.isEmpty == false }
        for _ in 0..<1000 where !marked() { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(marked())

        let list = WaitingListModel(try XCTUnwrap(engine.account).pages, computers: [("c1", "Laptop")])
        await list.load()
        XCTAssertEqual(list.items.count, 1)
        try await Task.sleep(nanoseconds: 1_500_000_000)
        agents.edit { $0.asks["c1"] = [] }
        await list.load()
        XCTAssertEqual(list.items, [])
        for _ in 0..<1000 where marked() { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertFalse(marked())

        // The one read after a change fails.
        agents.edit { $0.asks["c1"] = [FakeAgents.ask("q2")] }
        await list.load()
        for _ in 0..<1000 where !marked() { try await Task.sleep(nanoseconds: 5_000_000) }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        agents.edit { $0.asks["c1"] = [] }
        let reads = agents.calls("GET /agents/approvals").count
        // The list's own read goes through; the space's after it does not.
        await list.load()
        agents.edit { $0.fail["GET /agents/approvals"] = .init(status: 500, code: "internal") }
        for _ in 0..<1000 where agents.calls("GET /agents/approvals").count < reads + 2 {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        await list.load()
        for _ in 0..<1000 where marked() { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertFalse(marked())
    }

    func testUnsentAgentMessagesAreHandedBackWhenTheSignInEnds() async throws {
        let agents = FakeAgents(), chats = chats
        fake.set { state in state.routes = { agents.handle($0) ?? chats.handle($0) } }
        var back: [UnsentText] = []
        configure = { $0.returnUnsent = { back += $0 } }
        make()
        let screens = AgentsEngine(environment: AgentsEnvironment())
        engine.agents = screens
        await signIn()
        for _ in 0..<1000 where screens.state.sessions.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
        let ref = AgentRef(computer: "c1", agent: "s1")
        screens.open(ref, in: .window)
        agents.edit { $0.fail["POST /agents/messages"] = .init(status: 409, code: "computer_offline") }
        XCTAssertTrue(screens.send("keep me", to: ref))
        for _ in 0..<1000 where screens.state.notice == nil { try await Task.sleep(nanoseconds: 5_000_000) }
        let kept = [UnsentText(chatID: "agent/c1/s1", text: "keep me")]
        // As the app asks on quit.
        XCTAssertEqual(engine.unsentTexts(), kept)
        engine.signInEnded()
        XCTAssertEqual(back, kept)
    }
}
#endif

/// The cards of a chat: a session's state and asks without following it.
@MainActor
final class AgentsCardTests: AgentsEngineCase {
    private var shown: AgentChatSession? { engine.state.chatSessions[ref] }

    func testOnlyAnIdleSessionWithNothingAskedIsFinished() async throws {
        serve(); make()
        engine.watch([ref])
        await until { $0.chatSessions[self.ref]?.state == .idle }
        XCTAssertEqual(shown?.finished, true)
    }

    func testASessionThatAsksIsNotFinished() async throws {
        agents.edit { $0.asks["c1"] = [FakeAgents.ask("a1", agent: "s1", root: "s1")] }
        serve(); make()
        engine.watch([ref])
        await until { $0.chatSessions[self.ref]?.asks.count == 1 }
        XCTAssertEqual(shown?.finished, false)
    }

    func testAWatchedSessionHasItsStateAndAsksAndTheyAreAnswered() async throws {
        agents.edit { $0.asks["c1"] = [FakeAgents.ask("a1", agent: "s1", root: "s1")] }
        serve(); make()
        engine.watch([ref])
        await until { $0.chatSessions[self.ref]?.asks.count == 1 }
        XCTAssertEqual(shown?.state, .needsYou)
        XCTAssertTrue(agents.calls("GET /agents/events").isEmpty, "not followed")
        let ask = try XCTUnwrap(shown?.asks.first)
        let allow = try XCTUnwrap(ask.actions.first { $0.role != .deny })
        engine.answer(ask.id, action: allow.id, values: [:], of: ref)
        await until { $0.chatSessions[self.ref]?.asks.first.map { if case .answered = $0.status { true } else { false } } == true }
        XCTAssertEqual(agents.calls("POST /agents/approvals").count, 1)
    }

    func testAnAnswerFromTheCardStaysOnItWhileTheSessionIsHeld() async throws {
        agents.edit { $0.asks["c1"] = [FakeAgents.ask("a1", agent: "s1", root: "s1")] }
        serve(); make()
        await openSession()
        engine.open(nil, in: .window)
        engine.watch([ref])
        await until { $0.chatSessions[self.ref]?.asks.count == 1 }
        let ask = try XCTUnwrap(shown?.asks.first)
        let allow = try XCTUnwrap(ask.actions.first { $0.role != .deny })
        agents.edit { $0.asks["c1"] = [] }
        engine.answer(ask.id, action: allow.id, values: [:], of: ref)
        await until { $0.chatSessions[self.ref]?.asks.first.map { if case .answered = $0.status { true } else { false } } == true }
    }

    func testAnAnsweredAskDoesNotUnfinishASessionWhoseComputerSleeps() async throws {
        agents.edit { $0.asks["c1"] = [FakeAgents.ask("a1", agent: "s1", root: "s1")] }
        serve(); make()
        engine.watch([ref])
        await until { $0.chatSessions[self.ref]?.asks.count == 1 }
        let ask = try XCTUnwrap(shown?.asks.first)
        let allow = try XCTUnwrap(ask.actions.first { $0.role != .deny })
        agents.edit { $0.asks["c1"] = [] }
        engine.answer(ask.id, action: allow.id, values: [:], of: ref)
        await until { $0.chatSessions[self.ref]?.finished == true }
        XCTAssertEqual(shown?.asks.isEmpty, false, "the answered card stays")
        agents.edit { $0.computers = [FakeAgents.computer("c1", "Laptop", online: false)] }
        engine.take(.computer(id: "c1"))
        await until { $0.chatSessions[self.ref]?.state == .offline }
        XCTAssertEqual(shown?.finished, true)
    }

    func testOneThatIsNotOnItsComputerIsSaidSoAndAnOfflineComputerIsOffline() async throws {
        serve(); make()
        let lost = AgentRef(computer: "c1", agent: "nothing")
        engine.watch([lost])
        await until { $0.chatSessions[lost]?.state == .missing }
        engine.watch([AgentRef(computer: "gone", agent: "x")])
        await until { $0.chatSessions.values.first?.state == .missing }
    }
}

/// Trying a turn again, and what the session says it holds.
@MainActor
final class AgentsTurnTests: AgentsEngineCase {
    private func reverting(_ status: Int) {
        agents.edit { fake in
            fake.other = { route, _, _ in
                route == "POST /agents/revert"
                    ? (status == 204 ? .json("", status: 204) : .json(#"{"code":"forbidden","detail":"No."}"#, status: status))
                    : nil
            }
        }
    }

    func testTryingAgainTakesTheTurnBackAndThenSends() async throws {
        reverting(204)
        serve(); make()
        await openSession()
        engine.tryAgain("u1", text: "Once more", of: ref)
        await wait("sent after the revert") { sends.count == 1 }
        XCTAssertEqual(agents.calls("POST /agents/revert")[0].body["messageId"] as? String, "u1")
        XCTAssertEqual(sends[0].body["text"] as? String, "Once more")
    }

    func testNothingIsSentWhenTheTurnCannotBeTakenBack() async throws {
        reverting(403)
        serve(); make()
        await openSession()
        engine.tryAgain("u1", text: "Once more", of: ref)
        await until { $0.notice != nil }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertTrue(sends.isEmpty)
    }

    func testTryingAgainLeavesTheFilesOfTheMessageBoxWhereTheyAre() async throws {
        reverting(204)
        serve(); make()
        await openSession()
        try await attachNotes()
        engine.tryAgain("u1", text: "Once more", of: ref)
        await wait("sent after the revert") { sends.count == 1 }
        XCTAssertEqual((sends[0].body["uploads"] as? [String]) ?? [], [])
        XCTAssertEqual(engine.state.open?.attachments.count, 1)
        XCTAssertTrue(returned.isEmpty)
    }

    func testAWordlessTurnIsNotTakenBack() async throws {
        reverting(204)
        serve(); make()
        await openSession()
        engine.tryAgain("u1", text: "  ", of: ref)
        await until { $0.notice != nil }
        XCTAssertTrue(agents.calls("POST /agents/revert").isEmpty)
    }

    func testTheWordsAreKeptWhileTheTurnIsTakenBack() async throws {
        agents.edit { fake in
            fake.other = { route, _, _ in
                guard route == "POST /agents/revert" else { return nil }
                var reply = FakeCerea.Reply(status: 204)
                reply.delay = 0.3
                return reply
            }
        }
        serve(); make()
        await openSession()
        engine.tryAgain("u1", text: "Once more", of: ref)
        await wait("asked") { !agents.calls("POST /agents/revert").isEmpty }
        XCTAssertEqual(engine.unsentTexts().map(\.text), ["Once more"])
        // Once it went, it is the session's message and no longer kept apart.
        await wait("sent") { sends.count == 1 }
    }

    func testTokensAreKeptByKind() async throws {
        serve(); make()
        await openSession(extra: Frames.text("usage", ["used": 900, "max": 2000, "input": 700, "output": 200], id: "e:0"))
        await until { $0.open?.tokens != nil }
        XCTAssertEqual(engine.state.open?.tokens, AgentTokens(input: 700, output: 200))
    }
}
