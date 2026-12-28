#if os(macOS) || os(Linux)
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import CereaCore

/// `ComputerEngine` against a real Cerea and a real galopin: the steps the app's `--this-computer`
/// run takes, without the windows. Only through `scripts/real-server/run.mjs`, with
/// CEREA_GALOPIN_BIN naming a galopin built from the same Cerea.
@MainActor
final class ComputerRealTests: XCTestCase {
    private var control: URL!
    private var dir = ""
    private var chat: ChatEngine!
    private var computer: ComputerEngine!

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

    /// The items of the server's list of computers or connectors.
    private func listed(_ what: String) async throws -> [[String: Any]] {
        let answer = try await ask(what)
        return try XCTUnwrap(answer["items"] as? [[String: Any]], "\(what): \(answer)")
    }

    private struct TimedOut: Error {}

    private func wait(_ what: String, _ seconds: Double = 30, _ check: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !check() {
            if Date() > end {
                XCTFail("waited \(Int(seconds)) s for: \(what); computer \(computer.state.phase), "
                    + "problem \(String(describing: computer.state.problem)), folders \(computer.state.folders), "
                    + "galopin said \(computer.state.log.suffix(12)); last reply \(reply)")
                throw TimedOut()
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        print("computer: \(what)")
    }

    private var galopins: [ProcessScan.Row] {
        ComputerEnvironment.ps().filter { $0.command.contains(dir + "/support/") }
    }

    private var last: LiveMessage? { chat.state.transcript.messages.last { $0.role == .assistant } }

    private var reply: String {
        (last?.blocks ?? []).compactMap { if case .markdown(let text) = $0 { text } else { nil } }.joined()
    }

    /// The model calls a tool, the approval card is allowed if one comes, and the reply says what
    /// the tool returned. Returns that reply and the cards answered.
    private func turn(_ tool: String, _ arguments: [String: Any], saying text: String, expecting: String) async throws -> (String, Int) {
        let encoded = String(decoding: try JSONSerialization.data(withJSONObject: arguments), as: UTF8.self)
        try await ask("scenario", ["key": "default", "scenario": [
            "content": ["The tool did not run."], "nonStreamContent": "This computer",
            "toolCalls": [["id": "call-\(tool)", "name": tool, "arguments": encoded]], "finishReason": "tool_calls",
        ]])
        XCTAssertTrue(chat.send(text))
        var cards: Set<String> = []
        try await wait("the reply to \(tool) says \(expecting)", 45) {
            for block in last?.blocks ?? [] {
                if case .ask(let card) = block, card.status == .open, !cards.contains(card.id),
                   let allow = card.actions.first(where: { $0.role == .primary }) {
                    print("computer: approval card “\(card.title)”, allowed")
                    cards.insert(card.id)
                    chat.answer(card.id, action: allow.id, values: [:])
                }
            }
            return !chat.state.composer.streaming && reply.contains(expecting)
        }
        print("computer: reply: \(reply)")
        return (reply, cards.count)
    }

    /// The app signed in to the server of the run, with a galopin of its own and nothing connected.
    private func signedIn(opencode: String? = nil) async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["CEREA_API_SERVER"],
              let control = environment["CEREA_API_CONTROL"].flatMap(URL.init(string:)),
              let galopin = environment["CEREA_GALOPIN_BIN"], !galopin.isEmpty else {
            throw XCTSkip("run through scripts/real-server/run.mjs, with CEREA_GALOPIN_BIN")
        }
        self.control = control
        // As galopin writes paths.
        dir = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().path
            + "/cereacomputer-" + UUID().uuidString
        let fm = FileManager.default
        for sub in ["home/.opencode/bin", "chat", "shared", "node/bin"] {
            try fm.createDirectory(atPath: dir + "/" + sub, withIntermediateDirectories: true)
        }
        if let opencode {
            try fm.createSymbolicLink(atPath: dir + "/home/.opencode/bin/opencode", withDestinationPath: opencode)
        }
        // The folders connector needs no Node: a stand-in tree, as the app's has one.
        try Data("node".utf8).write(to: URL(fileURLWithPath: dir + "/node/bin/node"))
        try Data((Digest256.hex(of: Data("node".utf8)) + "\n24.0.0\n").utf8)
            .write(to: URL(fileURLWithPath: dir + "/node/.node-sha256"))
        let browse: @MainActor @Sendable (URL) -> Void = { url in
            let browser = Process()
            browser.executableURL = URL(fileURLWithPath: environment["CEREA_SIGNIN_BROWSER"] ?? "")
            browser.arguments = [url.absoluteString, "allow"]
            try? browser.run()
        }
        var base = environment
        base["HOME"] = dir + "/home"
        base["XDG_CONFIG_HOME"] = nil
        base["XDG_DATA_HOME"] = nil
        base["XDG_CACHE_HOME"] = nil
        base["XDG_STATE_HOME"] = nil
        var made = ComputerEnvironment(
            bundledGalopin: galopin, bundledNode: dir + "/node", supportDirectory: dir + "/support",
            homeDirectory: dir + "/home", processEnvironment: base, isMac: false, openBrowser: browse)
        made.toolDirectories = [dir + "/home/.opencode/bin"]
        computer = ComputerEngine(environment: made)
        var live = LiveEnvironment(directory: dir + "/chat", downloads: dir + "/chat/downloads",
                                   deviceName: "Test computer", preferences: MemoryPreferences(), openBrowser: browse)
        live.appName = "Cerea core test"
        chat = ChatEngine(environment: live)
        chat.computer = computer
        chat.submitServer(address)
        try await wait("signed in", 60) {
            chat.state.phase == .signedIn && chat.state.sidebar.phase == .loaded && !chat.state.composer.models.isEmpty
        }
        computer.refresh()
        try await wait("this computer is not connected") { computer.state.phase == .notConnected(existing: nil) }
    }

    private func end() {
        chat.suspend()
        computer.shutdown()
        try? FileManager.default.removeItem(atPath: dir)
    }

    /// Coding agents switched on, confirmed as the web interface does, and off again.
    func testCodingAgentsOnConfirmedAndOffAgainstARealServer() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let opencode = environment["CEREA_OPENCODE_BIN"], !opencode.isEmpty, environment["CEREA_AGENT_COMPUTER"] != nil
        else { throw XCTSkip("run through run.mjs --agent, with CEREA_GALOPIN_BIN and CEREA_OPENCODE_BIN") }
        let watchdog = Watchdog(name, seconds: 240)
        defer { watchdog.stop() }
        try await signedIn(opencode: opencode)
        defer { end() }
        let before = Set(try await listed("computers").compactMap { $0["id"] as? String })
        func mine() async throws -> [[String: Any]] {
            try await listed("computers").filter { !before.contains($0["id"] as? String ?? "") }
        }
        computer.connect()
        try await wait("connected and online", 45) { computer.state.phase == .connected(.running(online: true)) && !computer.state.busy }
        XCTAssertEqual(computer.state.coding.allowed, true)
        XCTAssertEqual(computer.state.coding.engines.first?.installed, true)
        let first = try await mine()
        let id = try XCTUnwrap(first.first?["id"] as? String)

        let code = dir + "/code"
        try FileManager.default.createDirectory(atPath: code, withIntermediateDirectories: true)
        var options = computer.state.coding.options
        XCTAssertFalse(options.anyFolder)
        options.folders = [code]
        options.terminals = false
        computer.enableAgents(options)
        // Servers from 0.105.0 take the app's word for it; an older one waits for the browser.
        try await wait("the server's word", 90) {
            [.waiting, .confirmed].contains(computer.state.coding.confirmation) && computer.state.coding.switching == nil && !computer.state.busy
        }
        var row = try await mine()
        XCTAssertEqual(row.count, 1, "the same computer: \(row)")
        XCTAssertEqual(row.first?["id"] as? String, id)
        let waits = computer.state.coding.confirmation == .waiting
        print("computer: \(waits ? "waits for the browser" : "confirmed by its code")")
        XCTAssertEqual(row.first?["pending"] as? Bool, waits)
        let policy = try String(contentsOfFile: dir + "/support/galopin/policy.json", encoding: .utf8)
        XCTAssertTrue(policy.contains("cereacomputer-") && policy.contains("\"denied\""), policy)

        if waits { try await ask("confirmComputer", ["id": id]) }
        computer.computerFeed()
        try await wait("the confirmation is noticed", 90) { computer.state.coding.confirmation == .confirmed }
        XCTAssertNil(computer.state.problem)

        computer.disableAgents()
        try await wait("off again", 90) {
            !computer.state.codingAgents && computer.state.coding.switching == nil && !computer.state.busy
                && computer.state.phase == .connected(.running(online: true))
        }
        try await wait("the server has shown it", 60) {
            (try? String(contentsOfFile: dir + "/support/this-computer.json", encoding: .utf8))?.contains("proving") == false
        }
        row = try await mine()
        XCTAssertEqual(row.count, 1, "no second computer is left: \(row)")
        XCTAssertEqual(row.first?["id"] as? String, id)
        XCTAssertEqual((row.first?["agents"] as? [String: Any])?["used"] as? Bool, false)
        XCTAssertNil(computer.state.problem)

        computer.disconnect()
        try await wait("disconnected") { computer.state.phase == .notConnected(existing: nil) && !computer.state.busy }
        try await wait("no galopin is left", 15) { galopins.isEmpty }
    }

