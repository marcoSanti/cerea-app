#if os(macOS) || os(Linux)
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import CereaCore

/// The chats of a `FakeCerea`: conversations, messages, sends with their claims, and reply streams
/// that write when the test lets them.
final class FakeChats: @unchecked Sendable {
    struct Stored {
        var id: String, parent: String?, role: String, text: String, status: String?
        var files: [[String: Any]] = []
        /// Not in the newest page: a branch read only when asked for.
        var unlisted = false
        /// In place of the one part made of the text.
        var parts: [[String: Any]]?
    }

    private let lock = NSLock()
    private var chats: [(id: String, title: String)] = []
    private var messages: [String: [Stored]] = [:]
    private var claims: [String: (body: String, answer: String)] = [:]
    private var next = 0
    private var gates: [String: DispatchSemaphore] = [:]

    /// The answer to every send, in two pieces.
    var reply = ("Hello ", "world.")
    /// Sends to lose after they were taken, and sends to refuse with this code.
    var lose = 0
    var refuse: (status: Int, code: String)?
    /// Held replies stop after the first piece until released.
    var holdReplies = false
    /// A stop is taken and the reply runs on for this many reads of its messages, as a server's run
    /// does for a moment.
    var stopsAfterReads = 0
    private var ending: (chat: String, reply: String, reads: Int)?
    /// The messages of this chat wait here.
    var holdMessages: (chat: String, gate: DispatchSemaphore)?
    var approvals: [[String: Any]] = []
    /// Lists of approvals to fail first.
    var approvalFailures = 0
    var archived: Set<String> = []
    /// A call waits here once, after saying it arrived; what it answers was made before.
    struct Hold { var gate = DispatchSemaphore(value: 0); var arrived: @Sendable () -> Void }
    private var holds: [String: Hold] = [:]
    /// Answers to images, failing this many first.
    var imageFailures = 0
    /// Changes of a conversation to refuse, counted when they arrive.
    var patchFailures = 0
    private(set) var log: [String] = []
    private(set) var posts: [String] = []
    private(set) var stops: [String] = []
    private(set) var answers: [String] = []
    /// The models asked for by the chats that were made.
    private(set) var made: [String] = []
    /// The bodies of the changes to chats, in order.
    private(set) var patches: [String] = []
    /// The model a chat was changed to.
    var chosen: [String: String] = [:]
    var customModels: [[String: Any]] = []
    var customFailures = 0
    /// The newest page holds this many messages, and the pages before it follow by cursor.
    var pageSize: Int?

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    /// Holds the next call of this kind: "messages", "leaf" (the messages of a named branch), "post", "patch", "create", "models", "custom".
    func hold(_ kind: String, arrived: @escaping @Sendable () -> Void) -> DispatchSemaphore {
        let hold = Hold(arrived: arrived)
        locked { holds[kind] = hold }
        return hold.gate
    }

    private func wait(_ kind: String) {
        guard let hold = locked({ holds.removeValue(forKey: kind) }) else { return }
        hold.arrived()
        hold.gate.wait()
        hold.gate.signal()
    }

    var logged: [String] { locked { log } }

    func put(_ message: Stored, in chat: String) { locked { messages[chat, default: []].append(message) } }
    func stored(_ chat: String) -> [Stored] { locked { messages[chat, default: []] } }

    func add(_ id: String, title: String, turns: [(String, String)]) {
        locked {
            chats.append((id, title))
            var list: [Stored] = [], parent: String?
            for (i, turn) in turns.enumerated() {
                list.append(Stored(id: "\(id)-u\(i)", parent: parent, role: "user", text: turn.0, status: nil))
                list.append(Stored(id: "\(id)-a\(i)", parent: "\(id)-u\(i)", role: "assistant", text: turn.1, status: "done"))
                parent = "\(id)-a\(i)"
            }
            messages[id] = list
        }
    }

    func release(_ reply: String) { gate(reply).signal() }
    private func gate(_ reply: String) -> DispatchSemaphore {
        locked {
            if let gate = gates[reply] { return gate }
            let gate = DispatchSemaphore(value: 0)
            gates[reply] = gate
            return gate
        }
    }

