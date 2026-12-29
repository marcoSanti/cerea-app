#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// Messages sent while a reply runs, through the app's engine against a real Cerea that keeps them
/// (contract revision 4). Run as the other parity walks, with `CEREA_API_REVISION=4`. After each
/// walk the chat's thread on the server is read: every message is in it exactly once.
@MainActor
final class ParityRealWaitingTests: ParityRealCase {
    /// What was taken back into the box, by the first engine and by the second.
    private var taken: [String] = []
    private var takenElsewhere: [String] = []
    private var other: ChatEngine?

    override func setUp() async throws {
        try await super.setUp()
        try XCTSkipIf(Self.serverRevision < 4, "this server keeps no waiting messages")
        taken = []
        takenElsewhere = []
    }

    override func tearDown() async throws {
        other?.suspend()
        other = nil
        // A walk that failed leaves nothing held or cut for the next one.
        if control != nil {
            _ = try? await ask("release")
            _ = try? await ask("down")
            _ = try? await ask("up")
        }
        try await super.tearDown()
    }

    private func engine(_ folder: String, _ back: @escaping @MainActor (String) -> Void) -> ChatEngine {
        var live = LiveEnvironment(directory: folder, downloads: folder + "/downloads", deviceName: "Test computer",
                                   preferences: MemoryPreferences()) { url in
            let browser = Process()
            browser.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CEREA_SIGNIN_BROWSER"] ?? "")
            browser.arguments = [url.absoluteString, "allow"]
            try? browser.run()
        }
        live.appName = "Cerea core test"
        live.takenBack = { back($0.text) }
        return ChatEngine(environment: live)
    }

    override func launch() {
        chat = engine(dir) { [unowned self] in taken.append($0) }
    }

    /// A second device of the same account.
    private func secondDevice() async throws -> ChatEngine {
        try await pace()
        let folder = dir + "/second"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let second = engine(folder) { [unowned self] in takenElsewhere.append($0) }
        other = second
        second.submitServer(server)
        try await wait("the second device is signed in", 60) {
            second.state.phase == .signedIn && second.state.sidebar.phase == .loaded
        }
        return second
    }

    // MARK: Steps

    private var waiting: [LiveWaiting] { chat.state.composer.waiting }

    /// Every line is on the server: none is on its way.
    private var stored: Bool { waiting.allSatisfy { !$0.busy && !$0.unconfirmed } }

    /// A new chat whose reply the model holds until `release`. Returns the chat's id.
    private func replying(_ question: String = "First question", scenario: [String: Any]? = nil) async throws -> String {
        try await ask("scenario", ["key": "default", "scenario": (scenario ?? [
            "content": ["An answer."], "nonStreamContent": "Waiting walk", "finishReason": "stop",
        ]).merging(["hold": true]) { _, new in new }])
        chat.open(nil)
        XCTAssertTrue(chat.send(question))
        try await wait("a reply runs") {
            chat.state.openID?.hasPrefix("new-") == false && chat.state.composer.streaming
                && messages.contains { $0.role == .assistant }
        }
        // The send is taken: the server has the chat and the reply.
        let id = try XCTUnwrap(chat.state.openID)
        try await until("the server has the reply") { try await self.thread(id).count >= 2 }
        return id
    }