    func testThisComputerAgainstARealServerAndGalopin() async throws {
        guard ProcessInfo.processInfo.environment["CEREA_API_CONTROL"] != nil else {
            throw XCTSkip("run through scripts/real-server/run.mjs, with CEREA_GALOPIN_BIN")
        }
        let watchdog = Watchdog(name, seconds: 180)
        defer { watchdog.stop() }
        try await signedIn()
        defer { end() }
        let folder = dir

        try await ask("manual")
        let before = Set(try await listed("computers").compactMap { $0["id"] as? String })

        computer.connect()
        try await wait("connected and online", 45) { computer.state.phase == .connected(.running(online: true)) }
        let added = try await listed("computers").filter { !before.contains($0["id"] as? String ?? "") }
        XCTAssertEqual(added.count, 1)
        XCTAssertEqual(added.first?["online"] as? Bool, true)
        let id = try XCTUnwrap(added.first?["id"] as? String)
        XCTAssertFalse(galopins.isEmpty, "a galopin of this support directory runs")

        let word = "quince" + UUID().uuidString.prefix(8).lowercased()
        let file = dir + "/shared/word.txt"
        try Data("The word is \(word).\n".utf8).write(to: URL(fileURLWithPath: file))
        computer.addFolder(dir + "/shared", write: false)
        try await wait("the folder is shared read only, and the switch is on") {
            computer.state.folders == [.init(path: folder + "/shared", write: false, missing: false)] && computer.state.foldersOn
        }
        let files = try await listed("connectors").filter {
            let place = $0["computer"] as? [String: Any]
            return place?["id"] as? String == id && place?["server"] as? String == "cerea-files"
        }
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(files.first?["enabled"] as? Bool, true)

        try await ask("echo", ["on": true])
        chat.open(nil)
        chat.selectModel("test-org/test-model")
        // Loaded first: the server doesn't load a computer's connector for a call to one of its tools.
        _ = try await turn("load_tools", ["connectors": ["cerea-files"]], saying: "Use my files", expecting: "read_text_file")
        let (read, _) = try await turn("read_text_file", ["path": file], saying: "What is the word?", expecting: word)
        XCTAssertTrue(read.hasPrefix("The tool returned: "), read)
        let (refused, cards) = try await turn("write_file", ["path": file, "content": "changed", "overwrite": true],
                                              saying: "Change the word", expecting: "does not allow changes")
        XCTAssertEqual(cards, 1, "a write asks first under manual approvals")
        XCTAssertTrue(refused.hasPrefix("The tool returned: "), refused)
        XCTAssertEqual(try String(contentsOfFile: file, encoding: .utf8), "The word is \(word).\n")
        try await ask("echo", ["on": false])

        computer.stop()
        try await wait("stopped") { computer.state.phase == .connected(.off) }
        try await wait("no galopin is left", 15) { galopins.isEmpty }
        computer.start()
        try await wait("online again", 45) { computer.state.phase == .connected(.running(online: true)) }
        let again = try await listed("computers").first { $0["id"] as? String == id }
        XCTAssertEqual(again?["online"] as? Bool, true)

        computer.disconnect()
        try await wait("disconnected") {
            computer.state.phase == .notConnected(existing: nil) && !computer.state.busy
        }
        XCTAssertNil(computer.state.problem)
        let after = try await listed("computers").compactMap { $0["id"] as? String }
        XCTAssertFalse(after.contains(id), "the server forgot this computer")
        try await wait("no galopin is left", 15) { galopins.isEmpty }

        // Connected once more, so that quit has something to stop.
        computer.connect()
        try await wait("connected again", 45) { computer.state.phase == .connected(.running(online: true)) }
        XCTAssertFalse(galopins.isEmpty)
        await computer.shutdownInBackground()
        try await wait("no galopin is left after quit", 5) { galopins.isEmpty }
    }
}
#endif