    private func json(_ value: Any) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
    }

    private func message(_ m: Stored, in chat: String) -> [String: Any] {
        var out: [String: Any] = ["id": m.id, "role": m.role, "createdAt": String(format: "2026-12-22T10:00:%02d.000Z", messages[chat, default: []].firstIndex { $0.id == m.id } ?? 0),
                                  "children": messages[chat, default: []].filter { $0.parent == m.id }.map(\.id),
                                  "parts": m.parts ?? (m.text.isEmpty ? [] : [["id": "p0", "type": "text", "text": m.text, "complete": m.status == "done"]]),
                                  "updates": [], "files": m.files]
        if let parent = m.parent { out["parentId"] = parent }
        if let status = m.status { out["status"] = status }
        if m.status == "running" { out["eventNumber"] = 1 }
        return out
    }

    private func conversation(_ id: String, _ title: String) -> [String: Any] {
        ["archivedAt": archived.contains(id) ? "2026-12-22T11:00:00.000Z" as Any : NSNull(),
         "id": id, "title": title, "model": chosen[id] ?? "m1", "projectId": NSNull(), "lastActivityAt": "2026-12-22T10:00:00.000Z",
         "updatedAt": "2026-12-22T10:00:00.000Z", "titleByUser": false, "unread": false]
    }

    private func problem(_ status: Int, _ code: String) -> FakeCerea.Reply {
        .json(json(["code": code, "status": status, "detail": code, "title": code]), status: status)
    }

    func handle(_ r: FakeCerea.Request) -> FakeCerea.Reply? {
        let path = r.route.split(separator: "/").map(String.init)
        let body = (try? JSONSerialization.jsonObject(with: Data(r.body.utf8))) as? [String: Any] ?? [:]
        locked { log.append("\(r.method) \(r.route)") }
        switch (r.method, path.count, path.first) {
        case ("GET", 1, "conversations"):
            let q = r.query["q"]
            return .json(json(["items": locked { chats.filter { q == nil || $0.title.contains(q!) }.map { conversation($0.id, $0.title) } }]))
        case ("POST", 1, "conversations"):
            let made = json(locked {
                self.made.append(body["model"] as? String ?? "")
                next += 1
                let id = "new\(next)"
                chats.insert((id, "A new chat"), at: 0)
                messages[id] = []
                return conversation(id, "A new chat")
            })
            wait("create")
            return .json(made, status: 201)
        case ("GET", 2, "conversations"):
            guard let chat = locked({ chats.first { $0.id == path[1] } }) else { return problem(404, "not_found") }
            return .json(json(conversation(chat.id, chat.title)))
        case ("PATCH", 2, "conversations"):
            locked { patches.append(r.body) }
            let fail = locked { let fail = patchFailures > 0; if fail { patchFailures -= 1 }; return fail }
            wait("patch")
            if fail { return problem(500, "internal") }
            return .json(json(locked {
                let i = chats.firstIndex { $0.id == path[1] }!
                if let title = body["title"] as? String { chats[i].title = title }
                if let model = body["model"] as? String { chosen[path[1]] = model }
                return conversation(chats[i].id, chats[i].title)
            }))
        case ("DELETE", 2, "conversations"):
            locked { chats.removeAll { $0.id == path[1] } }
            return .json("{}")
        case ("GET", 3, "conversations") where path[2] == "messages":
            if let hold = holdMessages, hold.chat == path[1] { hold.gate.wait() }
            if let ended = locked({ () -> String? in
                guard var slow = ending, slow.chat == path[1] else { return nil }
                slow.reads -= 1
                ending = slow.reads > 0 ? slow : nil
                guard ending == nil, let i = messages[slow.chat]?.firstIndex(where: { $0.id == slow.reply }) else { return nil }
                messages[slow.chat]![i].status = "stopped"
                return slow.reply
            }) { release(ended) }
            let page = json(locked { () -> [String: Any] in
                var list = messages[path[1], default: []].filter { !$0.unlisted || r.query["leaf"] != nil }.reversed().map { message($0, in: path[1]) }
                guard let pageSize else { return ["items": list] }
                let from = r.query["cursor"].flatMap(Int.init) ?? 0
                let next = from + pageSize < list.count ? String(from + pageSize) : nil
                list = Array(list.dropFirst(from).prefix(pageSize))
                return next.map { ["items": list, "nextCursor": $0] } ?? ["items": list]
            })
            wait(r.query["leaf"] != nil && locked({ holds["leaf"] != nil }) ? "leaf" : "messages")
            return .json(page)
        case ("POST", 3, "conversations") where path[2] == "messages":
            wait("post")
            if locked({ ending?.chat == path[1] }) { return problem(409, "reply_running") }
            return send(path[1], r.body, body)
        case ("GET", 5, "conversations") where path[4] == "events":
            return events(path[1], path[3])
        case ("POST", 5, "conversations") where path[4] == "stop":
            locked {
                stops.append(path[3] + " " + r.body)
                if stopsAfterReads > 0 { ending = (path[1], path[3], stopsAfterReads) }
                else if let i = messages[path[1]]?.firstIndex(where: { $0.id == path[3] }) { messages[path[1]]![i].status = "stopped" }
            }
            if locked({ ending == nil }) { release(path[3]) }
            return .json("{}")
        case ("POST", 4, "conversations") where path[2] == "approvals":
            locked {
                answers.append(path[3] + " " + r.body)
                approvals.removeAll { $0["id"] as? String == path[3] }
            }
            return .json("{}")
        case ("GET", 1, "approvals"):
            if locked({ let fail = approvalFailures > 0; if fail { approvalFailures -= 1 }; return fail }) {
                return problem(500, "internal")
            }
            return .json(json(["items": locked { approvals }]))
        case ("GET", 7, "conversations") where path[6] == "content":
            if locked({ let fail = imageFailures > 0; if fail { imageFailures -= 1 }; return fail }) {
                return problem(500, "internal")
            }
            return FakeCerea.Reply(headers: ["Content-Type: image/png", "Etag: \"e\""], body: Data("PIXELS".utf8))
        case ("GET", 1, "models"):
            wait("models")
            return .json(json(["items": [["id": "m1", "name": "Model One", "isDefault": true,
                                          "abilities": ["reasoningEfforts": ["low", "high"]]]]]))
        case ("GET", 1, "settings"): return .json("{}")
        case ("GET", 1, "projects"), ("GET", 1, "connectors"): return .json(#"{"items":[]}"#)
        case ("GET", 1, "custom-models"):
            wait("custom")
            if locked({ let fail = customFailures > 0; if fail { customFailures -= 1 }; return fail }) {
                return problem(500, "internal")
            }
            return .json(json(["items": locked { customModels }]))
        case ("GET", 1, "events"):
            var reply = FakeCerea.Reply(headers: ["Content-Type: text/event-stream"])
            reply.stream = { out in
                out.write("event: snapshot\ndata: {\"replies\":[],\"approvals\":[],\"tasks\":[]}\n\n")
                out.waitForHangUp()
            }
            return reply
        default: return nil
        }
    }

    private func send(_ chat: String, _ raw: String, _ body: [String: Any]) -> FakeCerea.Reply {
        lock.lock()
        posts.append(raw)
        if let refuse {
            self.refuse = nil
            lock.unlock()
            return problem(refuse.status, refuse.code)
        }
        let replyID = body["replyId"] as! String
        let answer: String
        if let claim = claims[replyID] {
            answer = claim.answer
            if claim.body != raw {
                lock.unlock()
                return problem(409, "send_mismatch")
            }
        } else {
            let mode = body["mode"] as! String
            // As the server: what a message follows, or writes again, must be there.
            let there = Set(messages[chat, default: []].map(\.id))
            let named = mode == "send" ? body["parentId"] as? String : body["targetId"] as? String
            if let named, !there.contains(named) {
                lock.unlock()
                return problem(404, "message_not_found")
            }
            if mode == "send", named == nil, !there.isEmpty {
                lock.unlock()
                return problem(400, "invalid_request")
            }
            var userID = body["messageId"] as? String
            var parent = body["parentId"] as? String
            if mode != "send", let target = body["targetId"] as? String, let found = messages[chat]?.first(where: { $0.id == target }) {
                parent = found.parent
                if mode == "retry" { userID = found.parent }
            }
            if mode != "retry" { messages[chat, default: []].append(Stored(id: userID!, parent: parent, role: "user", text: body["text"] as? String ?? "", status: nil)) }
            messages[chat, default: []].append(Stored(id: replyID, parent: userID, role: "assistant", text: "", status: "running"))
            answer = json(["messageId": userID ?? "", "replyId": replyID, "eventNumber": 1])
            claims[replyID] = (raw, answer)
        }
        let lost = lose > 0
        if lost { lose -= 1 }
        lock.unlock()
        // A connection cut before the answer is whole.
        if lost {
            var cut = FakeCerea.Reply(status: 202, headers: ["Content-Length: 500"])
            // A body written here closes the connection, also one kept alive.
            cut.stream = { _ in }
            return cut
        }
        return .json(answer, status: 202)
    }

    private func events(_ chat: String, _ replyID: String) -> FakeCerea.Reply {
        var reply = FakeCerea.Reply(headers: ["Content-Type: text/event-stream"])
        let (first, second) = self.reply
        reply.stream = { [self] out in
            let status = locked { messages[chat]?.first { $0.id == replyID }?.status }
            func event(_ name: String, _ value: [String: Any], _ number: Int? = nil) {
                out.write((number.map { "id: \($0)\n" } ?? "") + "event: \(name)\ndata: \(json(value))\n\n")
            }
            event("partReset", ["from": 0])
            event("partStart", ["index": 0, "part": ["type": "text", "id": "p0"]])
            event("partDelta", ["id": "p0", "text": first], 2)
            var ending = "done"
            if holdReplies, status == "running" {
                gate(replyID).wait()
                gate(replyID).signal()
                if locked({ messages[chat]?.first { $0.id == replyID }?.status }) == "stopped" { ending = "stopped" }
            }
            if ending == "done" { event("partDelta", ["id": "p0", "text": second], 3) }
            locked {
                if let i = messages[chat]?.firstIndex(where: { $0.id == replyID }) {
                    messages[chat]![i].text = ending == "done" ? first + second : first
                    messages[chat]![i].status = ending
                }
            }
            event("end", ["status": ending])
        }
        return reply
    }

    func release(all: Bool) { locked { gates.values.forEach { $0.signal() }; holdReplies = false } }
}

