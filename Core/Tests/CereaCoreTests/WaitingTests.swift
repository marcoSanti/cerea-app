#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// The queue of a chat on the server: messages sent while a reply runs.
final class FakeWaiting: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var rows: [[String: Any]] = []
    /// Ids taken back or sent, which a repeat cannot make again.
    private var done: [String: String] = [:]
    private var posted: [String] = []
    private var withdrawn: [String] = []
    private var reads = 0
    /// Adds and withdrawals to take and then cut off before the answer.
    var loseAdd = 0
    var loseDelete = 0
    /// Adds that never arrive.
    var failAdd = 0
    var refuseAdd: (status: Int, code: String)?
    /// Answered by a proxy in front of the server: a 404 with no word of Cerea's.
    var proxyAdd = 0
    var proxyDelete = 0
    var proxyList = 0
    var failDelete = 0
    var failUpload = false
    /// Uploads that are no longer ready.
    var stale: Set<String> = []
    /// New uploads refused as too many, this often.
    var tooMany = 0
    /// Adds answered 429, naming this many seconds.
    var busyAdd = 0
    var busyDelete = 0
    /// Refusals of a withdrawal that say nothing about the message (a proxy's).
    var refuseDelete = 0
    /// A server of revision 5: the same `take` is answered the same.
    var keepsTakes = false
    private var taken: [String: [String: Any]] = [:]
    private var asked: [String] = []
    var takes: [String] { locked { asked } }
    /// An add waits here before it is answered.
    var holdAdd: DispatchSemaphore?
    var held = 0
    /// The server is sending these, or has: taking one back is refused.
    func send(_ id: String) { locked { done[id] = "sent"; rows.removeAll { $0["id"] as? String == id } } }
    /// Said by the event stream once it is signalled.
    let changed = DispatchSemaphore(value: 0)

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    var posts: [String] { locked { posted } }
    var deletes: [String] { locked { withdrawn } }
    var listed: Int { locked { reads } }
    var texts: [String] { locked { rows.map { $0["text"] as? String ?? "" } } }
    var ids: [String] { locked { rows.map { $0["id"] as! String } } }

    func set(_ change: (FakeWaiting) -> Void) { locked { change(self) } }

    func add(_ id: String, waitsFor: String, text: String, state: String = "waiting",
             uploads: [[String: Any]] = []) {
        locked {
            rows.append(["id": id, "waitsFor": waitsFor, "text": text, "state": state, "uploads": uploads, "files": [],
                         "createdAt": "2026-12-22T10:00:00.000Z"])
        }
    }

    /// Stop or a failed reply: held.
    func hold() { locked { for i in rows.indices { rows[i]["state"] = "held" } } }

    func remove() { locked { for row in rows { done[row["id"] as! String] = "sent" }; rows = [] } }

    private func json(_ value: Any) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
    }

    private func problem(_ status: Int, _ code: String) -> FakeCerea.Reply {
        .json(json(["code": code, "status": status, "detail": code, "title": code]), status: status)
    }

    private var proxied: FakeCerea.Reply { .json("<html>Not Found</html>", status: 404) }

    private var cut: FakeCerea.Reply {
        var reply = FakeCerea.Reply(status: 200, headers: ["Content-Length: 500"])
        reply.stream = { _ in }
        return reply
    }

    private var uploaded = 0
    private(set) var cancelled: [String] = []

    private func upload(_ r: FakeCerea.Request, _ path: [String]) -> FakeCerea.Reply {
        let tus = ["Tus-Resumable: 1.0.0"]
        switch r.method {
        case "POST":
            if locked({ let full = tooMany > 0; if full { tooMany -= 1 }; return full }) { return problem(409, "too_many_uploads") }
            let id = locked { uploaded += 1; return "up\(uploaded)" }
            return .init(status: 201, headers: tus + ["Location: /chat/api/v3/uploads/\(id)"])
        case "PATCH" where locked({ failUpload }): return problem(400, "invalid_request")
        case "PATCH": return .init(status: 204, headers: tus + ["Upload-Offset: \(r.data.count)"])
        case "DELETE":
            locked { cancelled.append(path[1]) }
            return .init(status: 204, headers: tus)
        default:
            let state = locked { stale.contains(path[1]) } ? "failed" : "ready"
            return .json(json(["id": path[1], "name": "note.txt", "type": "text/plain", "size": 4, "offset": 4, "state": state]))
        }
    }

    func handle(_ r: FakeCerea.Request) -> FakeCerea.Reply? {
        let path = r.route.split(separator: "/").map(String.init)
        if r.method == "GET", path == ["events"] {
            var reply = FakeCerea.Reply(headers: ["Content-Type: text/event-stream"])
            reply.stream = { [changed] out in
                out.write("event: snapshot\ndata: {\"replies\":[],\"approvals\":[],\"tasks\":[]}\n\n")
                if changed.wait(timeout: .now() + 30) == .success {
                    out.write("event: waiting_messages\ndata: {\"conversationId\":\"a\",\"messages\":[]}\n\n")
                }
                out.waitForHangUp()
            }
            return reply
        }
        if r.method == "GET", path.first == "uploads", path.last == "content" {
            return FakeCerea.Reply(headers: ["Content-Type: text/plain"], body: Data("away".utf8))
        }
        if path.first == "uploads" { return upload(r, path) }
        guard path.count >= 3, path[0] == "conversations", path[2] == "waiting-messages" else { return nil }
        if r.method == "POST", let gate = locked({ holdAdd }) { locked { held += 1 }; gate.wait(); gate.signal() }
        lock.lock(); defer { lock.unlock() }
        switch r.method {
        case "GET":
            reads += 1
            if proxyList > 0 { proxyList -= 1; return proxied }
            return .json(json(["items": rows]))
        case "POST":
            posted.append(r.body)
            if busyAdd > 0 {
                busyAdd -= 1
                var reply = problem(429, "rate_limited")
                reply.headers.append("Retry-After: 120")
                return reply
            }
            if proxyAdd > 0 { proxyAdd -= 1; return proxied }
            if failAdd > 0 { failAdd -= 1; return problem(502, "internal") }
            if let refuseAdd { self.refuseAdd = nil; return problem(refuseAdd.status, refuseAdd.code) }
            let body = (try? JSONSerialization.jsonObject(with: Data(r.body.utf8))) as? [String: Any] ?? [:]
            let id = body["messageId"] as! String
            if done[id] == "withdrawn" { return problem(410, "gone") }
            var row = rows.first { $0["id"] as? String == id }
            if row == nil {
                let uploads = (body["uploads"] as? [String] ?? []).map { ["id": $0, "name": "note.txt", "type": "text/plain", "size": 4] as [String: Any] }
                row = ["id": id, "waitsFor": body["waitsFor"]!, "text": body["text"] ?? "", "state": done[id] ?? "waiting",
                       "uploads": uploads, "files": [], "createdAt": "2026-12-22T10:00:00.000Z"]
                if done[id] == nil { rows.append(row!) }
            }
            if loseAdd > 0 { loseAdd -= 1; return cut }
            return .json(json(row!), status: 201)
        case "DELETE":
            let id = path[3]
            withdrawn.append(id)
            let take = r.query["take"]
            if let take { asked.append(take) }
            if busyDelete > 0 {
                busyDelete -= 1
                var reply = problem(429, "rate_limited")
                reply.headers.append("Retry-After: 120")
                return reply
            }
            if refuseDelete > 0 { refuseDelete -= 1; return problem(403, "forbidden") }
            if keepsTakes, let take, let row = self.taken[take] { return .json(json(row)) }
            if proxyDelete > 0 { proxyDelete -= 1; return proxied }
            if failDelete > 0 { failDelete -= 1; return problem(502, "internal") }
            if done[id] == "sent" { return problem(409, "conflict") }
            guard let i = rows.firstIndex(where: { $0["id"] as? String == id }) else { return problem(404, "not_found") }
            let row = rows.remove(at: i)
            done[id] = "withdrawn"
            if let take { self.taken[take] = row }
            if loseDelete > 0 { loseDelete -= 1; return cut }
            return .json(json(row))
        default: return nil
        }
    }
}

