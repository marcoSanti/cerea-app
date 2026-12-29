#if os(macOS) || os(Linux)
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import CereaCore

/// `ChatEngine` and `AgentsEngine`, joined as the app joins them, against a real Cerea, a real
/// galopin and a real opencode with a stand-in model. Only through
/// `scripts/real-server/run.mjs --agent`.
@MainActor
final class AgentsRealTests: XCTestCase {
    private var control: URL!
    private var folder = ""
    private var dir = ""
    private let preferences = MemoryPreferences()
    private var chat: ChatEngine!
    private var agents: AgentsEngine!
    private var notified: [LiveNotification] = []
    private var browsed = 0
    private var began = Date()

    private struct TimedOut: Error {}

    @discardableResult
    private func ask(_ action: String, _ body: [String: Any] = [:]) async throws -> [String: Any] {
        var request = URLRequest(url: control.appendingPathComponent(action))
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = 60
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, action)
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    /// What the stand-in model answers the coding agent next.
    private func answers(_ scenario: [String: Any]) async throws {
        try await ask("agentScenario", ["scenario": scenario])
    }

    private func says(_ words: [String]) async throws {
        try await answers(["content": words])
    }

    private func calls(_ tool: String, _ arguments: [String: Any], then words: [String]) async throws {
        let encoded = String(decoding: try JSONSerialization.data(withJSONObject: arguments), as: UTF8.self)
        try await answers(["toolCalls": [["id": "call_\(tool)", "name": tool, "arguments": encoded]],
                           "finishReason": "tool_calls", "content": words])
    }

