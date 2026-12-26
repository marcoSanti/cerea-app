#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// What "In This Chat" lists and what its button says.
final class ChatPanelTests: XCTestCase {
    private func decode<T: Decodable>(_ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    private func message(_ id: String, at: String, _ sessions: [(String, String, String)]) throws -> Message {
        let updates = sessions.map { session, action, title in
            #"{"type":"agentSession","id":"\#(session)","afterPart":0,"agentSession":{"action":"\#(action)","deviceId":"c","workspaceId":"w","sessionId":"\#(session)","title":"\#(title)","labels":{"device":"Mac","workspace":"app"}}}"#
        }
        return try decode(#"{"id":"\#(id)","role":"assistant","createdAt":"\#(at)","parts":[],"updates":[\#(updates.joined(separator: ","))]}"#)
    }

    private func helper(_ id: String, _ status: String, archived: Bool = false) throws -> SubAgent {
        try decode(#"{"uuid":"\#(id)","messageId":"m","title":"\#(id)","status":"\#(status)","archived":\#(archived)}"#)
    }

    private func task(_ id: String, _ state: String, archived: Bool = false) throws -> BackgroundTask {
        try decode(#"{"id":"\#(id)","conversationId":"c","title":"\#(id)","state":"\#(state)","archived":\#(archived)}"#)
    }

    private func session(_ id: String) -> ChatStartedSession {
        ChatStartedSession(ref: AgentRef(computer: "c", agent: id), title: id)
    }

    func testOneRowASessionTheOneAskedLastFirst() throws {
        let found = ChatStartedSession.collect([
            try message("1", at: "2026-01-01", [("a", "started", "Fix"), ("b", "started", "Look"), ("d", "started", "Gone")]),
            try message("2", at: "2026-01-02", [("a", "prompted", ""), ("d", "deleted", "Gone")]),
            try message("3", at: "2026-01-03", [("b", "ended", "Look")]),
        ])
        XCTAssertEqual(found.map(\.ref.agent), ["a", "b"])
        XCTAssertEqual(found.map(\.title), ["Fix", "Look"])
        XCTAssertEqual(found.map(\.at), ["2026-01-02", "2026-01-01"], "being told that one ended is not asking it")
        XCTAssertEqual(found.first?.computer, "Mac")
        XCTAssertEqual(found.first?.folder, "app")
    }

    func testSettledMessagesAreNotDecodedAgain() throws {
        let cache = TranscriptCache()
        var messages = [try message("1", at: "2026-01-01", [("a", "started", "Fix")]),
                        try message("2", at: "2026-01-02", [("b", "started", "Look")])]
        messages[1].status = Open(.running)
        func check(_ step: String, decodes: [String], line: UInt = #line) {
            let before = cache.decoded.count
            XCTAssertEqual(ChatStartedSession.collect(messages, updates: cache.sessionUpdates),
                           ChatStartedSession.collect(messages), step, line: line)
            XCTAssertEqual(Array(cache.decoded.dropFirst(before)), decodes, step, line: line)
        }
        check("at first", decodes: ["1", "2"])
        check("one still written", decodes: ["2"])
        messages[1].status = Open(.done)
        check("ended", decodes: ["2"])
        check("all settled", decodes: [])
        messages[0].updates = try message("1", at: "2026-01-01", [("a", "deleted", "Fix")]).updates
        check("changed", decodes: ["1"])
        // Another branch, and back.
        let kept = messages[1]
        messages[1] = try message("3", at: "2026-01-03", [("d", "started", "Other")])
        check("branched", decodes: ["3"])
        messages[1] = kept
        check("back", decodes: [])
    }

    func testALostFeedDoesNotKeepTheChatWorking() throws {
        var feed = FeedState()
        feed.replies = [try decode(#"{"conversationId":"c","messageId":"m","state":"streaming"}"#)]
        feed.tasks = [try decode(#"{"id":"1","conversationId":"c","state":"running"}"#)]
        func work(replying: Bool = false, current: Bool) -> Int {
            LiveChatWork(feed: feed, chat: "c", asks: [], replying: replying, current: current, helpers: 0).working
        }
        feed.connected = true
        XCTAssertEqual(work(current: false), 2)
        XCTAssertEqual(work(current: true), 1, "the chat on screen knows its reply ended")
        feed.connected = false
        XCTAssertEqual(work(current: false), 0)
        XCTAssertEqual(work(current: true), 0)
        XCTAssertEqual(work(replying: true, current: true), 1)
    }

    func testOnlyWhatIsFinishedFolds() throws {
        let work = ChatWorkList(
            subAgents: [try helper("run", "running"), try helper("done", "done"), try helper("bad", "failed"),
                        try helper("old", "failed", archived: true)],
            tasks: [try task("ask", "needs_user"), try task("cut", "interrupted"), try task("new", "paused"),
                    try task("ok", "done"), try task("put", "done", archived: true)])
        let lists = ChatPanelLists(work, sessions: [session("idle"), session("busy"), session("lost")],
                                   finished: [AgentRef(computer: "c", agent: "idle")],
                                   gone: [AgentRef(computer: "c", agent: "lost")])
        XCTAssertEqual(lists.open.subAgents.map(\.uuid), ["run", "bad"])
        XCTAssertEqual(lists.open.tasks.map(\.id), ["ask", "cut", "new"])
        XCTAssertEqual(lists.open.sessions.map(\.ref.agent), ["busy"])
        XCTAssertEqual(lists.completed.count, 3)
        XCTAssertEqual(lists.archived.subAgents.map(\.uuid), ["old"])
        XCTAssertEqual(lists.archived.tasks.map(\.id), ["put"])
        XCTAssertEqual(lists.fold(of: .task("ok")), .completed)
        XCTAssertEqual(lists.fold(of: .task("put")), .archived)
        XCTAssertEqual(lists.fold(of: .helper("run")), .open)
    }

    func testARowWithItsQuestionOpenStaysWhereItWasAsked() throws {
        let work = ChatWorkList(subAgents: [try helper("h", "done")])
        XCTAssertEqual(ChatPanelLists(work, asked: (.helper("h"), .open)).open.count, 1)
        let ref = AgentRef(computer: "c", agent: "s")
        let lists = ChatPanelLists(sessions: [session("s")], finished: [ref], asked: (.session(ref), .open))
        XCTAssertEqual(lists.open.sessions.count, 1)
        XCTAssertTrue(lists.completed.isEmpty)
    }

    func testWhatTheButtonSays() throws {
        let tasks: [FeedTask] = [try decode(#"{"id":"1","conversationId":"c","state":"running"}"#),
                                 try decode(#"{"id":"2","conversationId":"c","state":"needs_user"}"#)]
        XCTAssertEqual(LiveChatWork(tasks: tasks, asks: ["q"], replying: true, helpers: 0),
                       LiveChatWork(working: 2, needsYou: 2))
        XCTAssertEqual(LiveChatWork(tasks: [], asks: [], replying: true, helpers: 3).working, 3)
        XCTAssertEqual(LiveChatWork(tasks: [], asks: [], replying: false, helpers: 0), LiveChatWork())
        XCTAssertTrue(ChatActivity().isQuiet)
        XCTAssertTrue(ChatActivity(sessions: [.idle, .offline, .failed, .checking]).isQuiet)
        let both = ChatActivity(own: LiveChatWork(working: 1), sessions: [.working, .needsYou], mark: .needsYou)
        XCTAssertEqual(both.working, 2)
        XCTAssertEqual(both.needsYou, 1)
        XCTAssertEqual(ChatActivity(mark: .working).working, 1, "a session whose card is not loaded")
    }
}
#endif