@MainActor
final class WaitingTests: EngineTestCase {
    private var queue = FakeWaiting()
    private var taken: [UnsentText] = []

    override func setUp() async throws {
        try await super.setUp()
        queue = FakeWaiting()
        taken = []
        // A pause between tries is waited out by the test, not passed at once.
        pacing = TestPacing(holds: { $0 > 40 || ($0 > 0.3 && $0 != 2) })
        serve(revision: 4)
        configure = { [unowned self] env in env.takenBack = { [unowned self] in self.taken.append($0) } }
        engine.suspend()
        make()
    }

    private func serve(revision: Int) {
        fake.set { [chats, queue] in
            $0.revision = revision
            $0.routes = { queue.handle($0) ?? chats.handle($0) }
        }
    }

    override func tearDown() async throws {
        queue.changed.signal()
        try await super.tearDown()
    }

    /// Chat "a" with a reply being written.
    private func replying() async -> String {
        await signIn()
        engine.open("a")
        await until { $0.transcript.messages.count == 2 }
        chats.holdReplies = true
        XCTAssertTrue(engine.send("go"))
        await until { Self.texts($0).last == "Hello " }
        return engine.state.transcript.messages.last!.id
    }

    private func wait(_ check: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<1000 {
            if check() { return }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("did not happen", file: file, line: line)
    }

    private func body(_ i: Int) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(queue.posts[i].utf8)) as? [String: Any])
    }

    func testAnOlderServerTakesNothingWhileItReplies() async throws {
        serve(revision: 3)
        _ = await replying()
        XCTAssertFalse(engine.state.composer.canQueue)
        XCTAssertFalse(engine.send("wait for me"))
        XCTAssertFalse(engine.stopAndSend("now"))
        XCTAssertEqual(queue.posts, [])
        XCTAssertEqual(queue.listed, 0)
        XCTAssertEqual(chats.posts.count, 1)
    }

    func testAMessageSentDuringAReplyWaitsOnTheServer() async throws {
        let reply = await replying()
        XCTAssertTrue(engine.state.composer.canQueue)
        XCTAssertTrue(engine.send("and pears?"))
        XCTAssertEqual(engine.state.composer.waiting.map(\.text), ["and pears?"])
        await until { $0.composer.waiting.first?.busy == false }
        XCTAssertEqual(try body(0)["waitsFor"] as? String, reply)
        XCTAssertEqual(try body(0).keys.sorted(), ["messageId", "text", "timezone", "waitsFor"])
        XCTAssertEqual(chats.posts.count, 1, "never also sent as a message")
        XCTAssertTrue(engine.send("and plums?"))
        await until { $0.composer.waiting.count == 2 && $0.composer.waiting.allSatisfy { !$0.busy } }
        XCTAssertEqual(queue.texts, ["and pears?", "and plums?"])
    }

    /// The server sends it: the line gives way to the message in the thread.
    func testOnceSentTheLineIsTheMessageInTheThread() async throws {
        let reply = await replying()
        engine.send("and pears?")
        await until { $0.composer.waiting.first?.busy == false }
        chats.put(.init(id: "w-u", parent: reply, role: "user", text: "and pears?", status: nil), in: "a")
        chats.put(.init(id: "w-a", parent: "w-u", role: "assistant", text: "Pears too.", status: "done"), in: "a")
        queue.remove()
        chats.release(reply)
        await until { $0.composer.waiting.isEmpty && Self.texts($0).last == "Pears too." }
        XCTAssertEqual(Self.texts(engine.state).filter { $0 == "and pears?" }.count, 1)
        XCTAssertEqual(taken, [])
    }

    func testALostAnswerIsAskedAgainAndTheMessageIsThereOnce() async throws {
        _ = await replying()
        queue.set { $0.loseAdd = 1 }
        engine.send("once")
        await until { $0.composer.waiting.first?.unconfirmed == true }
        await pacing.waitForSleeper { $0 <= 40 }
        pacing.advance(30)
        await until { $0.composer.waiting.first?.unconfirmed == false && $0.composer.waiting.first?.busy == false }
        XCTAssertEqual(queue.posts.count, 2)
        XCTAssertEqual(queue.posts[0], queue.posts[1])
        XCTAssertEqual(queue.texts, ["once"])
        XCTAssertEqual(taken, [])
    }

    func testEditingOneThatNeverArrivedGivesItsWordsBackOnce() async throws {
        _ = await replying()
        queue.set { $0.failAdd = 1 }
        engine.send("never arrived")
        await until { $0.composer.waiting.first?.unconfirmed == true && $0.composer.waiting.first?.busy == false }
        XCTAssertEqual(engine.unsentTexts().map(\.text), ["never arrived"], "kept if the app quits now")
        engine.editWaiting(engine.state.composer.waiting[0].id)
        await until { $0.composer.waiting.isEmpty }
        XCTAssertEqual(taken, [UnsentText(chatID: "a", text: "never arrived")])
        XCTAssertEqual(queue.posts.count, 1)
        XCTAssertEqual(engine.unsentTexts(), [])
    }

    func testARefusedOneComesBackToTheBoxWithItsFile() async throws {
        _ = await replying()
        queue.set { $0.refuseAdd = (409, "limit_reached") }
        let file = URL(fileURLWithPath: dir + "/note.txt")
        try Data("note".utf8).write(to: file)
        engine.attach([(file, "text/plain")])
        await until { $0.composer.attachments.first?.sent == nil && !$0.composer.attachments.isEmpty }
        XCTAssertTrue(engine.send("too many"))
        XCTAssertEqual(engine.state.composer.attachments, [])
        await until { $0.composer.waiting.isEmpty }
        XCTAssertEqual(taken.map(\.text), ["too many"])
        XCTAssertEqual(engine.state.composer.attachments.map(\.name), ["note.txt"])
        XCTAssertEqual(engine.state.notice?.what, .waiting)
        XCTAssertEqual(engine.state.notice?.problem, .limitReached)
    }

    func testEditAndCancel() async throws {
        _ = await replying()
        let file = URL(fileURLWithPath: dir + "/note.txt")
        try Data("note".utf8).write(to: file)
        engine.attach([(file, "text/plain")])
        await until { $0.composer.attachments.first?.sent == nil && !$0.composer.attachments.isEmpty }
        engine.send("first")
        engine.send("second")
        await until { $0.composer.waiting.count == 2 && $0.composer.waiting.allSatisfy { !$0.busy } }
        XCTAssertEqual(engine.state.composer.waiting[0].files, 1)
        engine.editWaiting(engine.state.composer.waiting[0].id)
        await until { $0.composer.waiting.map(\.text) == ["second"] && $0.composer.attachments.first?.sent == nil && !$0.composer.attachments.isEmpty }
        XCTAssertEqual(taken.map(\.text), ["first"])
        XCTAssertEqual(engine.state.composer.attachments.map(\.name), ["note.txt"])
        XCTAssertEqual(engine.account?.openChat?.attachments.first?.uploadID, "up1", "still ready there: used again")
        XCTAssertEqual(queue.cancelled, [])
        engine.cancelWaiting(engine.state.composer.waiting[0].id)
        await until { $0.composer.waiting.isEmpty }
        XCTAssertEqual(taken.map(\.text), ["first"], "cancelled words are dropped")
        XCTAssertEqual(queue.texts, [])
    }

    func testAFileOfAMessageFromAnotherDeviceIsFetched() async throws {
        let reply = await replying()
        queue.add("other", waitsFor: reply, text: "from the phone",
                  uploads: [["id": "up9", "name": "photo.txt", "type": "text/plain", "size": 4]])
        engine.setActive(true)
        await until { $0.composer.waiting.map(\.text) == ["from the phone"] }
        engine.editWaiting("other")
        await until { $0.composer.attachments.map(\.name) == ["photo.txt"] && $0.composer.attachments[0].sent == nil }
        XCTAssertEqual(taken.map(\.text), ["from the phone"])
    }

    /// The server took it back and the answer was lost: asked again it has nothing, and the words
    /// still come back, once.
    func testALostAnswerToTakingBackKeepsTheWords() async throws {
        _ = await replying()
        engine.send("keep me")
        await until { $0.composer.waiting.first?.busy == false }
        queue.set { $0.loseDelete = 1 }
        engine.editWaiting(queue.ids[0])
        await pacing.waitForSleeper { $0 <= 40 }
        XCTAssertEqual(engine.unsentTexts().map(\.text), ["keep me"])
        pacing.advance(30)
        await until { $0.composer.waiting.isEmpty }
        await wait { !taken.isEmpty }
        XCTAssertEqual(taken.map(\.text), ["keep me"])
        XCTAssertEqual(queue.deletes.count, 2)
    }

    func testStopBringsWhatWaitedBackToTheBox() async throws {
        _ = await replying()
        engine.send("one")
        engine.send("two")
        await until { $0.composer.waiting.count == 2 && $0.composer.waiting.allSatisfy { !$0.busy } }
        queue.hold()
        engine.stop()
        await until { !$0.composer.streaming && $0.composer.waiting.isEmpty }
        await wait { taken.count == 2 }
        XCTAssertEqual(taken.map(\.text), ["one", "two"])
        XCTAssertEqual(queue.texts, [])
    }

    func testStopTakesBackOneTheServerNeverGot() async throws {
        _ = await replying()
        queue.set { $0.failAdd = 1 }
        engine.send("lost on the way")
        await until { $0.composer.waiting.first?.unconfirmed == true && $0.composer.waiting.first?.busy == false }
        engine.stop()
        await wait { !taken.isEmpty }
        XCTAssertEqual(taken.map(\.text), ["lost on the way"])
        XCTAssertEqual(queue.posts.count, 1, "not sent after Stop")
        XCTAssertEqual(engine.state.composer.waiting, [])
    }

    /// Held on the server, with nobody who pressed Stop: a device with the chat open takes it.
    func testHeldMessagesAreTakenByADeviceThatHasTheChatOpen() async throws {
        await signIn()
        queue.add("h", waitsFor: "a-a0", text: "left behind", state: "held")
        engine.open("a")
        await wait { !taken.isEmpty }
        XCTAssertEqual(taken.map(\.text), ["left behind"])
        XCTAssertEqual(queue.deletes, ["h"])
    }

    func testHeldMessagesStayWhileTheUserIsElsewhere() async throws {
        await signIn()
        engine.open("a")
        await until { $0.transcript.messages.count == 2 }
        engine.setActive(false)
        queue.add("h", waitsFor: "a-a0", text: "for later", state: "held")
        queue.changed.signal()
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(queue.deletes, [])
        engine.setActive(true)
        await wait { !taken.isEmpty }
        XCTAssertEqual(taken.map(\.text), ["for later"])
    }

    func testTheFeedSaysAnotherDeviceAddedOne() async throws {
        let reply = await replying()
        queue.add("other", waitsFor: reply, text: "added elsewhere")
        queue.changed.signal()
        await until { $0.composer.waiting.map(\.text) == ["added elsewhere"] }
        // And took it back again.
        queue.remove()
        engine.setActive(true)
        await until { $0.composer.waiting.isEmpty }
        XCTAssertEqual(taken, [])
    }

    func testStopAndSend() async throws {
        let reply = await replying()
        XCTAssertTrue(engine.stopAndSend("instead"))
        XCTAssertEqual(engine.state.composer.waiting.map(\.text), ["instead"])
        chats.holdReplies = false
        await until { !$0.composer.streaming && $0.composer.waiting.isEmpty && Self.texts($0).contains("instead") }
        XCTAssertTrue(chats.stops.contains { $0.hasPrefix(reply) })
        XCTAssertEqual(chats.posts.count, 2)
        XCTAssertEqual(queue.posts, [])
        XCTAssertEqual(taken, [])
    }

    /// The server takes the stop before the reply has ended, and would refuse a send under it.
    func testStopAndSendWaitsForTheReplyToEnd() async throws {
        _ = await replying()
        chats.stopsAfterReads = 3
        chats.holdReplies = false
        XCTAssertTrue(engine.stopAndSend("instead"))
        await wait { chats.posts.count == 2 }
        XCTAssertTrue(pacing.slept.contains(0.25), "asked again until the reply was over")
        await until { $0.composer.waiting.isEmpty && Self.texts($0).contains("instead") }
        XCTAssertNil(engine.state.transcript.messages.last { $0.role == .user }?.blocks.first {
            if case .notSent = $0 { true } else { false }
        })
        XCTAssertEqual(taken, [])
    }

    /// The server gives back what waited only once, so the request for it must not be one that the
    /// system makes again by itself: it has a connection of its own.
    func testTakingBackUsesAConnectionOfItsOwn() async throws {
        fake.set { $0.keepAlive = true }
        _ = await replying()
        engine.send("keep")
        await until { $0.composer.waiting.first?.busy == false }
        engine.editWaiting(queue.ids[0])
        await until { $0.composer.waiting.isEmpty }
        let log = fake.requests
        let delete = try XCTUnwrap(log.firstIndex { $0.method == "DELETE" })
        XCTAssertFalse(log[..<delete].contains { $0.connection == log[delete].connection })
    }

    /// The reply's own send has no answer yet: the message is queued once it has.
    func testAMessageBehindASendThatIsNotTakenYet() async throws {
        await signIn()
        engine.open("a")
        await until { $0.transcript.messages.count == 2 }
        chats.holdReplies = true
        let arrived = expectation(description: "post")
        let gate = chats.hold("post") { arrived.fulfill() }
        engine.send("go")
        await fulfillment(of: [arrived], timeout: 10)
        engine.send("then this")
        XCTAssertEqual(queue.posts, [])
        XCTAssertEqual(engine.state.composer.waiting.map(\.text), ["then this"])
        gate.signal()
        await wait { !queue.posts.isEmpty }
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(chats.posts[0].utf8)) as? [String: Any])
        XCTAssertEqual(try body(0)["waitsFor"] as? String, sent["replyId"] as? String)
    }

    func testAChatDeletedElsewhereLeavesTheWords() async throws {
        _ = await replying()
        queue.set { $0.failAdd = 1 }
        engine.send("do not lose me")
        await until { $0.composer.waiting.first?.unconfirmed == true }
        engine.account?.abandonWaiting(engine.account!.openChat!)
        XCTAssertEqual(taken, [UnsentText(chatID: nil, text: "do not lose me")])
    }

    // MARK: Nothing lost, nothing twice

    private var saved: [[UnsentText]] = []

    private func keeping() {
        configure = { [unowned self] env in
            env.takenBack = { [unowned self] in self.taken.append($0) }
            env.keepUnsent = { [unowned self] in self.saved.append($0) }
        }
        engine.suspend()
        make()
    }

    /// Waits out every pause between tries until `check` holds.
    private func advance(until check: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<1000 {
            if check() { return }
            pacing.advance(40)
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("did not happen", file: file, line: line)
    }

    private var state: LiveState { engine.state }

    private func attach(_ name: String = "note.txt") async throws -> URL {
        let file = URL(fileURLWithPath: dir + "/" + name)
        try Data("note".utf8).write(to: file)
        engine.attach([(file, "text/plain")])
        await until { $0.composer.attachments.first?.sent == nil && !$0.composer.attachments.isEmpty }
        return file
    }

    private func queued(_ text: String) async {
        engine.send(text)
        await until { $0.composer.waiting.last?.text == text && $0.composer.waiting.allSatisfy { !$0.busy } }
    }

    func testEditPressedAgainAfterLostAnswersKeepsTheWords() async throws {
        _ = await replying()
        await queued("keep me")
        let id = queue.ids[0]
        // Taken, the answer lost, and no word from the server after.
        queue.set { $0.loseDelete = 1; $0.failDelete = 0 }
        engine.editWaiting(id)
        await pacing.waitForSleeper { $0 <= 40 }
        // It fails for as long as nobody has looked: the app asks again by itself.
        queue.set { $0.failDelete = 10_000 }
        // The server lists it no longer, and it stays on screen.
        let listed = queue.listed
        engine.setActive(false)
        engine.setActive(true)
        await advance(until: { queue.listed > listed + 1 })
        XCTAssertEqual(state.composer.waiting.map(\.text), ["keep me"])
        await advance(until: { state.notice?.problem == .offline && state.composer.waiting.first?.busy == false })
        XCTAssertEqual(taken, [])
        queue.set { $0.failDelete = 0 }
        engine.editWaiting(id)
        await wait { !taken.isEmpty }
        XCTAssertEqual(taken.map(\.text), ["keep me"])
    }

    func testAProxys404ToAnAddIsNotARefusal() async throws {
        _ = await replying()
        queue.set { $0.proxyAdd = 1 }
        engine.send("once")
        await until { $0.composer.waiting.first?.unconfirmed == true }
        await advance(until: { state.composer.waiting.first?.unconfirmed == false })
        XCTAssertEqual(queue.texts, ["once"])
        XCTAssertEqual(taken, [])
    }

    func testAProxys404ToTakingBackIsAskedAgain() async throws {
        _ = await replying()
        await queued("mine")
        queue.set { $0.proxyDelete = 1 }
        engine.editWaiting(queue.ids[0])
        await advance(until: { !taken.isEmpty })
        XCTAssertEqual(taken.map(\.text), ["mine"])
        XCTAssertEqual(queue.deletes.count, 2)
    }

    /// The server may have it: a proxy's 404 must not be read as "it never arrived".
    func testAProxys404ForOneOnItsWayKeepsAsking() async throws {
        _ = await replying()
        queue.set { $0.loseAdd = 1 }
        engine.send("there")
        await until { $0.composer.waiting.first?.unconfirmed == true && $0.composer.waiting.first?.busy == false }
        queue.set { $0.proxyDelete = 1 }
        engine.cancelWaiting(engine.state.composer.waiting[0].id)
        await advance(until: { queue.texts.isEmpty })
        XCTAssertEqual(queue.posts.count, 1)
    }

    func testAProxys404DoesNotDropTheChat() async throws {
        await signIn()
        engine.open("a")
        await until { $0.transcript.messages.count == 2 }
        fake.set { [chats, queue] in
            $0.routes = { r in
                if r.route == "conversations/a" { return .json("<html></html>", status: 404) }
                return queue.handle(r) ?? chats.handle(r)
            }
        }
        let chat = engine.account!.openChat!
        _ = await engine.account!.read(chat)
        XCTAssertTrue(engine.account!.openChat === chat)
    }

    func testWordsOfAChatBeingMadeStayInItsBox() async throws {
        await signIn()
        chats.holdReplies = true
        let arrived = expectation(description: "create")
        let gate = chats.hold("create") { arrived.fulfill() }
        engine.send("a new chat")
        await fulfillment(of: [arrived], timeout: 10)
        let new = try XCTUnwrap(engine.account?.openID)
        XCTAssertTrue(engine.send("and this"))
        chats.refuse = (400, "invalid_request")
        gate.signal()
        await wait { !taken.isEmpty }
        XCTAssertEqual(taken.map(\.text), ["and this"])
        XCTAssertNotNil(taken[0].chatID, "not the New Chat box")
        XCTAssertTrue(taken[0].chatID == new || taken[0].chatID?.hasPrefix("new") == true)
    }

    func testASendRightAfterStopGoesOnceTheReplyIsOver() async throws {
        _ = await replying()
        chats.stopsAfterReads = 3
        chats.holdReplies = false
        engine.stop()
        await wait { !chats.stops.isEmpty }
        XCTAssertTrue(engine.send("next"))
        await wait { chats.posts.count == 2 }
        await until { $0.composer.waiting.isEmpty && Self.texts($0).contains("next") }
        XCTAssertEqual(queue.posts, [], "not into the queue that Stop holds")
        XCTAssertEqual(taken, [])
    }

    func testAChatDeletedElsewhereLeavesHeldWordsAndFiles() async throws {
        _ = await replying()
        let file = try await attach()
        await queued("accepted")
        queue.add("h", waitsFor: "x", text: "held elsewhere", state: "held")
        engine.account?.openChat?.waiting.append(try XCTUnwrap(decodeJSON(WaitingMessage.self, from: Data(
            #"{"id":"h","waitsFor":"x","text":"held elsewhere","state":"held"}"#.utf8))))
        // Deleted on another device.
        try await engine.account?.client.delete(conversation: "a")
        queue.set { $0.refuseAdd = (404, "not_found") }
        engine.send("never taken")
        await wait { !taken.isEmpty }
        XCTAssertEqual(taken.map(\.chatID), [nil])
        XCTAssertEqual(taken[0].text, "accepted\n\nheld elsewhere\n\nnever taken")
        XCTAssertEqual(engine.account?.draftAttachments.map(\.name), ["note.txt"])
        XCTAssertEqual(engine.account?.draftAttachments.first?.file, file)
    }

    func testTheOldUploadIsKeptUntilTheNewOneIsThere() async throws {
        _ = await replying()
        _ = try await attach()
        await queued("with a file")
        queue.set { $0.failUpload = true; $0.stale = ["up1"] }
        engine.editWaiting(queue.ids[0])
        await until { $0.composer.attachments.first?.failed != nil }
        await wait { queue.cancelled == ["up2"] }
        XCTAssertEqual(queue.cancelled, ["up2"], "the half-made one is freed, the old one kept")
    }

    func testAFileWhoseUploadIsStillReadyIsNotSentAgain() async throws {
        _ = await replying()
        let file = try await attach()
        await queued("with a file")
        try FileManager.default.removeItem(at: file)
        engine.editWaiting(queue.ids[0])
        await until { $0.composer.attachments.first?.sent == nil && $0.composer.attachments.first?.failed == nil
            && !$0.composer.attachments.isEmpty }
        XCTAssertEqual(engine.account?.openChat?.attachments.first?.uploadID, "up1")
        XCTAssertFalse(fake.requests.contains { $0.route.hasSuffix("/content") })
        XCTAssertEqual(queue.cancelled, [])
    }

    func testARefusedMessagesFileIsUploadedAnewOnlyWhenItsUploadIsGone() async throws {
        _ = await replying()
        _ = try await attach()
        queue.set { $0.refuseAdd = (409, "limit_reached"); $0.stale = ["up1"] }
        engine.send("too many")
        await until { $0.composer.waiting.isEmpty && $0.composer.attachments.first?.sent == nil && !$0.composer.attachments.isEmpty }
        await wait { queue.cancelled.contains("up1") }
        XCTAssertEqual(engine.account?.openChat?.attachments.first?.uploadID, "up2")
    }

    func testTooManyUploadsLetTheOldOneGo() async throws {
        _ = await replying()
        _ = try await attach()
        queue.set { $0.refuseAdd = (409, "limit_reached"); $0.stale = ["up1"]; $0.tooMany = 1 }
        engine.send("too many")
        await until { $0.composer.waiting.isEmpty && $0.composer.attachments.first?.sent == nil
            && $0.composer.attachments.first?.failed == nil && !$0.composer.attachments.isEmpty }
        XCTAssertEqual(queue.cancelled, ["up1"])
    }

    func testWithoutTheFeedOnlyTheListIsRead() async throws {
        _ = await replying()
        engine.account?.stopStreams()
        await queued("waits")
        await pacing.waitForSleeper { $0 == 1.5 }
        await until { _ in true }
        let lists = queue.listed, reads = fake.requests.filter { $0.route.hasSuffix("/messages") }.count
        pacing.advance(1.5)
        await wait { queue.listed > lists }
        await pacing.waitForSleeper { $0 == 1.5 }
        XCTAssertEqual(fake.requests.filter { $0.route.hasSuffix("/messages") }.count, reads)
        queue.remove()
        pacing.advance(1.5)
        await until { $0.composer.waiting.isEmpty }
        XCTAssertGreaterThan(fake.requests.filter { $0.route.hasSuffix("/messages") }.count, reads)
    }

    func testStopWhileAnAddIsOnItsWayTakesItBackAtOnce() async throws {
        _ = await replying()
        let gate = DispatchSemaphore(value: 0)
        queue.set { $0.holdAdd = gate }
        engine.send("on its way")
        await wait { queue.held > 0 }
        engine.stop()
        queue.set { $0.holdAdd = nil }
        gate.signal()
        await wait { !taken.isEmpty }
        XCTAssertEqual(taken.map(\.text), ["on its way"])
        XCTAssertEqual(queue.texts, [])
    }

    func testALostTakeBackIsAskedAgainOnceTheServerAnswers() async throws {
        _ = await replying()
        await queued("sent in the meantime")
        let id = queue.ids[0]
        queue.set { $0.failDelete = 4 }
        engine.editWaiting(id)
        await advance(until: { state.notice?.problem == .offline })
        queue.send(id)
        engine.setActive(true)
        await wait { queue.deletes.count == 5 }
        await until { $0.composer.waiting.isEmpty }
        XCTAssertEqual(taken, [], "the server is sending it")
    }

    func testAChatDeletedFromAListTakesWhatWaitedWithIt() async throws {
        await signIn()
        _ = await engine.act(.delete, on: ["a"])
        XCTAssertEqual(engine.account?.deletingHere, ["a"])
    }

    func testStopAndSendSaysWhenTheChatWasLeft() async throws {
        _ = await replying()
        chats.stopsAfterReads = 2
        chats.holdReplies = false
        XCTAssertTrue(engine.stopAndSend("instead"))
        engine.open("b")
        await wait { !taken.isEmpty }
        XCTAssertEqual(taken, [UnsentText(chatID: "a", text: "instead")])
        XCTAssertEqual(engine.state.notice?.problem, .keptInBox)
    }

    func testWhatCameBackGoesAfterWhatCameBackBefore() async throws {
        _ = await replying()
        await queued("one")
        await queued("two")
        queue.hold()
        engine.stop()
        await wait { taken.count == 2 }
        XCTAssertEqual(taken.map(\.after), [nil, "one"])
    }

    func testAReplyThatAsksIsSaidOnTheLine() async throws {
        _ = await replying()
        await queued("later")
        XCTAssertFalse(engine.state.composer.waiting[0].paused)
        engine.account?.approvals = [try XCTUnwrap(decodeJSON(Approval.self, from: Data(
            #"{"id":"p","conversationId":"a","messageId":"m","kind":"tool","title":"Run","notes":[],"facts":[],"risks":[],"pictures":[],"actions":[],"fields":[],"createdAt":"2026-12-22T10:00:00.000Z"}"#.utf8)))]
        XCTAssertTrue(engine.state.composer.waiting[0].paused)
    }

    func testAnUnconfirmedMessageIsSavedAtOnce() async throws {
        keeping()
        _ = await replying()
        queue.set { $0.failAdd = 1 }
        engine.send("save me")
        await wait { saved.last == [UnsentText(chatID: "a", text: "save me")] }
        await advance(until: { saved.last == [] })
    }

    // MARK: What an earlier run left

    private var left: [UnsentText] = []

    private func leaving(_ items: [UnsentText]) {
        left = items
        configure = { [unowned self] env in
            env.takenBack = { [unowned self] in self.taken.append($0) }
            env.keepUnsent = { [unowned self] in self.saved.append($0) }
            env.savedUnsent = { [unowned self] _ in self.left }
        }
        engine.suspend()
        make()
    }

    private func earlier(_ text: String, _ id: String, chat: String? = "a") -> UnsentText {
        UnsentText(chatID: chat, text: text, messageID: id)
    }

    func testAtLaunchOneTheServerStillHasIsTakenBackFirst() async throws {
        queue.add("m1", waitsFor: "a-a0", text: "still waiting")
        leaving([earlier("still waiting", "m1")])
        await signIn()
        await wait { !taken.isEmpty }
        XCTAssertEqual(queue.deletes, ["m1"])
        XCTAssertEqual(taken.map(\.text), ["still waiting"])
        await wait { saved.last == [] }
    }

    func testAtLaunchOneThatNeverArrivedGoesBackAndOneBeingSentIsDropped() async throws {
        queue.send("m2")
        leaving([earlier("never arrived", "m1"), earlier("sent", "m2"), earlier("its chat is gone", "m3", chat: "nope")])
        await signIn()
        await wait { saved.last == [] }
        XCTAssertEqual(taken, [UnsentText(chatID: "a", text: "never arrived"),
                               UnsentText(chatID: nil, text: "its chat is gone")])
        XCTAssertEqual(queue.deletes, ["m1", "m2", "m3"])
    }

    func testAtLaunchTheWordsStayKeptUntilTheServerSays() async throws {
        queue.set { $0.failDelete = 1 }
        leaving([earlier("unknown", "m1")])
        await signIn()
        await wait { !queue.deletes.isEmpty }
        XCTAssertEqual(taken, [])
        XCTAssertEqual(engine.unsentTexts().map(\.messageID), ["m1"])
        await advance(until: { !taken.isEmpty })
        XCTAssertEqual(taken.map(\.text), ["unknown"])
    }

    func testARevision5ServerIsAskedForTheSameWithdrawalEveryTime() async throws {
        serve(revision: 5)
        queue.set { $0.keepsTakes = true }
        _ = await replying()
        await queued("mine")
        queue.set { $0.loseDelete = 1 }
        engine.editWaiting(queue.ids[0])
        await advance(until: { !taken.isEmpty })
        XCTAssertEqual(queue.takes.count, 2)
        XCTAssertEqual(queue.takes[0], queue.takes[1])
        XCTAssertNotNil(UUID(uuidString: queue.takes[0]))
        XCTAssertEqual(taken.map(\.text), ["mine"])
    }

    func testAnOlderServerGetsNoTake() async throws {
        _ = await replying()
        await queued("mine")
        engine.editWaiting(queue.ids[0])
        await wait { !taken.isEmpty }
        XCTAssertEqual(queue.takes, [])
    }

    // MARK: Refusals, waits and order

    /// A proxy's 403: the entry stays, and nothing is asked again without a pause.
    func testARefusedWithdrawalOfAHeldMessageDoesNotLoop() async throws {
        await signIn()
        queue.set { $0.refuseDelete = 100 }
        queue.add("h", waitsFor: "a-a0", text: "held", state: "held")
        engine.open("a")
        await wait { !queue.deletes.isEmpty }
        try await Task.sleep(nanoseconds: 200_000_000)
        engine.account?.refresh(engine.account!.openChat!)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(queue.deletes, ["h"])
        XCTAssertLessThan(queue.listed, 5)
        let notice = state.notice?.id
        XCTAssertNotNil(notice)
        queue.set { $0.refuseDelete = 1 }
        await advance(until: { !taken.isEmpty })
        XCTAssertEqual(taken.map(\.text), ["held"])
        XCTAssertEqual(state.notice?.id, notice, "said once")
    }

    func testARefusedTakeBackOfAnUnconfirmedOneLeavesItUsableAndTheQueueGoesOn() async throws {
        _ = await replying()
        queue.set { $0.failAdd = 1 }
        engine.send("first")
        engine.send("second")
        await until { $0.composer.waiting.first?.unconfirmed == true && $0.composer.waiting.first?.busy == false }
        queue.set { $0.refuseDelete = 1 }
        engine.editWaiting(state.composer.waiting[0].id)
        await advance(until: { queue.texts == ["first", "second"] })
        await until { $0.composer.waiting.allSatisfy { !$0.busy && !$0.unconfirmed } }
        XCTAssertEqual(taken, [])
    }

    func testTheServersWaitIsKeptAndAnAnswerElsewhereDoesNotCutIt() async throws {
        _ = await replying()
        queue.set { $0.busyAdd = 1 }
        engine.send("later")
        await pacing.waitForSleeper { $0 == 120 }
        engine.account?.load()
        engine.setNetwork(up: false)
        engine.setNetwork(up: true)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(queue.posts.count, 1)
        await advance(until: { queue.posts.count == 2 })
    }

    /// A long wait for one does not hold the next one in line.
    func testALongWaitForOneWithdrawalDoesNotHoldTheNext() async throws {
        _ = await replying()
        await queued("first")
        await queued("second")
        let ids = queue.ids
        queue.set { $0.busyDelete = 1 }
        engine.editWaiting(ids[0])
        engine.editWaiting(ids[1])
        await wait { !taken.isEmpty }
        XCTAssertEqual(taken.map(\.text), ["second"])
        await advance(until: { taken.count == 2 })
        XCTAssertEqual(taken.map(\.text), ["second", "first"])
    }

    func testALoadThatSucceedsDoesNotCutThePauseShort() async throws {
        _ = await replying()
        queue.set { $0.failAdd = 100 }
        engine.send("later")
        await pacing.waitForSleeper { $0 <= 40 }
        for _ in 0..<3 {
            engine.account?.retryWaiting()
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(queue.posts.count, 1)
    }

    func testWordsComeBackInTheOrderWrittenWhateverOrderTheyAreTakenIn() async throws {
        _ = await replying()
        await queued("first")
        await queued("second")
        let ids = queue.ids
        engine.editWaiting(ids[1])
        engine.editWaiting(ids[0])
        await wait { taken.count == 2 }
        XCTAssertEqual(queue.deletes, [ids[1], ids[0]], "one at a time, as asked")
        var drafts = Drafts()
        for item in taken { drafts.putBack(item.text, to: item.chatID, after: item.after) }
        XCTAssertEqual(drafts["a"], "first\n\nsecond")
    }

    // MARK: The app ending

    func testAMessageOnItsFirstWayIsKeptWithItsId() async throws {
        keeping()
        _ = await replying()
        let gate = DispatchSemaphore(value: 0)
        queue.set { $0.holdAdd = gate }
        engine.send("on its way")
        engine.send("behind it")
        await wait { queue.held > 0 }
        let kept = try XCTUnwrap(saved.last)
        XCTAssertEqual(kept.map(\.text), ["on its way", "behind it"])
        XCTAssertNotNil(kept[0].messageID)
        XCTAssertNil(kept[1].messageID, "never asked of the server")
        queue.set { $0.holdAdd = nil }
        gate.signal()
        await wait { saved.last == [] }
    }

    func testWhatStopAndSendHoldsIsKept() async throws {
        keeping()
        _ = await replying()
        chats.stopsAfterReads = 3
        XCTAssertTrue(engine.stopAndSend("instead"))
        XCTAssertEqual(saved.last, [UnsentText(chatID: "a", text: "instead")])
    }

    func testAnAccountThatIsReplacedGivesBackItsWordsAndKeepsThoseTheServerMayHold() async throws {
        var returned: [UnsentText] = []
        configure = { [unowned self] env in
            env.takenBack = { [unowned self] in self.taken.append($0) }
            env.keepUnsent = { [unowned self] in self.saved.append($0) }
            env.returnUnsent = { returned += $0 }
        }
        engine.suspend()
        make()
        _ = await replying()
        queue.set { $0.failAdd = 100 }
        engine.send("maybe there")
        engine.send("only here")
        await until { $0.composer.waiting.first?.unconfirmed == true }
        engine.signInEnded()
        XCTAssertEqual(returned.map(\.text), ["only here"])
        XCTAssertEqual(saved.last?.map(\.text), ["maybe there"])
    }

    func testSigningInAgainOverAnOpenAccountKeepsItsWords() async throws {
        var returned: [UnsentText] = []
        configure = { [unowned self] env in
            env.keepUnsent = { [unowned self] in self.saved.append($0) }
            env.returnUnsent = { returned += $0 }
        }
        engine.suspend()
        make()
        _ = await replying()
        queue.set { $0.failAdd = 100 }
        engine.send("maybe there")
        engine.send("only here")
        await until { $0.composer.waiting.first?.unconfirmed == true }
        let before = try XCTUnwrap(engine.account)
        await engine.enter(try SignInSession(server: before.session.server, store: engine.tokens, now: { Date(timeIntervalSince1970: 2_000_000) }))
        XCTAssertFalse(engine.account === before)
        XCTAssertEqual(returned.map(\.text), ["only here"])
        XCTAssertTrue(saved.contains { $0.map(\.text) == ["maybe there"] })
    }

    // MARK: Chats that are gone

    func testAChatDeletedElsewhereTakesItsTypedDraftToTheNewChat() async throws {
        var lost: [String] = []
        configure = { env in env.chatLost = { lost.append($0) } }
        engine.suspend()
        make()
        await signIn()
        engine.open("a")
        await until { $0.transcript.messages.count == 2 }
        engine.account?.abandonWaiting(engine.account!.openChat!)
        XCTAssertEqual(lost, ["a"])
    }

    func testNothingComesBackFromAChatTheUserDeleted() async throws {
        _ = await replying()
        await queued("goes with the chat")
        let account = try XCTUnwrap(engine.account)
        let chat = try XCTUnwrap(account.openChat)
        let gate = DispatchSemaphore(value: 0)
        fake.set { [chats, queue] in
            $0.routes = { r in
                if r.method == "DELETE", r.route.contains("waiting-messages") { gate.wait() }
                return queue.handle(r) ?? chats.handle(r)
            }
        }
        engine.cancelWaiting("none")
        engine.editWaiting(queue.ids[0])
        account.deletingHere.insert("a")
        gate.signal()
        await wait { queue.texts.isEmpty && chat.withdrawing.isEmpty }
        XCTAssertEqual(taken, [])
    }

    // MARK: Without the event stream

    func testAFailedReadDoesNotEndThePoll() async throws {
        _ = await replying()
        engine.account?.stopStreams()
        XCTAssertEqual(engine.account?.feed.connected, false)
        await queued("waits")
        await pacing.waitForSleeper { $0 == 1.5 }
        queue.set { $0.proxyList = 3 }
        await advance(until: { queue.texts.count == 1 && queue.listed >= 1 })
        let before = queue.listed
        await advance(until: { queue.listed > before + 4 })
        queue.remove()
        await advance(until: { state.composer.waiting.isEmpty })
    }

}
#endif