    private func wait(_ what: String, _ seconds: Double = 60, _ check: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !check() {
            if Date() > end {
                let state = agents.state
                XCTFail("waited \(Int(seconds)) s for: \(what); phase \(state.phase), notice \(String(describing: state.notice)), "
                    + "start \(String(describing: state.start)), computers \(state.computers), sessions \(state.sessions), "
                    + "turn \(String(describing: state.open?.turn)), link \(String(describing: state.open?.link)), "
                    + "queued \(state.open?.queued ?? []), last messages \(String(describing: state.open?.messages.suffix(3))), "
                    + "notified \(notified)")
                throw TimedOut()
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        print(String(format: "agents: %5.1f s  ", Date().timeIntervalSince(began)) + what)
    }

    // MARK: The app's engines

    /// As `LiveDriver` joins them. The same directory and preferences: the next launch of one app.
    private func launch() {
        var live = LiveEnvironment(directory: dir, downloads: dir + "/downloads", deviceName: "Test computer",
                                   preferences: preferences) { [unowned self] url in
            browsed += 1
            let browser = Process()
            browser.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CEREA_SIGNIN_BROWSER"] ?? "")
            browser.arguments = [url.absoluteString, "allow"]
            try? browser.run()
        }
        live.appName = "Cerea core test"
        chat = ChatEngine(environment: live)
        agents = AgentsEngine(environment: AgentsEnvironment(notify: { [unowned self] in notified.append($0) }))
        chat.agents = agents
        chat.start()
    }

    // MARK: What is on screen

    private var open: AgentSession? { agents.state.open }
    private var blocks: [LiveBlock] { open?.messages.flatMap(\.blocks) ?? [] }

    private func texts(_ role: LiveMessage.Role) -> [String] {
        (open?.messages ?? []).filter { $0.role == role }.map { message in
            message.blocks.compactMap { if case .markdown(let text) = $0 { text } else { nil } }.joined()
        }
    }

    private var reply: String { texts(.assistant).joined(separator: "\n") }

    private var openAsk: LiveAsk? {
        blocks.lazy.compactMap { if case .ask(let ask) = $0, ask.status == .open { ask } else { nil } }.first
    }

    /// Waits for the ask, and allows it once: the choice is found by what it says, wherever it is.
    private func allowOnce(_ ref: AgentRef, _ what: String) async throws {
        try await wait("an approval for \(what) is open") { openAsk != nil }
        let card = try XCTUnwrap(openAsk)
        print("agents: approval “\(card.title)”: \(card.actions.map(\.label))")
        let once = try XCTUnwrap(card.actions.first { $0.label == "Allow once" }, "\(card.actions)")
        XCTAssertEqual(once.role, .primary, "the narrowest yes stands out: \(card.actions)")
        XCTAssertEqual(card.actions.filter { $0.role == .primary }.count, 1)
        XCTAssertEqual(open?.turn, .waiting)
        XCTAssertEqual(agents.state.sessions.first { $0.id == ref }?.mark, .needsYou)
        agents.answer(card.id, action: once.id, values: [:], of: ref)
        try await wait("\(what) is answered") { openAsk == nil }
    }

    private func idle(_ what: String, expecting text: String) async throws {
        try await wait(what, 90) { open?.turn == .idle && reply.contains(text) }
    }

    func testAgentSessionsAgainstARealServerGalopinAndOpencode() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let computer = environment["CEREA_AGENT_COMPUTER"], !computer.isEmpty,
              let address = environment["CEREA_API_SERVER"],
              let control = environment["CEREA_API_CONTROL"].flatMap(URL.init(string:)),
              let workspace = environment["CEREA_AGENT_WORKSPACE"],
              let project = environment["CEREA_AGENT_FOLDER"] else {
            throw XCTSkip("run through scripts/real-server/run.mjs --agent")
        }
        self.control = control
        folder = project
        began = Date()
        let watchdog = Watchdog(name, seconds: 420)
        dir = NSTemporaryDirectory() + "cereaagents-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer {
            watchdog.stop()
            chat?.suspend()
            try? FileManager.default.removeItem(atPath: dir)
        }

        // Sign in; the computer is there.
        launch()
        chat.submitServer(address)
        try await wait("signed in") { chat.state.phase == .signedIn }
        try await wait("the computer is listed, online, with its folder") {
            agents.state.phase == .ready && agents.state.computers.contains {
                $0.id == computer && $0.status == .online && $0.folders.contains { $0.id == workspace }
            }
        }

        // A new session, as the sheet makes one: it begins as the user's settings say.
        try await says(["The folder holds ", "a README ", "and greet.py."])
        let settings = try XCTUnwrap(agents.space?.client)
        let saved = AutoApprovalDraft(try await settings.autoApproval())
        var strict = saved
        strict.startStep = "deny"
        _ = try await settings.setAutoApproval(strict, since: saved)
        agents.beginStart(computer: computer, folder: workspace)
        try await wait("the sheet starts in the saved step") {
            agents.state.start?.loading == false && agents.state.start?.permissions == .plan
        }
        agents.cancelStart()
        _ = try await settings.setAutoApproval(saved, since: strict)
        agents.beginStart(computer: computer, folder: workspace)
        try await wait("the sheet has its choices") {
            agents.state.start.map { !$0.loading && !$0.models.isEmpty && !$0.modes.isEmpty } ?? false
        }
        XCTAssertNil(agents.state.start?.problem)
        XCTAssertEqual(agents.state.start?.engine, "opencode")
        XCTAssertEqual(agents.state.start?.model?.hasSuffix("agent-model"), true, "\(String(describing: agents.state.start))")
        XCTAssertTrue(agents.state.start?.modes.contains { $0.id == "build" } ?? false)
        XCTAssertEqual(agents.state.start?.permissions, .ask)
        agents.updateStart { $0.mode = "build" }
        agents.start("What is in this folder?")
        try await wait("the session is open") { open?.phase == .ready && agents.state.start == nil }
        let ref = try XCTUnwrap(open?.ref)
        XCTAssertEqual(ref.computer, computer)
        try await idle("the first reply ran to the end", expecting: "and greet.py.")
        XCTAssertEqual(texts(.user), ["What is in this folder?"])
        XCTAssertEqual(open?.permissions, .ask)
        try await wait("the session is listed, in its folder") {
            agents.state.sessions.contains { $0.id == ref && $0.folderID == workspace && $0.mark == .none }
        }

        // A file edit that asks.
        let greet = folder + "/greet.py"
        try await calls("edit", ["path": greet, "oldString": "\"Hello, \"", "newString": "\"Good day, \""],
                        then: ["I changed ", "the greeting."])
        XCTAssertTrue(agents.send("Change the greeting to Good day", to: ref))
        try await wait("an approval is open") { openAsk != nil }
        XCTAssertTrue(try String(contentsOfFile: greet, encoding: .utf8).contains("Hello, "), "not before it is allowed")
        try await allowOnce(ref, "the edit")
        try await idle("the edit's turn ended", expecting: "the greeting.")
        XCTAssertTrue(try String(contentsOfFile: greet, encoding: .utf8).contains("Good day, "))
        XCTAssertTrue(notified.isEmpty, "the session is on screen: \(notified)")

        // What changed.
        for scope in [AgentChanges.Scope.session, .uncommitted] {
            agents.showChanges(scope)
            try await wait("the changes (\(scope)) list greet.py") {
                agents.state.changes?.phase == .ready && agents.state.changes?.scope == scope
                    && agents.state.changes?.files.contains { $0.path == "greet.py" } == true
            }
            let file = try XCTUnwrap(agents.state.changes?.files.first { $0.path == "greet.py" })
            XCTAssertEqual(file.kind, .modified)
            XCTAssertNil(file.hidden)
            XCTAssertEqual([file.added, file.removed], [1, 1])
            let lines = file.hunks.flatMap(\.lines)
            XCTAssertTrue(lines.contains { $0.kind == .added && $0.text.contains("Good day, ") }, "\(lines)")
            XCTAssertTrue(lines.contains { $0.kind == .removed && $0.text.contains("Hello, ") }, "\(lines)")
            print("agents: changes \(scope): wider \(agents.state.changes?.wider ?? false)")
        }
        agents.showChanges(nil)
        try await wait("the panel is closed") { agents.state.changes == nil }

        // A second message while a turn runs, withdrawn; then stop.
        let words = (0..<120).map { "word-\($0) " }
        try await answers(["content": words, "chunkDelayMs": 100])
        XCTAssertTrue(agents.send("Tell me a long story", to: ref))
        try await wait("the reply streams") { open?.turn == .running && reply.contains("word-5 ") }
        XCTAssertFalse(reply.contains("word-119 "))
        XCTAssertEqual(open?.messages.last?.streaming, true)
        XCTAssertTrue(agents.send("Never mind this", to: ref))
        try await wait("the second message waits") { open?.queued.map(\.text) == ["Never mind this"] }
        XCTAssertFalse(texts(.user).contains("Never mind this"), "a queued message is not in the transcript too")
        let queued = try XCTUnwrap(open?.queued.first?.id)
        agents.withdraw(queued, of: ref)
        XCTAssertEqual(open?.queued, [])
        try await wait("the computer no longer holds it") { agents.space?.views[ref]?.fold.queued.isEmpty == true }
        XCTAssertNil(agents.state.notice)
        agents.stop(ref)
        try await wait("stopped") { open?.turn == .idle }
        XCTAssertNil(agents.state.notice)
        XCTAssertFalse(reply.contains("word-119 "))
        XCTAssertFalse(texts(.user).contains("Never mind this"), "\(texts(.user))")

        // Rename.
        agents.rename(ref, to: "Walked session")
        XCTAssertEqual(open?.title, "Walked session")
        try await wait("renamed") {
            agents.state.sessions.contains { $0.id == ref && $0.title == "Walked session" } && open?.title == "Walked session"
        }
        XCTAssertNil(agents.state.notice)

        // Off screen: an ask is told of.
        agents.open(nil, in: .window)
        try await wait("no session is on screen") { open == nil }
        notified = []
        try await calls("shell", ["command": "echo walked > note.txt"], then: ["The command ran."])
        XCTAssertTrue(agents.send("Write a note", to: ref))
        try await wait("told that it needs an answer") { notified.contains { $0.kind == .approval && $0.agent == ref } }
        XCTAssertEqual(notified.filter { $0.kind == .approval }.count, 1)
        XCTAssertEqual(notified.first?.title, "Walked session")
        XCTAssertEqual(notified.first?.chatID, "")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder + "/note.txt"))
        // Answered from the card of a chat, the session still not followed.
        agents.watch([ref])
        try await wait("the card has the ask") {
            agents.state.chatSessions[ref]?.state == .needsYou && agents.state.chatSessions[ref]?.asks.isEmpty == false
        }
        let asked = try XCTUnwrap(agents.state.chatSessions[ref]?.asks.first)
        let once = try XCTUnwrap(asked.actions.first { $0.role != .deny })
        agents.answer(asked.id, action: once.id, values: [:], of: ref)
        try await wait("the command ran") { FileManager.default.fileExists(atPath: folder + "/note.txt") }
        try await wait("the card says idle") { agents.state.chatSessions[ref]?.state == .idle }
        agents.watch([])
        agents.open(ref, in: .window)
        try await idle("the command's turn ended", expecting: "The command ran.")
        XCTAssertEqual(try String(contentsOfFile: folder + "/note.txt", encoding: .utf8), "walked\n")

        // And a turn that ends off screen.
        agents.open(nil, in: .window)
        notified = []
        try await answers(["content": (0..<20).map { "slow-\($0) " }, "chunkDelayMs": 100])
        XCTAssertTrue(agents.send("Say something", to: ref))
        try await wait("told that it finished") { notified.contains { $0.kind == .reply && $0.agent == ref } }
        XCTAssertEqual(notified.count, 1, "\(notified)")
        agents.open(ref, in: .window)
        try await idle("back to it, with the reply", expecting: "slow-19")

        // The server can't be reached: the message is not sent, and is sent again only on a retry.
        try await says(["Back again."])
        try await ask("down")
        try await wait("the stream is no longer live") { open?.link != .live }
        XCTAssertTrue(agents.send("Are you there?", to: ref))
        try await wait("not sent") { open?.messages.last?.blocks.contains(.notSent(.offline)) == true }
        let unsent = try XCTUnwrap(open?.messages.last?.id)
        XCTAssertFalse(reply.isEmpty, "what was read stays on screen")
        try await ask("up")
        chat.reload()
        try await wait("live again, the computer online", 90) {
            open?.link == .live && agents.state.computers.first { $0.id == computer }?.status == .online
        }
        XCTAssertEqual(open?.messages.last?.id, unsent, "nothing was sent by itself")
        agents.retry(unsent, of: ref)
        try await idle("sent on the retry, and answered", expecting: "Back again.")
        XCTAssertEqual(texts(.user).filter { $0 == "Are you there?" }.count, 1, "\(texts(.user))")
        let said = texts(.user), answered = reply

        // A relaunch: the same data directory, new engines.
        chat.suspend()
        agents.setAccount(nil)
        notified = []
        let signIns = browsed
        launch()
        try await wait("signed in again without the browser") { chat.state.phase == .signedIn }
        try await wait("the session is listed again") {
            agents.state.sessions.contains { $0.id == ref && $0.title == "Walked session" }
        }
        agents.open(ref, in: .window)
        try await wait("opened with its messages") { open?.phase == .ready && texts(.user) == said && reply == answered }
        XCTAssertEqual(browsed, signIns)
        XCTAssertEqual(open?.turn, .idle)
        XCTAssertNil(openAsk)
        XCTAssertTrue(notified.isEmpty, "what was there is not news: \(notified)")

        // Delete.
        agents.delete(ref)
        try await wait("deleted") { open == nil && !agents.state.sessions.contains { $0.id == ref } }
        XCTAssertNil(agents.state.notice)
        let client = try XCTUnwrap(agents.space?.client)
        let left = try await client.agents(computer: computer).items.map(\.id)
        XCTAssertFalse(left.contains(ref.agent))
        XCTAssertTrue(try String(contentsOfFile: greet, encoding: .utf8).contains("Good day, "), "the folder's files stay")
    }
}
#endif
