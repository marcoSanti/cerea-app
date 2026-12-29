#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// The agents' part of a server, for the engine's tests.
final class FakeAgents: @unchecked Sendable {
    struct Answer { var status: Int; var code: String }

    private let lock = NSLock()
    var computers: [[String: Any]] = [FakeAgents.computer("c1", "Laptop")]
    var folders: [String: [[String: Any]]] = ["c1": [["id": "w1", "name": "code", "path": "/home/ada/code"]]]
    var agents: [String: [[String: Any]]] = ["c1": [FakeAgents.agent("s1", "Fix the build")]]
    /// Computers whose lists of sessions say they are not whole.
    var partial: Set<String> = []
    var links: [[String: Any]] = []
    var asks: [String: [[String: Any]]] = [:]
    var messages: [[String: Any]] = []
    var queued: [[String: Any]] = []
    var subagents: [[String: Any]] = []
    var commands: [[String: Any]] = []
    var changes: [String: Any] = ["files": []]
    var modes: [[String: Any]] = [["id": "code", "label": "Code"]]
    /// Routes a test adds.
    var other: ((String, [String: String], [String: Any]) -> FakeCerea.Reply?)?
    /// A session is made without permissions, as on a computer that has no such setting.
    var noPermissions = false
    /// Files are taken as uploads.
    var uploads = false
    /// Every call of the area is refused with this.
    var refuse: Answer?
    /// The next call of a route (`POST /agents/messages`) is answered with this; `lose` then does the
    /// work all the same.
    var fail: [String: Answer] = [:]
    var lose: Set<String> = []
    /// A route waits here.
    var gates: [String: DispatchSemaphore] = [:]
    private var log: [(route: String, query: [String: String], body: [String: Any])] = []

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }
    func edit(_ body: (FakeAgents) -> Void) { locked { body(self) } }

    /// The routes in the order they were asked for, those of `these` only.
    func order(_ these: String...) -> [String] { locked { log.map(\.route).filter(these.contains) } }
    func calls(_ route: String) -> [(query: [String: String], body: [String: Any])] {
        locked { log.filter { $0.route == route }.map { ($0.query, $0.body) } }
    }

    static func computer(_ id: String, _ name: String, online: Bool = true) -> [String: Any] {
        ["id": id, "name": name, "online": online, "kind": "device", "agents": ["used": true]]
    }
    static func agent(_ id: String, _ title: String, state: String = "idle", parent: String? = nil,
                      updated: String = "2026-12-24T09:00:00.000Z") -> [String: Any] {
        var out: [String: Any] = ["id": id, "workspaceId": "w1", "engineId": "claude", "title": title, "state": state,
                                  "updatedAt": updated, "permissions": "ask", "modelId": "m1"]
        if state != "idle" { out["treeState"] = state }
        if let parent { out["parentId"] = parent }
        return out
    }
    static func ask(_ id: String, agent: String = "s1", root: String = "s1", command: String = "rm -rf build") -> [String: Any] {
        ["id": id, "computerId": "c1", "agentId": agent, "rootAgentId": root, "agentTitle": "Helper", "kind": "tool",
         "title": "Run a command", "tool": "shell", "argumentsText": command, "alwaysCovers": ["rm *", "ls *"],
         "notes": [], "facts": [], "risks": [], "fields": [],
         "actions": [["label": "Allow once", "action": "accept", "content": ["scope": "once", "shown": "d1"]],
                     ["label": "Always allow", "action": "accept", "content": ["scope": "always", "shown": "d1"]],
                     ["label": "Deny", "action": "decline", "content": ["shown": "d1"]]]]
    }

    func handle(_ r: FakeCerea.Request) -> FakeCerea.Reply? {
        let route = "\(r.method) \(r.route)"
        // A file of five bytes, taken in one piece.
        if locked({ uploads }), r.route.hasPrefix("/uploads") {
            let tus = ["Tus-Resumable: 1.0.0"]
            if r.method == "POST" { return .init(status: 201, headers: tus + ["Location: /chat/api/v3/uploads/up1"]) }
            if r.method == "PATCH" { return .init(status: 204, headers: tus + ["Upload-Offset: 5"]) }
            return .json(object(["id": "up1", "name": "notes.txt", "type": "text/plain", "size": 5, "offset": 5,
                                 "state": "ready"]))
        }
        let area = r.route.hasPrefix("/agents") || r.route == "/computers" || r.route == "/workspaces"
        guard area, r.route != "/agents/events" else { return nil }
        let body = (try? JSONSerialization.jsonObject(with: Data(r.body.utf8))) as? [String: Any] ?? [:]
        let gate = locked { () -> DispatchSemaphore? in
            log.append((route, r.query, body))
            return gates[route + " " + (r.query["computerId"] ?? "")] ?? gates[route]
        }
        gate?.wait()
        gate?.signal()
        return locked {
            if let refuse { return problem(refuse.status, refuse.code) }
            let failing = fail.removeValue(forKey: route)
            if let failing, lose.remove(route) == nil { return problem(failing.status, failing.code) }
            let answer = serve(route, r, body)
            return failing.map { problem($0.status, $0.code) } ?? answer
        }
    }

    private func list(_ items: [Any], _ more: [String: Any] = [:]) -> FakeCerea.Reply {
        var out: [String: Any] = ["items": items]
        for (key, value) in more { out[key] = value }
        return .json(object(out))
    }

    private func problem(_ status: Int, _ code: String) -> FakeCerea.Reply {
        .json(object(["status": status, "code": code, "title": code]), status: status)
    }

    private func serve(_ route: String, _ r: FakeCerea.Request, _ body: [String: Any]) -> FakeCerea.Reply {
        let computer = r.query["computerId"] ?? body["computerId"] as? String ?? ""
        let agent = r.query["agentId"] ?? body["agentId"] as? String ?? ""
        func index() -> Int? { agents[computer]?.firstIndex { $0["id"] as? String == agent } }
        switch route {
        case "GET /computers": return list(computers)
        case "GET /workspaces": return list(folders[computer] ?? [])
        case "GET /agents":
            return list(agents[computer] ?? [], partial.contains(computer) ? ["complete": false] : [:])
        case "GET /agents/detail":
            guard let i = index() else { return problem(404, "not_found") }
            return .json(object(["agent": agents[computer]![i], "cwd": "/home/ada/code"]))
        case "POST /agents":
            var made = Self.agent("s\(100 + log.count)", body["title"] as? String ?? "New")
            made["workspaceId"] = body["workspaceId"]
            if noPermissions { made["permissions"] = nil }
            agents[computer, default: []].append(made)
            return .json(object(["agent": made]), status: 201)
        case "PATCH /agents":
            if let i = index() {
                if let name = body["name"] { agents[computer]![i]["title"] = name }
                if let permissions = body["permissions"] { agents[computer]![i]["permissions"] = permissions }
                if let mode = body["mode"] { agents[computer]![i]["modeId"] = mode }
                if let model = body["model"] { agents[computer]![i]["modelId"] = model }
            }
            return .json("{}")
        case "DELETE /agents":
            if let i = index() { agents[computer]!.remove(at: i) }
            return .json("{}")
        case "GET /agents/conversations": return list(links)
        case "GET /agents/approvals": return list(asks[computer] ?? [])
        case "POST /agents/approvals":
            asks[computer]?.removeAll { $0["id"] as? String == body["id"] as? String }
            return .json("{}")
        case "GET /agents/messages": return list(messages, ["hasMore": false])
        case "POST /agents/messages":
            let text = body["text"] as? String ?? ""
            messages.append(Frames.user("u\(messages.count)", text, messageId: body["messageId"] as? String))
            return .json("{}", status: 202)
        case "DELETE /agents/messages": return .json("{}")
        case "POST /agents/stop": return .json("{}")
        case "GET /agents/subagents": return list(subagents)
        case "GET /agents/commands": return list(commands)
        case "GET /agents/changes": return .json(object(changes))
        case "GET /agents/engines": return list([["id": "claude"]])
        case "GET /agents/engines/models":
            return list([["id": "m1", "label": "One", "efforts": ["low"]],
                         ["id": "m2", "label": "Two", "isDefault": true, "efforts": []]])
        case "GET /agents/engines/modes": return list(modes)
        default: return other?(route, r.query, body) ?? problem(404, "not_found")
        }
    }
}