    private func until(_ what: String, _ seconds: Double = 60, _ check: () async throws -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !((try? await check()) ?? false) {
            if Date() > end {
                XCTFail("waited \(Int(seconds)) s for: \(what); waiting \(chat.state.composer.waiting); "
                    + "notice \(String(describing: chat.state.notice))")
                throw TimedOut()
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        step(what)
    }

    /// The thread as the server has it, oldest first. These walks never branch: one that did would
    /// show as a message off the path.
    private func thread(_ id: String) async throws -> [Message] {
        let client = try XCTUnwrap(chat.account?.client)
        var cursor: String?
        var tree = MessageTree()
        var count = 0
        repeat {
            let page = try await client.messages(conversation: id, cursor: cursor)
            tree.insert(page.items)
            count += page.items.count
            cursor = page.nextCursor
        } while cursor != nil
        guard let leaf = tree.defaultLeaf() else { return [] }
        let path = tree.path(to: leaf).messages
        XCTAssertEqual(path.count, count, "one branch")
        return path.filter { $0.role.known != .system }
    }

    private func held(_ id: String) async throws -> [WaitingMessage] {
        try await XCTUnwrap(chat.account?.client).waitingMessages(conversation: id)
    }

    private func words(_ message: Message) -> String {
        message.parts.filter { $0.type.known == .text }.compactMap(\.text).joined()
    }

    /// The reply is over, nothing waits anywhere, and each of `once` is in exactly one user message,
    /// each of `never` in none.
    @discardableResult
    private func settled(_ id: String, once: [String], never: [String] = [],
                         file: StaticString = #filePath, line: UInt = #line) async throws -> [Message] {
        try await until("\(once) in the thread and all over") {
            let all = try await self.thread(id)
            let said = all.filter { $0.role.known == .user }.map(self.words).joined(separator: "\n\n")
            let rows = try await self.held(id)
            return once.allSatisfy(said.contains) && !all.contains { $0.role.known == .assistant && $0.isUnfinished }
                && rows.isEmpty && !self.chat.state.composer.streaming && self.waiting.isEmpty
        }
        // Long enough for a second copy to show.
        try await Task.sleep(nanoseconds: 1_500_000_000)
        let all = try await thread(id)
        let said = all.filter { $0.role.known == .user }.map(words)
        let pieces = said.flatMap { $0.components(separatedBy: "\n\n") }
        for text in once {
            XCTAssertEqual(pieces.filter { $0 == text }.count, 1, "\(text) once in \(said)", file: file, line: line)
        }
        for text in never {
            XCTAssertFalse(pieces.contains(text), "\(text) not in \(said)", file: file, line: line)
        }
        // And the app shows the same.
        let shown = messages.filter { $0.role == .user }.map { text($0) }.flatMap { $0.components(separatedBy: "\n\n") }
        for text in once {
            XCTAssertEqual(shown.filter { $0 == text }.count, 1, "\(text) once on screen: \(shown)", file: file, line: line)
        }
        return all
    }

    private func line(_ text: String) throws -> String {
        try XCTUnwrap(waiting.first { $0.text == text }, "no line \(text) in \(waiting)").id
    }

    // MARK: The walks

    func testMessagesWaitAndAreReadAfterTheReply() async throws {
        try await signIn()
        let id = try await replying()
        XCTAssertTrue(chat.send("And pears?"))
        XCTAssertTrue(chat.send("And plums?"))
        try await wait("two wait") { waiting.map(\.text) == ["And pears?", "And plums?"] && stored }
        let rows = try await held(id)
        XCTAssertEqual(rows.compactMap(\.text), ["And pears?", "And plums?"])
        let before = try await thread(id)
        XCTAssertEqual(before.count, 2, "not sent while the reply runs")

        try await ask("release")
        let all = try await settled(id, once: ["First question", "And pears?", "And plums?"])
        XCTAssertEqual(all.map { $0.role.known }, [.user, .assistant, .user, .assistant], "\(all.map(words))")
        XCTAssertEqual(all.count > 2 ? all[2].parentId : nil, all.count > 1 ? all[1].id : "", "under the reply it waited for")
        XCTAssertEqual(taken, [])
    }

    func testAWaitingMessageIsReadAtTheNextToolStep() async throws {
        try await signIn()
        let arguments = String(decoding: try JSONSerialization.data(withJSONObject: [
            "command": "create", "identifier": "note", "type": "markdown", "title": "A note", "content": "# Jam\n",
        ]), as: UTF8.self)
        let id = try await replying(scenario: [
            "content": ["The note is made."], "nonStreamContent": "Waiting walk", "finishReason": "tool_calls",
            "toolCallsOnce": true, "toolCalls": [["id": "call-note", "name": "artifact", "arguments": arguments]],
        ])
        XCTAssertTrue(chat.send("Shorter, please"))
        try await wait("it waits") { waiting.map(\.text) == ["Shorter, please"] && stored }

        try await ask("release")
        let all = try await settled(id, once: ["First question", "Shorter, please"])
        XCTAssertEqual(all.map { $0.role.known }, [.user, .assistant, .user, .assistant], "\(all.map(words))")
        if all.count == 4 {
            XCTAssertEqual(words(all[1]), "", "the reply ended after its tool step")
            XCTAssertTrue(all[1].parts.contains { $0.type.known != .text }, "\(all[1].parts)")
            XCTAssertEqual(words(all[3]), "The note is made.")
            XCTAssertEqual(all[2].parentId, all[1].id)
        }
        XCTAssertEqual(taken, [])
    }

    func testEditingAndCancellingWaitingMessages() async throws {
        try await signIn()
        let id = try await replying()
        for text in ["To edit", "To drop", "To keep"] { XCTAssertTrue(chat.send(text)) }
        try await wait("three wait") { waiting.count == 3 && stored }
        chat.editWaiting(try line("To edit"))
        chat.cancelWaiting(try line("To drop"))
        try await wait("one is left") { waiting.map(\.text) == ["To keep"] && stored }
        XCTAssertEqual(taken, ["To edit"])
        let rows = try await held(id)
        XCTAssertEqual(rows.compactMap(\.text), ["To keep"])
        // The edited words are sent again, as from the box.
        XCTAssertTrue(chat.send("Edited"))
        try await wait("two wait") { waiting.map(\.text) == ["To keep", "Edited"] && stored }

        try await ask("release")
        try await settled(id, once: ["First question", "To keep", "Edited"], never: ["To edit", "To drop"])
    }

    func testStopBringsTheWordsBack() async throws {
        try await signIn()
        let id = try await replying()
        XCTAssertTrue(chat.send("One"))
        XCTAssertTrue(chat.send("Two"))
        try await wait("two wait") { waiting.count == 2 && stored }
        chat.stop()
        try await wait("back in the box") { !chat.state.composer.streaming && waiting.isEmpty && taken.count == 2 }
        XCTAssertEqual(taken, ["One", "Two"])
        try await ask("release")
        try await settled(id, once: ["First question"], never: ["One", "Two"])
        XCTAssertEqual(taken.count, 2)
    }

    /// Stop at once, with the message still on its way to the server.
    func testStopRightAfterSendingAWaitingMessage() async throws {
        try await signIn()
        let id = try await replying()
        XCTAssertTrue(chat.send("Just sent"))
        chat.stop()
        try await wait("back in the box") { !chat.state.composer.streaming && waiting.isEmpty && !taken.isEmpty }
        try await ask("release")
        try await settled(id, once: ["First question"], never: ["Just sent"])
        XCTAssertEqual(taken, ["Just sent"])
    }

    /// Sent while the Stop is still on its way: it is a message of its own once the reply is over,
    /// and what waited before the Stop comes back.
    func testSendingRightAfterStop() async throws {
        try await signIn()
        let id = try await replying()
        XCTAssertTrue(chat.send("Waited"))
        try await wait("it waits") { waiting.map(\.text) == ["Waited"] && stored }
        chat.stop()
        XCTAssertTrue(chat.send("After the stop"))
        try await ask("release")
        try await wait("the one that waited is back") { taken == ["Waited"] }
        try await settled(id, once: ["First question", "After the stop"], never: ["Waited"])
        XCTAssertEqual(taken, ["Waited"])
    }

    func testStopAndSend() async throws {
        try await signIn()
        let id = try await replying()
        XCTAssertTrue(chat.send("Earlier"))
        try await wait("it waits") { waiting.map(\.text) == ["Earlier"] && stored }
        try await says("Instead it is.")
        XCTAssertTrue(chat.stopAndSend("Instead"))
        try await wait("answered") { !chat.state.composer.streaming && reply == "Instead it is." && !taken.isEmpty }
        try await ask("release")
        let all = try await settled(id, once: ["First question", "Instead"], never: ["Earlier"])
        XCTAssertEqual(all.map { $0.role.known }, [.user, .assistant, .user, .assistant], "\(all.map(words))")
        XCTAssertEqual(all.count > 1 ? all[1].status?.known : nil, .stopped)
        XCTAssertEqual(taken, ["Earlier"], "what waited comes back")
    }

    func testTwoDevicesOnOneChat() async throws {
        try await signIn()
        let second = try await secondDevice()
        let id = try await replying()
        try await wait("the second device lists the chat") { second.state.sidebar.chats.contains { $0.id == id } }
        second.open(id)
        try await wait("and shows its reply running") { second.state.composer.streaming }

        XCTAssertTrue(chat.send("From the first"))
        try await wait("the second sees it") { second.state.composer.waiting.map(\.text) == ["From the first"] }
        XCTAssertTrue(second.send("From the second"))
        try await wait("the first sees both") {
            waiting.map(\.text) == ["From the first", "From the second"] && stored
        }
        second.cancelWaiting(try line("From the first"))
        try await wait("removed on both") {
            waiting.map(\.text) == ["From the second"]
                && second.state.composer.waiting.map(\.text) == ["From the second"]
        }

        try await ask("release")
        try await settled(id, once: ["First question", "From the second"], never: ["From the first"])
        try await wait("the second shows it too") {
            second.state.composer.waiting.isEmpty && !second.state.composer.streaming
                && second.state.transcript.messages.filter { $0.role == .user }.map { text($0) }
                    == ["First question", "From the second"]
        }
        XCTAssertEqual(taken + takenElsewhere, [])
    }

    /// Stop on one device: the other, which has the chat open, does not also take the words.
    func testStopWithTwoDevicesGivesTheWordsToOne() async throws {
        try await signIn()
        let second = try await secondDevice()
        let id = try await replying()
        try await wait("listed") { second.state.sidebar.chats.contains { $0.id == id } }
        second.open(id)
        XCTAssertTrue(chat.send("Held"))
        try await wait("both see it") { second.state.composer.waiting.map(\.text) == ["Held"] && stored }
        chat.stop()
        try await wait("back") { waiting.isEmpty && second.state.composer.waiting.isEmpty && !taken.isEmpty }
        // Past the time a device waits before it takes what another left.
        try await Task.sleep(nanoseconds: 3_000_000_000)
        try await ask("release")
        try await settled(id, once: ["First question"], never: ["Held"])
        XCTAssertEqual(taken, ["Held"])
        XCTAssertEqual(takenElsewhere, [])
    }

    func testAnAddRepeatedWithTheSameIDIsOneMessage() async throws {
        try await signIn()
        let id = try await replying()
        let client = try XCTUnwrap(chat.account?.client)
        let answers = try await thread(id)
        let last = try XCTUnwrap(answers.last)
        let message = NewWaitingMessage(id: UUID().uuidString.lowercased(), waitsFor: last.id, text: "Only once",
                                        uploadIDs: [], dictated: false)
        let add: @Sendable () async throws -> WaitingMessage = {
            try await client.addWaitingMessage(message, conversation: id, timeZone: "Europe/Rome", location: nil)
        }
        async let first = add()
        async let again = add()
        let pair = try await [first, again]
        XCTAssertEqual(pair.map(\.id), [message.id, message.id])
        _ = try await add()
        let rows = try await held(id)
        XCTAssertEqual(rows.count, 1)
        try await ask("release")
        try await settled(id, once: ["First question", "Only once"])
        let late = try await add()
        XCTAssertEqual(late.state?.known, .sent)
        try await settled(id, once: ["First question", "Only once"])
    }

    private func note(_ name: String = "note.txt") async throws {
        let file = URL(fileURLWithPath: dir + "/" + name)
        try Data("A shopping note.\n".utf8).write(to: file)
        chat.attach([(file, "text/plain")])
        try await wait("uploaded") { chat.state.composer.attachments.contains { $0.name == name && $0.sent == nil } }
    }

    func testAWaitingMessageWithAFile() async throws {
        try await signIn()
        let id = try await replying()
        try await note()
        XCTAssertTrue(chat.send("Read this"))
        XCTAssertEqual(chat.state.composer.attachments.map(\.name), [])
        try await wait("it waits with its file") { waiting.map(\.files) == [1] && stored }

        // Taken back, the file is in the box again, and goes with the next one.
        chat.editWaiting(try line("Read this"))
        try await wait("in the box again", 60) {
            waiting.isEmpty && chat.state.composer.attachments.map(\.name) == ["note.txt"]
                && chat.state.composer.attachments[0].sent == nil
        }
        XCTAssertNil(chat.state.notice)
        XCTAssertTrue(chat.send("Read this again"))
        try await wait("it waits with its file") { waiting.map(\.files) == [1] && stored }

        try await ask("release")
        let all = try await settled(id, once: ["First question", "Read this again"], never: ["Read this"])
        let sent = try XCTUnwrap(all.first { words($0) == "Read this again" })
        XCTAssertEqual(sent.files.map(\.name), ["note.txt"])
        XCTAssertNil(chat.state.notice)
    }

    /// The other device has no copy of the file: it fetches it from the server.
    func testAFileOfAWaitingMessageTakenBackOnAnotherDevice() async throws {
        try await signIn()
        let second = try await secondDevice()
        let id = try await replying()
        try await wait("listed") { second.state.sidebar.chats.contains { $0.id == id } }
        second.open(id)
        try await note()
        XCTAssertTrue(chat.send("With a file"))
        try await wait("both see it") { second.state.composer.waiting.map(\.files) == [1] && stored }
        second.editWaiting(second.state.composer.waiting[0].id)
        try await wait("the file is on the second device", 60) {
            second.state.composer.attachments.map(\.name) == ["note.txt"] && second.state.composer.attachments[0].sent == nil
        }
        XCTAssertEqual(takenElsewhere, ["With a file"])
        XCTAssertNil(second.state.notice)
        XCTAssertTrue(second.send("From the second, with the file"))
        try await wait("waits again") { waiting.map(\.files) == [1] && stored }
        try await ask("release")
        let all = try await settled(id, once: ["First question", "From the second, with the file"], never: ["With a file"])
        let sent = try XCTUnwrap(all.last { $0.role.known == .user })
        XCTAssertEqual(sent.files.map(\.name), ["note.txt"])
    }

    // MARK: Lost connections and a server that starts again

    private func losses() async throws -> Int { try await ask("losses")["count"] as? Int ?? 0 }

    private func lose(_ request: String, down: Bool = false) async throws -> Int {
        let before = try await losses()
        try await ask("lose", ["request": request, "down": down])
        return before
    }

    private static let adding = "^POST \\S*/waiting-messages "
    private static let takingBack = "^DELETE \\S*/waiting-messages/"

    func testTheAnswerToAnAddIsLost() async throws {
        try await signIn()
        let id = try await replying()
        let before = try await lose(Self.adding)
        XCTAssertTrue(chat.send("Heard once"))
        try await until("the answer is thrown away") { try await self.losses() > before }
        try await wait("sorted out", 90) { waiting.map(\.text) == ["Heard once"] && stored }
        let rows = try await held(id)
        XCTAssertEqual(rows.count, 1)
        try await ask("release")
        try await settled(id, once: ["First question", "Heard once"])
        XCTAssertEqual(taken, [])
    }

    /// The server sends the message while the app can't reach it: the app, back, adds no second one.
    func testSentWhileTheAppCannotHearOfIt() async throws {
        try await signIn()
        let id = try await replying()
        let before = try await lose(Self.adding, down: true)
        XCTAssertTrue(chat.send("Sent without me"))
        try await until("the answer is thrown away") { try await self.losses() > before }
        try await ask("release")
        // Past the sweeper's and the run's chance to deliver it.
        try await Task.sleep(nanoseconds: 4_000_000_000)
        try await ask("up")
        chat.networkChanged()
        try await settled(id, once: ["First question", "Sent without me"])
        XCTAssertEqual(taken, [])
    }

    func testAMessageWrittenWhileTheServerCannotBeReached() async throws {
        try await signIn()
        let id = try await replying()
        try await ask("down")
        XCTAssertTrue(chat.send("Written offline"))
        try await wait("not confirmed") { waiting.first?.unconfirmed == true }
        try await ask("up")
        chat.networkChanged()
        try await wait("it waits", 90) { waiting.map(\.text) == ["Written offline"] && stored }
        try await ask("release")
        try await settled(id, once: ["First question", "Written offline"])
        XCTAssertEqual(taken, [])
    }

    func testTheAnswerToTakingBackIsLost() async throws {
        try await signIn()
        let id = try await replying()
        XCTAssertTrue(chat.send("Give it back"))
        try await wait("it waits") { waiting.map(\.text) == ["Give it back"] && stored }
        let before = try await lose(Self.takingBack)
        chat.editWaiting(try line("Give it back"))
        try await until("the answer is thrown away") { try await self.losses() > before }
        try await wait("in the box", 90) { waiting.isEmpty && !taken.isEmpty }
        try await ask("release")
        try await settled(id, once: ["First question"], never: ["Give it back"])
        XCTAssertEqual(taken, ["Give it back"])
    }

    /// The server is killed while a message waits for a reply that dies with it. The message must
    /// end up in one place: the thread, or the box.
    func testTheServerStartsAgainWhileAMessageWaits() async throws {
        try await signIn()
        let id = try await replying()
        XCTAssertTrue(chat.send("Survive"))
        try await wait("it waits") { waiting.map(\.text) == ["Survive"] && stored }
        try await ask("restart")
        try await ask("release")
        chat.networkChanged()
        try await until("in the thread or back in the box", 300) {
            if self.taken == ["Survive"] { return true }
            return try await self.thread(id).contains { $0.role.known == .user && self.words($0) == "Survive" }
        }
        try await Task.sleep(nanoseconds: 3_000_000_000)
        let said = try await thread(id).filter { $0.role.known == .user }.map(words)
        let rows = try await held(id)
        step("after the restart: thread \(said), box \(taken), held \(rows.map { "\($0.state?.raw ?? "")" })")
        XCTAssertEqual(said.filter { $0 == "Survive" }.count + taken.filter { $0 == "Survive" }.count, 1,
                       "thread \(said), box \(taken)")
        XCTAssertEqual(rows.count, 0)
        XCTAssertEqual(waiting, [])
    }

    func testTheServerStartsAgainBetweenTheAddAndItsAnswer() async throws {
        try await signIn()
        let id = try await replying()
        let before = try await lose(Self.adding, down: true)
        XCTAssertTrue(chat.send("Across a restart"))
        try await until("the answer is thrown away") { try await self.losses() > before }
        try await ask("restart")
        try await ask("release")
        try await ask("up")
        chat.networkChanged()
        try await until("in the thread or back in the box", 300) {
            if self.taken == ["Across a restart"] { return true }
            return try await self.thread(id).contains { $0.role.known == .user && self.words($0) == "Across a restart" }
        }
        try await Task.sleep(nanoseconds: 3_000_000_000)
        let said = try await thread(id).filter { $0.role.known == .user }.map(words)
        step("after the restart: thread \(said), box \(taken)")
        XCTAssertEqual(said.filter { $0 == "Across a restart" }.count + taken.filter { $0 == "Across a restart" }.count, 1,
                       "thread \(said), box \(taken)")
        let rows = try await held(id)
        XCTAssertEqual(rows.count, 0)
        XCTAssertEqual(waiting, [])
    }
}
#endif