final class MemoryPreferences: LivePreferences {
    var values: [String: String] = [:]
    func string(_ key: String) -> String? { values[key] }
    func set(_ value: String?, forKey key: String) { values[key] = value }
}

/// The sender against the fake server.
final class SenderTests: APITestCase {
    private var chats = FakeChats()

    override func setUp() async throws {
        try await super.setUp()
        chats = FakeChats()
        chats.add("c1", title: "One", turns: [])
        routes { [chats] in chats.handle($0) }
    }

    private var sender: APISender { APISender(client: client, pacing: TestPacing().pacing, timeZone: "Europe/Rome") }

    func testALostAnswerIsNotSentTwice() async throws {
        chats.lose = 1
        let message = OutgoingMessage(conversationID: "c1", text: "hi")
        let sent = try await sender.send(message)
        XCTAssertEqual(sent.replyID, message.replyID)
        XCTAssertEqual(chats.posts.count, 2)
        XCTAssertEqual(chats.posts[0], chats.posts[1])
        let page = try await client.messages(conversation: "c1")
        XCTAssertEqual(page.items.map(\.id), [message.replyID, message.messageID])
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(chats.posts[0].utf8)) as? [String: Any])
        XCTAssertEqual(body.keys.sorted(), ["messageId", "mode", "replyId", "text", "timezone"])
    }

    func testARefusalIsNotRepeated() async throws {
        chats.refuse = (409, "reply_running")
        do {
            _ = try await sender.send(OutgoingMessage(conversationID: "c1", text: "hi"))
            XCTFail("refused")
        } catch { XCTAssertEqual((error as? APIError)?.code.known, .reply_running) }
        XCTAssertEqual(chats.posts.count, 1)
    }

    func testGivesUpWhenNoAnswerEverComes() async throws {
        chats.lose = 10
        do {
            _ = try await sender.send(OutgoingMessage(conversationID: "c1", text: "hi"))
            XCTFail("lost")
        // Linux reports the cut answer as no answer, Apple's URLSession as one it can't read.
        } catch { XCTAssertTrue(APISender.repeatable(error) != nil, "\(error)") }
        XCTAssertEqual(chats.posts.count, 4)
    }

    func testEditRetryAndStop() async throws {
        chats.add("c2", title: "Two", turns: [("q", "a")])
        _ = try await sender.send(OutgoingMessage(conversationID: "c2", text: "new words", mode: .edit, targetID: "c2-u0"))
        _ = try await sender.send(OutgoingMessage(conversationID: "c2", text: "", mode: .retry, targetID: "c2-a0"))
        let bodies = try chats.posts.map { try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) }
        XCTAssertEqual(bodies[0].keys.sorted(), ["messageId", "mode", "replyId", "targetId", "text", "timezone"])
        XCTAssertEqual(bodies[1].keys.sorted(), ["mode", "replyId", "targetId", "timezone"])
        try await client.stopReply(conversation: "c2", message: "c2-a0", lastEvent: 4)
        try await client.stopReply(conversation: "c2", message: "c2-a0")
        XCTAssertEqual(chats.stops, [#"c2-a0 {"lastEvent":4}"#, "c2-a0 {}"])
    }
}