/// An `AgentsEngine` on a `FakeAgents`, with time that passes only where a test says so.
@MainActor
class AgentsEngineCase: APITestCase {
    let agents = FakeAgents()
    var engine: AgentsEngine!
    var returned: [UnsentText] = []
    /// What the session stream sends after a connection opens.
    let stream = Box<String>()
    var notified: [LiveNotification] = []
    /// Waits of this long or longer do not pass by themselves.
    var holdsFrom: TimeInterval = 10
    /// Kept when another engine is made, as over a restart of the app.
    let preferences = MemoryPreferences()

    nonisolated static let ref = AgentRef(computer: "c1", agent: "s1")
    var ref: AgentRef { Self.ref }

    func serve() {
        let agents = agents, stream = stream
        routes { r in
            if r.route == "/agents/events" {
                return eventStream { out in
                    var sent = 0
                    // New words are written as they are added, until the other side hangs up.
                    while !out.server.isStopping {
                        let all = stream.all
                        while sent < all.count { out.write(all[sent]); sent += 1 }
                        var byte: UInt8 = 0
                        if LoopbackSocket.readable(out.client), recv(out.client, &byte, 1, 0) <= 0 { return }
                    }
                }
            }
            return agents.handle(r)
        }
    }

    func make() {
        let from = holdsFrom
        var environment = AgentsEnvironment(notify: { [weak self] in self?.notified.append($0) })
        environment.pacing = TestPacing(holds: { $0 >= from }).pacing
        environment.preferences = preferences
        environment.returnUnsent = { [weak self] in self?.returned += $0 }
        engine = AgentsEngine(environment: environment)
        engine.setAccount(AgentsAccount(client: client, key: "server\nada"))
        engine.setActive(true)
    }

