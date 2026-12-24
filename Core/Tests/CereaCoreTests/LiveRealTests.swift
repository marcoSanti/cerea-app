#if os(macOS) || os(Linux)
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import CereaCore

/// `ChatEngine` against a real Cerea, only through `scripts/real-server/run.mjs`.
@MainActor
final class LiveRealTests: XCTestCase {
    private var control: URL!
    private var server = ""
    private var dirs: [String] = []
    private var engines: [ChatEngine] = []
    private var waiter: (engine: ChatEngine, check: (LiveState) -> Bool, wake: CheckedContinuation<Void, Never>)?
    private var notices: [LiveNotification] = []

    private func ask(_ action: String, _ body: [String: Any] = [:]) async throws {
        var request = URLRequest(url: control.appendingPathComponent(action))
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = 300
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, action)
    }

    private func answer(_ scenario: [String: Any]) async throws {
        var scenario = scenario
        scenario["nonStreamContent"] = "A real walk"
        try await ask("scenario", ["key": "default", "scenario": scenario])
    }

    private func browse(_ url: URL) {
        let browser = Process()
        browser.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CEREA_SIGNIN_BROWSER"] ?? "")
        browser.arguments = [url.absoluteString, "allow"]
        try? browser.run()
    }

    private func make() -> ChatEngine {
        let dir = NSTemporaryDirectory() + "cerealive-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        dirs.append(dir)
        var env = LiveEnvironment(directory: dir, downloads: dir + "/downloads", deviceName: "Test computer",
                                  preferences: MemoryPreferences()) { [unowned self] in self.browse($0) }
        env.appName = "Cerea core test"
        env.notify = { [unowned self] in self.notices.append($0) }
        let engine = ChatEngine(environment: env)
        engine.onChange = { [unowned self, unowned engine] in
            if let waiter, waiter.engine === engine, waiter.check(engine.state) { self.waiter = nil; waiter.wake.resume() }
        }
        engines.append(engine)
        return engine
    }

    private func until(_ what: String, _ engine: ChatEngine, seconds: Int = 90, _ check: @escaping (LiveState) -> Bool) async {
        if !check(engine.state) {
            let timeout = Task { @MainActor in
                try await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000)
                let state = engine.state
                XCTFail("waited for: \(what). connection \(state.connection), notice \(String(describing: state.notice)), "
                    + "last \(String(describing: state.transcript.messages.last))")
                if let waiter { self.waiter = nil; waiter.wake.resume() }
            }
            await withCheckedContinuation { waiter = (engine, check, $0) }
            timeout.cancel()
        }
        print("live: \(what)")
    }

    private static func text(_ message: LiveMessage?) -> String {
        (message?.blocks ?? []).compactMap { if case .markdown(let text) = $0 { text } else { nil } }.joined()
    }

    private static func last(_ state: LiveState) -> String { text(state.transcript.messages.last) }
    private static func user(_ state: LiveState) -> LiveMessage? { state.transcript.messages.last { $0.role == .user } }

    private static func done(_ state: LiveState, _ expected: String) -> Bool {
        !state.composer.streaming && last(state).contains(expected)
    }

    private func signIn(_ engine: ChatEngine) async {
        engine.submitServer(server)
        await until("signed in", engine) {
            $0.phase == .signedIn && $0.sidebar.phase == .loaded && !$0.composer.models.isEmpty
        }
    }

    func testTheEngineAgainstARealServer() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["CEREA_API_SERVER"],
              let control = environment["CEREA_API_CONTROL"].flatMap(URL.init(string:)) else {
            throw XCTSkip("run through scripts/real-server/run.mjs")
        }
        self.control = control
        server = address
        let watchdog = Watchdog(name, seconds: 540)
        defer {
            watchdog.stop()
            engines.forEach { $0.suspend() }
            dirs.forEach { try? FileManager.default.removeItem(atPath: $0) }
        }

        try await ask("seed")
        let a = make()
        await signIn(a)
        XCTAssertEqual(a.state.sidebar.chats.count, 6)
        XCTAssertEqual(a.state.account.name, "Core Tester")

        // Open a seeded chat with two answers to its last question.
        a.search("marmalade")
        await until("found by search", a) { $0.sidebar.results?.count == 1 }
        let main = try XCTUnwrap(a.state.sidebar.results?.first?.id)
        a.search("")
        a.open(main)
        await until("opened", a) { $0.openID == main && $0.transcript.messages.count == 6 }
        XCTAssertEqual(a.state.transcript.messages.last?.branchCount, 2)
        let answerID = try XCTUnwrap(a.state.transcript.messages.last?.id)
        a.showBranch(answerID, -1)
        await until("the other answer", a) { Self.last($0) == "Answer number 3 about marmalade." }

        // Send in a new chat and watch it stream.
        a.open(nil)
        let words = (0..<30).map { "word-\($0) " }
        try await answer(["content": words, "chunkDelayMs": 150, "finishReason": "stop"])
        XCTAssertTrue(a.send("Tell me slowly"))
        XCTAssertEqual(Self.text(Self.user(a.state)), "Tell me slowly")
        await until("streaming", a) { $0.composer.streaming && Self.last($0).contains("word-3") }
        XCTAssertFalse(Self.last(a.state).contains("word-29"))

        await until("the chat got its id", a) { $0.openID.map { !$0.hasPrefix("new-") } == true }
        let chat = try XCTUnwrap(a.state.openID)

        // A second client, on the same chat, while it is written.
        let b = make()
        await signIn(b)
        b.open(chat)
        await until("the second client follows", b) { $0.composer.streaming && Self.last($0).contains("word-5") }
        await until("finished for the second client", b) { Self.done($0, "word-29") }
        await until("finished", a) { Self.done($0, "word-29") }
        XCTAssertEqual(Self.last(a.state), words.joined())

        // Stop.
        try await answer(["content": words, "chunkDelayMs": 200, "finishReason": "stop"])
        XCTAssertTrue(a.send("Now stop"))
        await until("streaming before stop", a) { $0.composer.streaming && Self.last($0).contains("word-2") }
        a.stop()
        await until("stopped", a) {
            !$0.composer.streaming && $0.transcript.messages.last?.blocks.contains(.stopped) == true
        }
        XCTAssertFalse(Self.last(a.state).contains("word-29"))
        XCTAssertEqual(a.state.transcript.messages.count, 4)

        // The second client saw the new messages without being asked.
        await until("the second client has them", b) { $0.transcript.messages.count == 4 && !$0.composer.streaming }

        // Retry: a second answer.
        try await answer(["content": ["A better answer."], "finishReason": "stop"])
        a.retry(try XCTUnwrap(a.state.transcript.messages.last?.id))
        await until("retried", a) { Self.done($0, "A better answer.") }
        XCTAssertEqual(a.state.transcript.messages.last?.branchCount, 2)
        XCTAssertEqual(a.state.transcript.messages.count, 4)

        // Edit: a second branch of the question.
        try await answer(["content": ["About the edit."], "finishReason": "stop"])
        a.edit(try XCTUnwrap(Self.user(a.state)?.id), "Edited question")
        await until("edited", a) { Self.done($0, "About the edit.") }
        XCTAssertEqual(Self.text(Self.user(a.state)), "Edited question")
        XCTAssertEqual(Self.user(a.state)?.branchCount, 2)
        a.showBranch(try XCTUnwrap(Self.user(a.state)?.id), -1)
        await until("the question before", a) { Self.text(Self.user($0)) == "Now stop" }

        // An attachment.
        let file = URL(fileURLWithPath: dirs[0] + "/notes.txt")
        try Data("a line of notes\n".utf8).write(to: file)
        a.attach([(file, "text/plain")])
        await until("uploaded", a) { $0.composer.attachments.count == 1 && $0.composer.attachments[0].sent == nil }
        XCTAssertNil(a.state.composer.attachments.first?.failed)
        try await answer(["content": ["I read it."], "finishReason": "stop"])
        XCTAssertTrue(a.send("Read this"))
        await until("answered with a file", a) { Self.done($0, "I read it.") }
        await until("the file is on the message", a) { state in
            (Self.user(state)?.blocks ?? []).contains { if case .files(let f) = $0 { f.first?.ref != nil } else { false } }
        }
        let held = (Self.user(a.state)?.blocks ?? []).compactMap { if case .files(let f) = $0 { f.first } else { nil } }.first
        let fetched = await a.fetch(try XCTUnwrap(held))
        XCTAssertEqual(try String(contentsOf: try XCTUnwrap(fetched), encoding: .utf8), "a line of notes\n")
        print("live: the file downloaded again")

        // A question from the assistant, answered.
        let question: [String: Any] = ["questions": [["question": "Which colour?", "header": "Colour", "multiSelect": false,
                                                      "options": [["label": "Blue", "description": "Like the sea"],
                                                                  ["label": "Green", "description": "Like a field"]]]]]
        let arguments = String(decoding: try JSONSerialization.data(withJSONObject: question), as: UTF8.self)
        a.open(nil)
        try await answer(["content": [], "toolCalls": [["id": "call-1", "name": "ask_user_question", "arguments": arguments]],
                          "finishReason": "tool_calls"])
        XCTAssertTrue(a.send("Ask me"))
        var asked: LiveAsk?
        await until("a question", a) { state in
            asked = (state.transcript.messages.flatMap(\.blocks))
                .compactMap { if case .ask(let q) = $0, q.status == .open { q } else { nil } }.first
            return asked != nil
        }
        let pending = try XCTUnwrap(asked)
        print("live: asked \(pending.title), fields \(pending.fields.map(\.label)), actions \(pending.actions.map(\.label))")
        let field = try XCTUnwrap(pending.fields.first)
        await until("marked waiting", a) { $0.sidebar.chats.contains { $0.mark == .waiting } }
        try await answer(["content": ["Blue it is."], "finishReason": "stop"])
        a.answer(pending.id, action: try XCTUnwrap(pending.actions.first { $0.role != .deny }?.id), values: [field.id: ["Blue"]])
        await until("answered", a) { Self.done($0, "Blue it is.") }
        let asking = try XCTUnwrap(a.state.openID)

        // The other client was told about the reply it did not watch.
        notices = []
        b.setActive(false)
        try await answer(["content": ["Told you."], "finishReason": "stop"])
        XCTAssertTrue(a.send("Anything else?"))
        await until("replied", a) { Self.done($0, "Told you.") }
        await until("the list of the other client has it", b) { $0.sidebar.chats.contains { $0.id == asking } }
        for _ in 0..<50 where !notices.contains(where: { $0.chatID == asking }) { try await Task.sleep(nanoseconds: 100_000_000) }
        XCTAssertTrue(notices.contains { $0.chatID == asking && $0.kind == .reply }, "\(notices)")

        // The server restarts in the middle of a reply.
        a.open(nil)
        let long = (0..<60).map { "part-\($0) " }
        try await answer(["content": long, "chunkDelayMs": 200, "finishReason": "stop"])
        XCTAssertTrue(a.send("Keep going"))
        await until("streaming before the restart", a) { $0.composer.streaming && Self.last($0).contains("part-4") }
        try await ask("restart")
        a.reload()
        await until("back after the restart, the reply over", a, seconds: 150) {
            $0.connection == .online && !$0.composer.streaming
        }
        let after = a.state.transcript.messages.last
        print("live: after the restart the reply is \(Self.last(a.state).count) characters, "
            + "blocks \(after?.blocks.map { String("\($0)".prefix(60)) } ?? [])")
        XCTAssertEqual(a.state.transcript.messages.count, 2)
        XCTAssertTrue(Self.last(a.state).hasPrefix("part-0 "))
        try await answer(["content": ["Still here."], "finishReason": "stop"])
        XCTAssertTrue(a.send("Are you there?"))
        await until("sends again after the restart", a) { Self.done($0, "Still here.") }

        // Rename, move to and out of a project is covered by the client's test; delete.
        let restarted = try XCTUnwrap(a.state.openID)
        a.rename(restarted, "After the restart")
        await until("renamed for the other client", b) {
            $0.sidebar.chats.contains { $0.id == restarted && $0.title == "After the restart" }
        }
        a.delete(restarted)
        await until("deleted", a) { s in s.openID == nil && !s.sidebar.chats.contains { $0.id == restarted } }
        await until("deleted for the other client", b) { s in !s.sidebar.chats.contains { $0.id == restarted } }

        a.signOut()
        b.signOut()
    }
}
#endif