/// An engine against the fake server, signing in through its own loopback listener.
@MainActor
class EngineTestCase: XCTestCase {
    var fake: FakeCerea!
    var chats = FakeChats()
    var dir = ""
    var engine: ChatEngine!
    var preferences = MemoryPreferences()
    private var watchdog: Watchdog?
    var states: [LiveState] = []
    private var waiter: (check: (LiveState) -> Bool, wake: CheckedContinuation<Void, Never>)?
    var opened: [URL] = []
    var notices: [LiveNotification] = []
    /// Answers the browser step; nil leaves it open.
    var allow: Bool? = true
    var pacing = TestPacing()
    /// Changes to what the engine is given, before it is made.
    var configure: (inout LiveEnvironment) -> Void = { _ in }

    override func setUp() async throws {
        watchdog = Watchdog(name)
        dir = NSTemporaryDirectory() + "cereaengine-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        fake = try FakeCerea(clock: TestClock())
        fake.set { $0.keepAlive = true }
        chats = FakeChats()
        chats.add("a", title: "Apples", turns: [("about apples", "Apples answer")])
        chats.add("b", title: "Bananas", turns: [("about bananas", "Bananas answer")])
        fake.set { [chats] in $0.routes = { chats.handle($0) } }
        preferences = MemoryPreferences()
        make()
    }