    override func tearDown() async throws {
        engine?.setAccount(nil)
        try await super.tearDown()
    }

    func until(_ what: String = "the state", file: StaticString = #filePath, line: UInt = #line,
               _ done: (AgentsState) -> Bool) async {
        for _ in 0..<1000 {
            if done(engine.state) { return }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("never came: \(what): \(engine.state)", file: file, line: line)
    }

    func wait(_ what: String, file: StaticString = #filePath, line: UInt = #line, _ done: () -> Bool) async {
        for _ in 0..<1000 {
            if done() { return }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        // What the computer was sent and what the screen holds: a wait that fails only on one
        // machine is read from this.
        XCTFail("never came: \(what): messages \(agents.calls("POST /agents/messages").map(\.body)), "
            + "settings \(agents.calls("PATCH /agents").map(\.body)), \(engine.state)", file: file, line: line)
    }

    /// The stream's first words: what the session holds now.
    func say(_ messages: [[String: Any]], extra: String = "") {
        stream.add(Frames.text("reset", [:], id: "e:-1")
            + messages.map { Frames.text("message", ["message": $0]) }.joined() + extra
            + Frames.text("ready", ["hasMore": false], id: "e:1") + Frames.text("caughtUp", [:]))
    }

    func openSession(_ messages: [[String: Any]] = [], extra: String = "") async {
        say(messages, extra: extra)
        await until("the list") { $0.phase == .ready && !$0.sessions.isEmpty }
        engine.open(ref, in: .window)
        await until("the session") { $0.open?.phase == .ready }
    }

    func attachNotes() async throws {
        agents.edit { $0.uploads = true }
        let file = URL(fileURLWithPath: dir + "/notes.txt")
        try Data("notes".utf8).write(to: file)
        engine.attach([file], temporary: false, to: ref)
        await until { $0.open?.attachments.first.map { $0.sent == nil && $0.failed == nil } == true }
    }

    var sends: [(query: [String: String], body: [String: Any])] { agents.calls("POST /agents/messages") }

    var blocks: [LiveBlock] { engine.state.open?.messages.flatMap(\.blocks) ?? [] }
    var card: LiveAsk? { blocks.lazy.compactMap { if case .ask(let ask) = $0 { ask } else { nil } }.first }
}
#endif