    func make() {
        var env = LiveEnvironment(directory: dir, downloads: dir + "/downloads", deviceName: "Laptop",
                                  preferences: preferences) { [unowned self] url in self.browse(url) }
        env.pacing = pacing.pacing
        env.notify = { [unowned self] in self.notices.append($0) }
        configure(&env)
        engine = ChatEngine(environment: env)
        engine.onChange = { [unowned self] in self.note() }
    }

    override func tearDown() async throws {
        watchdog?.stop()
        chats.release(all: true)
        engine.suspend()
        fake.stop()
        try? FileManager.default.removeItem(atPath: dir)
    }

    private func browse(_ url: URL) {
        opened.append(url)
        guard let allow, let query = fake.consent(url, allow: allow),
              let redirect = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                  .queryItems?.first(where: { $0.name == "redirect_uri" })?.value,
              let back = URL(string: redirect + "?" + query) else { return }
        URLSession.shared.dataTask(with: back).resume()
    }

    func note() {
        let state = engine.state
        states.append(state)
        if let waiter, waiter.check(state) { self.waiter = nil; waiter.wake.resume() }
    }

    func until(_ check: @escaping (LiveState) -> Bool) async {
        if check(engine.state) { return }
        await withCheckedContinuation { waiter = (check, $0) }
    }

    static func texts(_ state: LiveState) -> [String] {
        state.transcript.messages.map { message in
            message.blocks.compactMap { if case .markdown(let text) = $0 { return text } else { return nil } }.joined()
        }
    }

    func signIn() async {
        engine.submitServer(fake.issuer)
        await until { $0.phase == .signedIn && $0.sidebar.phase == .loaded && !$0.composer.models.isEmpty }
    }

}

@MainActor
final class ChatEngineTests: EngineTestCase {
    func testSignInListAndSignOut() async throws {
        XCTAssertEqual(engine.state.phase, .setup(LiveSetup()))
        engine.submitServer("http://example.org")
        await until { if case .setup(let s) = $0.phase { return s.problem == .insecure } else { return false } }
        await signIn()
        XCTAssertEqual(engine.state.account.name, "Ada")
        XCTAssertEqual(engine.state.sidebar.chats.map(\.title), ["Apples", "Bananas"])
        XCTAssertEqual(engine.state.composer.modelID, "m1")
        // Another launch is signed in at once.
        engine.suspend()
        make()
        XCTAssertEqual(engine.state.phase, .signedIn)
        engine.start()
        await until { $0.sidebar.phase == .loaded }
        engine.signOut()
        XCTAssertEqual(engine.state.sidebar.chats, [])
        XCTAssertEqual(engine.state.accountKey, "")
        if case .setup(let setup) = engine.state.phase { XCTAssertNil(setup.problem) } else { XCTFail("set up") }
        // The server was told, and nothing is left here.
        while fake.liveSignIns > 0 || preferences.values["leaving"] != nil { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(fake.requests("/auth/revoke").count, 1)
        let store = TokenStore(directory: dir + "/sign-in")
        XCTAssertNil(try store.entry(fake.issuer))
        XCTAssertNil(try store.entry("leaving " + fake.issuer))
    }

    /// Cerea is under `/chat` here, and nothing but that at the address typed.
    func testCereaIsFoundWithoutItsPath() async throws {
        let origin = String(fake.issuer.dropLast("/chat".count))
        // Not Cerea anywhere: said of the address as it was typed.
        fake.set { $0.discoveryOverride = (404, "<html>") }
        engine.submitServer(origin + "/other")
        await until { if case .setup(let s) = $0.phase { return s.problem != nil } else { return false } }
        XCTAssertEqual(engine.state.phase, .setup(LiveSetup(address: origin + "/other", problem: .notCerea)))
        fake.set { $0.discoveryOverride = nil }
        for typed in [origin, fake.issuer + "/conversation/1"] {
            engine.submitServer(typed)
            await until { $0.phase == .signedIn && $0.sidebar.phase == .loaded }
            XCTAssertEqual(engine.state.account.server, fake.issuer)
            engine.signOut()
        }
        XCTAssertEqual(ChatEngine.otherAddresses(URL(string: "https://a.b/chat")!), ["https://a.b"])
        XCTAssertEqual(ChatEngine.otherAddresses(URL(string: "https://a.b")!), ["https://a.b/chat"])
    }

    func testCancelAndRefusalInTheBrowser() async throws {
        allow = nil
        engine.submitServer(fake.issuer)
        await until { if case .signingIn = $0.phase { return true } else { return false } }
        engine.reopenSignIn()
        XCTAssertEqual(opened.count, 2)
        XCTAssertEqual(opened[0], opened[1])
        engine.cancelSignIn()
        if case .setup(let setup) = engine.state.phase { XCTAssertNil(setup.problem) } else { XCTFail("set up") }
        allow = false
        engine.submitServer(fake.issuer)
        await until { if case .setup(let s) = $0.phase { return !s.checking } else { return false } }
        XCTAssertEqual(engine.state.phase, .setup(LiveSetup(address: fake.issuer)))
    }

    func testAnEndedSignInGoesBackToSetup() async throws {
        await signIn()
        fake.endAll()
        engine.reload()
        await until { if case .setup(let s) = $0.phase { return s.problem == .signInEnded } else { return false } }
        XCTAssertEqual(engine.state.sidebar.chats, [])
    }

    func testSwitchingChatsNeverShowsTheOtherOnesText() async throws {
        await signIn()
        let gate = DispatchSemaphore(value: 0)
        chats.holdMessages = ("a", gate)
        engine.open("a")
        XCTAssertEqual(engine.state.transcript.phase, .loading)
        engine.open("b")
        await until { $0.transcript.phase == .ready && !$0.transcript.messages.isEmpty }
        states = []
        chats.holdMessages = nil
        gate.signal()
        gate.signal()
        // A comes in late; then go there.
        engine.rename("b", "Plantains")
        await until { $0.sidebar.chats.contains { $0.title == "Plantains" } }
        engine.open("a")
        await until { $0.openID == "a" && $0.transcript.messages.count == 2 }
        engine.open("b")
        for state in states + [engine.state] {
            let text = Self.texts(state).joined()
            if state.openID == "b" { XCTAssertFalse(text.contains("pples"), text) }
            if state.openID == "a" { XCTAssertFalse(text.contains("anana"), text) }
        }
    }

    func testAChatStillBeingReadNamesTheModelTheListGivesIt() async throws {
        await signIn()
        await until { $0.sidebar.chats.count == 2 }
        let gate = DispatchSemaphore(value: 0)
        chats.holdMessages = ("a", gate)
        engine.open("a")
        XCTAssertEqual(engine.state.transcript.phase, .loading)
        XCTAssertEqual(engine.state.composer.modelID, "m1")
        XCTAssertFalse(engine.state.composer.modelGone)
        chats.holdMessages = nil
        gate.signal()
        await until { $0.transcript.phase == .ready }
        XCTAssertEqual(engine.state.composer.modelID, "m1")
    }

    func testSendingInANewChatShowsTheMessageAtOnceAndStreams() async throws {
        await signIn()
        chats.holdReplies = true
        engine.open(nil)
        XCTAssertTrue(engine.send("How are you?"))
        // At once, before the server has anything.
        XCTAssertEqual(Self.texts(engine.state).first, "How are you?")
        XCTAssertTrue(engine.state.composer.streaming)
        XCTAssertFalse(engine.send("again"), "one reply at a time")
        await until { Self.texts($0).last == "Hello " && $0.openID?.hasPrefix("new-") == false }
        XCTAssertTrue(engine.state.transcript.messages.last!.streaming)
        XCTAssertEqual(engine.state.sidebar.chats.first?.mark, .live)
        let reply = engine.state.transcript.messages.last!.id
        chats.release(reply)
        await until { !$0.composer.streaming && Self.texts($0).last == "Hello world." }
        XCTAssertEqual(chats.posts.count, 1)
        XCTAssertEqual(engine.state.transcript.messages.count, 2)
    }

    func testAFailedSendKeepsTheTextAndIsSentAgainWithTheSameIds() async throws {
        await signIn()
        engine.open("a")
        await until { $0.transcript.messages.count == 2 }
        chats.refuse = (500, "internal")
        engine.send("keep me")
        await until { !$0.composer.streaming }
        let failed = try XCTUnwrap(engine.state.transcript.messages.last)
        XCTAssertEqual(failed.role, .user)
        XCTAssertEqual(failed.blocks, [.markdown("keep me"), .notSent(.server("internal"))])
        engine.retry(failed.id)
        await until { !$0.composer.streaming && Self.texts($0).last == "Hello world." }
        XCTAssertEqual(chats.posts.count, 2)
        XCTAssertEqual(chats.posts[0], chats.posts[1])
        XCTAssertEqual(Self.texts(engine.state), ["about apples", "Apples answer", "keep me", "Hello world."])
    }

    func testStopCutsAtWhatWasSeen() async throws {
        await signIn()
        engine.open("a")
        await until { $0.transcript.messages.count == 2 }
        chats.holdReplies = true
        engine.send("go")
        await until { Self.texts($0).last == "Hello " }
        engine.stop()
        await until { !$0.composer.streaming }
        XCTAssertEqual(chats.stops.count, 1)
        XCTAssertTrue(chats.stops[0].hasSuffix(#"{"lastEvent":2}"#), chats.stops[0])
        XCTAssertEqual(engine.state.transcript.messages.last?.blocks.last, .stopped)
    }

    func testRetryAndEditMakeBranches() async throws {
        await signIn()
        engine.open("a")
        await until { $0.transcript.messages.count == 2 }
        engine.retry("a-a0")
        await until { !$0.composer.streaming && Self.texts($0).last == "Hello world." }
        XCTAssertEqual(engine.state.transcript.messages.last?.branchIndex, 2)
        XCTAssertEqual(engine.state.transcript.messages.last?.branchCount, 2)
        engine.showBranch(engine.state.transcript.messages.last!.id, -1)
        XCTAssertEqual(Self.texts(engine.state), ["about apples", "Apples answer"])
        engine.edit("a-u0", "about pears")
        await until { !$0.composer.streaming && Self.texts($0).first == "about pears" && Self.texts($0).last == "Hello world." }
        XCTAssertEqual(engine.state.transcript.messages.first?.branchCount, 2)
        engine.showBranch(engine.state.transcript.messages.first!.id, -1)
        XCTAssertEqual(Self.texts(engine.state).first, "about apples")
    }

    func testAnApprovalShowsEverythingAndAnswersWithItsValues() async throws {
        chats.approvals = [[
            "id": "ask1", "conversationId": "a", "conversationTitle": "Apples", "messageId": "a-a0", "kind": "form",
            "createdAt": "2026-12-22T10:00:00.000Z", "expiresAt": NSNull(), "title": "Fill this in", "askedBy": "A helper",
            "server": "files", "message": "Please", "notes": ["Careful"], "facts": [["label": "Site", "value": "x.org"]],
            "tool": "do_it", "argumentsText": "{}", "risks": [["id": "r", "label": "Writes"]],
            "fields": [["name": "n", "kind": "number", "integer": true, "required": true],
                       ["name": "c", "kind": "select", "required": true, "multiple": true,
                        "options": [["value": "v1", "label": "One"]], "otherLabel": "Other"],
                       ["name": "b", "kind": "boolean", "required": false]],
            "actions": [["label": "Deny", "action": "decline"], ["label": "Allow once", "action": "accept", "content": ["scope": "once"]]],
        ]]
        await signIn()
        await until { $0.sidebar.chats.first?.mark == .waiting }
        engine.open("a")
        await until { $0.transcript.messages.last?.blocks.contains { if case .ask = $0 { return true } else { return false } } == true }
        guard case .ask(let ask) = engine.state.transcript.messages.last!.blocks.last! else { return XCTFail("the card") }
        XCTAssertEqual(ask.notes, ["Careful"])
        XCTAssertEqual(ask.facts, [["Site", "x.org"]])
        XCTAssertEqual(ask.risks, [LiveRisk("Writes")])
        XCTAssertEqual([ask.askedBy, ask.server, ask.tool, ask.message, ask.arguments], ["A helper", "files", "do_it", "Please", "{}"])
        XCTAssertEqual(ask.actions.map(\.role), [.deny, .primary])
        XCTAssertEqual(ask.fields.map(\.kind), [.number(integer: true),
                                                .choice(options: [LiveOption(value: "v1", label: "One")], multiple: true, other: "Other"),
                                                .toggle])
        engine.answer("ask1", action: "1", values: ["n": ["7"], "c": ["v1", "mine"], "b": ["true"]])
        await until { state in
            state.transcript.messages.last?.blocks.contains { if case .ask(let done) = $0 { return done.status == .answered(.answered) } else { return false } } == true
        }
        XCTAssertEqual(chats.answers.count, 1)
        let sent = try XCTUnwrap(JSONDecoder().decode(JSONValue.self, from: Data(chats.answers[0].dropFirst("ask1 ".count).utf8)))
        XCTAssertEqual(sent, .object(["action": .string("accept"), "content": .object([
            "b": .bool(true), "c": .array([.string("v1"), .string("mine")]), "n": .int(7), "scope": .string("once")])]))
    }

    func testAttachmentsStayWithTheirChat() async throws {
        await signIn()
        engine.open("a")
        await until { $0.transcript.messages.count == 2 }
        let file = URL(fileURLWithPath: dir + "/for-a.txt")
        try Data("only for a".utf8).write(to: file)
        engine.attach([(file, "text/plain")])
        XCTAssertEqual(engine.state.composer.attachments.map(\.name), ["for-a.txt"])
        engine.open("b")
        XCTAssertEqual(engine.state.composer.attachments, [])
        await until { $0.transcript.messages.count == 2 }
        engine.send("to b")
        await until { !$0.composer.streaming && Self.texts($0).last == "Hello world." }
        XCTAssertFalse(chats.posts[0].contains("attachments"), chats.posts[0])
        XCTAssertFalse(engine.state.transcript.messages.contains { $0.blocks.contains { if case .files = $0 { return true } else { return false } } })
        engine.open(nil)
        XCTAssertEqual(engine.state.composer.attachments, [])
        engine.open("a")
        XCTAssertEqual(engine.state.composer.attachments.map(\.name), ["for-a.txt"])
        XCTAssertEqual(engine.state.transcript.chatID, "a")
    }

    func testAnAnsweredApprovalKeepsWhatWasAsked() async throws {
        chats.approvals = [[
            "id": "ask2", "conversationId": "a", "messageId": "a-a0", "kind": "tool", "createdAt": "2026-12-22T10:00:00.000Z",
            "title": "Run a command?", "tool": "bash", "argumentsText": "ls", "notes": [], "facts": [], "risks": [], "fields": [],
            "actions": [["label": "Deny", "action": "decline"], ["label": "Allow", "action": "accept"]],
        ]]
        await signIn()
        engine.open("a")
        await until { $0.transcript.messages.last?.blocks.contains { if case .ask = $0 { return true } else { return false } } == true }
        engine.answer("ask2", action: "0", values: [:])
        // Locked at once: a second press sends nothing.
        engine.answer("ask2", action: "1", values: [:])
        await until { state in
            state.transcript.messages.last?.blocks.contains { if case .ask(let ask) = $0 { return ask.status == .answered(.denied) } else { return false } } == true
        }
        guard case .ask(let card) = engine.state.transcript.messages.last!.blocks.last! else { return XCTFail("the card") }
        XCTAssertEqual([card.title, card.arguments], ["Run a command?", "ls"])
        XCTAssertEqual(chats.answers.count, 1)
    }

    func testLeavingTheAddressScreen() async throws {
        await signIn()
        engine.changeServer()
        if case .setup(let setup) = engine.state.phase { XCTAssertTrue(setup.canReturn) } else { XCTFail("set up") }
        engine.cancelSetup()
        XCTAssertEqual(engine.state.phase, .signedIn)
        engine.signOut()
        engine.submitServer("chat.invalid.example")
        engine.cancelSetup()
        XCTAssertEqual(engine.state.phase, .setup(LiveSetup(address: "chat.invalid.example")))
    }

    func testDeleteTheOpenChat() async throws {
        await signIn()
        engine.open("a")
        XCTAssertFalse(engine.isDeleted("a"))
        engine.delete("a")
        XCTAssertNil(engine.state.openID)
        XCTAssertTrue(engine.isDeleted("a"))
        XCTAssertFalse(engine.isDeleted("b"))
        await until { $0.sidebar.chats.map(\.id) == ["b"] }
        while !chats.logged.contains("DELETE /conversations/a") { try await Task.sleep(nanoseconds: 5_000_000) }
    }
}
#endif
