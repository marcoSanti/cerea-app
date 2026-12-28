#if os(macOS) || os(Linux)
import XCTest
#if canImport(Glibc)
import Glibc
#endif
@testable import CereaCore

/// The server's side of one computer: the list, its connectors and the switches.
final class FakeComputers: @unchecked Sendable {
    private let lock = NSLock()
    var computers: [(id: String, name: String, machine: String)] = []
    /// Connectors on the computers: (computer, name on it, enabled, status).
    var connectors: [(computer: String, server: String, enabled: Bool, status: String)] = []
    var reauth = false
    /// The answer to a request for a pairing code; nil on a server that has none.
    var pairCode: String?
    var pairStatus = 200
    private var codesSeen = 0
    var codesAsked: Int { locked { codesSeen } }
    var noComputers = false
    /// What the list says about a computer's coding agents, by its id.
    var agents: [String: (pending: Bool, used: Bool, switchable: Bool)] = [:]
    /// Computers the list says are offline.
    var offline: Set<String> = []
    var computersStatus = 200
    var connectorsStatus = 200
    var patchStatus = 200
    var deleteStatus = 204
    var patchDelay = 0.0
    var deleteDelay = 0.0
    /// A removal takes effect and its answer is lost.
    var deleteLost = false
    private var deletesSeen = 0
    var deletesAsked: Int { locked { deletesSeen } }
    private var delayed = false
    var signInAddress = "https://id.example/authorize?x=1"
    private var patched: [String] = []
    private var deleted: [String] = []

    var patches: [String] { locked { patched } }
    var removed: [String] { locked { deleted } }
    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }
    func set(_ change: (FakeComputers) -> Void) { locked { change(self) } }

    private func json(_ value: Any, status: Int = 200) -> FakeCerea.Reply {
        .json(String(decoding: try! JSONSerialization.data(withJSONObject: value), as: UTF8.self), status: status)
    }

    private func connector(_ c: (computer: String, server: String, enabled: Bool, status: String)) -> [String: Any] {
        ["id": "local:\(c.computer):\(c.server)", "name": "\(c.server) · on it", "kind": "computer", "enabled": c.enabled,
         "status": c.status, "tools": [Any](),
         "computer": ["id": c.computer, "name": "it", "server": c.server, "position": 0, "transport": "stdio",
                      "description": "About \(c.server)", "state": "ready"] as [String: Any]]
    }

    func handle(_ r: FakeCerea.Request) -> FakeCerea.Reply? {
        // The first switch is refused, late.
        let late = locked { () -> TimeInterval in
            guard r.method == "PATCH", patchDelay > 0, !delayed else { return 0 }
            delayed = true
            return patchDelay
        }
        if late > 0 {
            Thread.sleep(forTimeInterval: late)
            var reply = json(["code": "reauth_required", "status": 401], status: 401)
            reply.headers.append("WWW-Authenticate: Bearer error=\"insufficient_user_authentication\", max_age=\"600\"")
            return reply
        }
        let slow = locked { () -> TimeInterval in
            guard r.method == "DELETE" else { return 0 }
            deletesSeen += 1
            return deleteDelay
        }
        if slow > 0 { Thread.sleep(forTimeInterval: slow) }
        return locked { answer(r) }
    }

    private func answer(_ r: FakeCerea.Request) -> FakeCerea.Reply? {
            switch (r.method, r.route) {
            case ("GET", "/computers"):
                if computersStatus != 200 { return json(["code": "nope", "status": computersStatus], status: computersStatus) }
                if noComputers { return json(["code": "not_found", "status": 404], status: 404) }
                let items = computers.map { c -> [String: Any] in
                    var item: [String: Any] = ["id": c.id, "name": c.name, "machineId": c.machine, "online": !offline.contains(c.id)]
                    if let a = agents[c.id] {
                        item["pending"] = a.pending
                        item["agents"] = ["used": a.used, "switchable": a.switchable]
                    }
                    return item
                }
                return json(["items": items, "nextCursor": NSNull()])
            case ("POST", "/computers/pairing-code"):
                codesSeen += 1
                if reauth {
                    var reply = json(["code": "reauth_required", "status": 401], status: 401)
                    reply.headers.append("WWW-Authenticate: Bearer error=\"insufficient_user_authentication\", max_age=\"600\"")
                    return reply
                }
                guard let pairCode else { return json(["code": "not_found", "status": 404], status: 404) }
                if pairStatus != 200 { return json(["code": "nope", "status": pairStatus], status: pairStatus) }
                return json(["code": pairCode, "expiresAt": "2030-01-01T00:00:00.000Z"])
            case ("DELETE", "/computers"):
                if deleteStatus != 204 { return json(["code": "nope", "status": deleteStatus], status: deleteStatus) }
                deleted.append(r.query["id"] ?? "")
                computers.removeAll { $0.id == r.query["id"] }
                if deleteLost { return json(["code": "nope", "status": 502], status: 502) }
                return FakeCerea.Reply(status: 204)
            case ("GET", "/connectors"):
                if connectorsStatus != 200 { return json(["code": "nope", "status": connectorsStatus], status: connectorsStatus) }
                return json(["items": connectors.map(connector), "nextCursor": NSNull()])
            case ("PATCH", "/connectors"):
                let body = (try? JSONSerialization.jsonObject(with: r.data)) as? [String: Any]
                let id = body?["id"] as? String ?? "", on = body?["enabled"] as? Bool ?? false
                if patchStatus != 200 { return json(["code": "nope", "status": patchStatus], status: patchStatus) }
                if on && reauth {
                    var reply = json(["code": "reauth_required", "status": 401], status: 401)
                    reply.headers.append("WWW-Authenticate: Bearer error=\"insufficient_user_authentication\", max_age=\"600\"")
                    return reply
                }
                guard let i = connectors.firstIndex(where: { "local:\($0.computer):\($0.server)" == id }) else {
                    return json(["code": "not_found", "status": 404], status: 404)
                }
                patched.append("\(connectors[i].server)=\(on)")
                connectors[i].enabled = on
                return json(connector(connectors[i]))
            case ("POST", "/connectors/sign-in"):
                return json(["authorizeUrl": signInAddress])
            default:
                return nil
            }
    }
}

/// The engine's measuring clock, moved by hand.
final class Uptime: @unchecked Sendable {
    private let lock = NSLock()
    private var seconds: TimeInterval = 1000
    var now: TimeInterval { lock.lock(); defer { lock.unlock() }; return seconds }
    func advance(_ by: TimeInterval) { lock.lock(); seconds += by; lock.unlock() }
}

final class SignedInAccountTests: XCTestCase {
    func testOnlyTwoKnownAddressesThatDifferCount() {
        XCTAssertTrue(SignedInAccount.differs("b@x.org", from: "a@x.org"))
        XCTAssertFalse(SignedInAccount.differs("A@X.org", from: "a@x.org"))
        XCTAssertFalse(SignedInAccount.differs(nil, from: "a@x.org"))
        XCTAssertFalse(SignedInAccount.differs("b@x.org", from: nil))
        XCTAssertEqual(SignedInAccount.email(userinfo: ["email": "a@x.org"]), "a@x.org")
        XCTAssertNil(SignedInAccount.email(userinfo: ["email": "a@x.org", "email_verified": false]))
        XCTAssertNil(SignedInAccount.safe("http://id.example/u"))
    }
}

@MainActor
final class ComputerEngineTests: APITestCase {
    static let machine = "0123456789abcdef0123456789abcdef"
    var server = FakeComputers()
    var opened: [URL] = []
    var engines: [ComputerEngine] = []
    var others: [Process] = []
    var orphaned: [Int32] = []
    var uptime = Uptime()

    var home: String { dir + "/home" }
    var support: String { dir + "/support" }
    var own: String { support + "/galopin" }
    var defaultDirectory: String { home + "/.config/galopin" }
    var profile: String { home + "/.config/Cerea/profiles/0123456789ab/galopin" }
    var origin: String { "http://127.0.0.1:\(fake.port)" }

    override func setUp() async throws {
        try await super.setUp()
        server = FakeComputers()
        opened = []; engines = []; others = []; orphaned = []
        uptime = Uptime()
        let server = server
        server.set {
            $0.computers = [("c1", "Laptop", Self.machine)]
            $0.connectors = [("c1", "cerea-files", false, "ready"), ("c1", "cerea-playwright", false, "ready"),
                             ("c1", "notes", false, "needs_sign_in")]
        }
        routes { server.handle($0) }
        fake.set {
            $0.revision = 2
            $0.meExtra = #"{"user":{"id":"u1","name":"Ada"},"features":{"localConnectors":true}}"#
        }
        try rereadDiscovery()
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: dir + "/node/bin", withIntermediateDirectories: true)
        try write("node", to: dir + "/node/bin/node")
        try write(Digest256.hex(of: Data("node".utf8)) + "\n24.0.0\n", to: dir + "/node/.node-sha256")
        try write(credentials(origin), to: dir + "/creds.json")
        try write(#"{"cerea_origin":"\#(origin)","issuer":"https://id.example/realm","engine":"opencode","bill_to_default":true,"refresh_token":"a"}"#,
                  to: dir + "/agentcreds.json")
        try write(script, to: dir + "/galopin", mode: 0o700)
        authorize("https://id.example/a?redirect_uri=http%3A%2F%2F127.0.0.1%3A9%2Fcallback&state=s3cret")
    }

    /// A session keeps what discovery said, so another is made to read it again.
    func rereadDiscovery() throws {
        let clock = clock
        session = try SignInSession(server: fake.address, store: TokenStore(directory: dir + "/sign-in"),
                                    now: { clock.now }, sleep: { clock.sleep($0) })
        client = CereaClient(session: session)
    }

    override func tearDown() async throws {
        engines.forEach { $0.shutdown() }
        others.forEach { kill($0.processIdentifier, SIGKILL) }
        for pid in runs + orphaned { kill(pid, SIGKILL) }
        try await super.tearDown()
    }

    var script: String {
        """
        #!/bin/sh
        D="\(dir)"
        creds=""; prev=""
        for a in "$@"; do [ "$prev" = "--creds" ] && creds="$a"; prev="$a"; done
        at=$(dirname "$creds")
        case "$1" in
        version) echo 1.2.3 ;;
        service)
          [ -f $D/servicefails ] && { echo "error: launchctl failed"; exit 1; }
          rm -f "${HOME:?}/Library/LaunchAgents/org.cerea.galopin.plist"; echo uninstalled >> $D/uninstalled ;;
        launch)
          echo "$PWD|$*" > $D/launched ;;
        engine)
          [ -f $D/stubborn ] && trap '' TERM
          echo $$ >> $D/installs
          echo "Installing $3 (this can take a few minutes)…"
          while [ -f $D/slowengine ]; do sleep 0.05; done
          [ -f $D/nouv ] && { echo "error: Mistral Vibe needs uv, which was not found"; exit 1; }
          own=$(dirname "$0")
          [ -f $D/noinstall ] && exit 0
          if [ "$3" = goose ]; then mkdir -p "$own/galopin-goose"; echo x > "$own/galopin-goose/goose"
          else mkdir -p "$own/galopin-vibe/venv/bin"; echo x > "$own/galopin-vibe/venv/bin/python"; fi
          echo "Installed $3 1.0." ;;
        enroll)
          echo "$*" >> $D/enrolls
          cat $D/authorize
          while [ ! -f $D/signed ]; do sleep 0.05; done
          [ -f $D/nosave ] && exit 0
          [ -f $D/enrollfails ] && { echo "error: model discovery failed"; exit 1; }
          mkdir -p "$at"
          case "$*" in
          *--connectors-only*)
            if [ -f "$creds" ]; then echo ffffffffffffffffffffffffffffffff > "$at/machine-id"; else echo \(Self.machine) > "$at/machine-id"; fi
            cp $D/creds.json "$creds" ;;
          *)
            [ -f "$at/machine-id" ] || echo \(Self.machine) > "$at/machine-id"
            cp $D/agentcreds.json "$creds"
            own=""
            case "$*" in *--allow-opencode-provider*) own="$own,\\"allowEngineProviders\\":true" ;; esac
            case "$*" in *--no-vibe-search*) own="$own,\\"noVibeSearch\\":true" ;; esac
            echo "{\\"terminal\\":\\"allowed\\",\\"files\\":\\"read\\",\\"fileWrite\\":\\"denied\\",\\"workspaceRoots\\":[\\"/agreed\\"]$own}" > "$at/policy.json" ;;
          esac
          while [ -f $D/linger ]; do sleep 0.05; done ;;
        run)
          [ -f $D/locked ] && { echo "error: another galopin is already running with this pairing. Stop it first"; exit 1; }
          exec 9>>"$creds.running"
          perl -e 'open(F, ">&=9"); exit(flock(F, 6) ? 0 : 1)' || { echo "error: another galopin is already running with this pairing (PID $(cat "$creds.running"))"; exit 1; }
          echo $$ > "$creds.running"
          echo $$ >> $D/runs
          echo "$*|$GALOPIN_PAIR_CODE" >> $D/codes
          echo "paired as \(Self.machine) token=abc123"
          [ -f $D/norefresh ] && echo "galopin: warning: model refresh skipped: discovery failed"
          [ -f $D/nolink ] || echo "link: connected (device c1, status active)"
          trap 'exit 0' TERM
          while :; do
            [ -f $D/revoke ] && { rm $D/revoke; echo \(Self.machine) > "$at/revoked"; exit 78; }
            [ -f $D/exit78 ] && { rm $D/exit78; exit 78; }
            sleep 0.1 9>&-
          done ;;
        files)
          list="$at/files.json"
          case "$2" in
          list)
            out=""
            [ -f "$list" ] && while IFS='|' read -r p w; do out="$out${out:+,}{\\"path\\":\\"$p\\",\\"write\\":$w,\\"missing\\":false,\\"kind\\":\\"folder\\"}"; done < "$list"
            echo "{\\"folders\\":[$out${out:+,}{\\"path\\":\\"/ws\\",\\"write\\":true,\\"kind\\":\\"workspace\\"}]}" ;;
          add) [ "$5" = /nope ] && { echo "error: no such folder"; exit 1; }
               grep -q "^$5|" "$list" && [ "$6" != --write ] && exit 0
               w=false; [ "$6" = --write ] && w=true; echo "$5|$w" >> "$list" ;;
          set) w=false; [ "$6" = --write ] && w=true; grep -v "^$5|" "$list" > "$list.n"; echo "$5|$w" >> "$list.n"; mv "$list.n" "$list" ;;
          remove) grep -v "^$5|" "$list" > "$list.n"; mv "$list.n" "$list" ;;
          esac ;;
        esac
        """
    }

    func write(_ text: String, to path: String, mode: Int = 0o600) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
    }

    func read(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }
    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
    func authorize(_ url: String) { try? write("authorize-url: \(url)\n", to: dir + "/authorize") }
    func credentials(_ cerea: String, mode: String = "connectors") -> String {
        #"{"cerea_origin":"\#(cerea)","issuer":"https://id.example/realm","mode":"\#(mode)","refresh_token":"r"}"#
    }
    var runs: [Int32] { read(dir + "/runs").split(separator: "\n").compactMap { Int32($0) } }
    var alive: [Int32] { runs.filter { kill($0, 0) == 0 } }
    var enrolls: [String] { read(dir + "/enrolls").split(separator: "\n").map(String.init) }

    /// `signsIn`: the sign-in in the browser is made at once.
    func environment(signsIn: Bool = true) -> ComputerEnvironment {
        let signed = dir + "/signed"
        var env = ComputerEnvironment(
            bundledGalopin: dir + "/galopin", bundledNode: dir + "/node", supportDirectory: support, homeDirectory: home,
            processEnvironment: ["PATH": "/usr/bin:/bin", "HOME": home], isMac: false,
            openBrowser: { [weak self] url in
                self?.opened.append(url)
                if signsIn { FileManager.default.createFile(atPath: signed, contents: Data()) }
            })
        let (address, origin) = (fake.address.absoluteString, origin)
        env.findServer = { _ in Pairing.Server(address: address, origin: origin, identityProvider: "https://id.example") }
        let uptime = uptime
        env.pacing = Pacing(now: { Date() }, sleep: { try await Task.sleep(nanoseconds: UInt64(min($0, 0.02) * 1e9)) },
                            random: { 0 }, uptime: { uptime.now })
        env.appExecutable = ComputerEnvironment.ps().first { $0.pid == getpid() }?.command ?? ""
        env.supervision = .init(quickExit: 1, retryBase: 0.05, stopGrace: 2)
        env.settle = 0.2
        env.signedInEmail = { _ in nil }
        return env
    }

    func engine(_ env: ComputerEnvironment? = nil, key: String = "s\nu1") -> ComputerEngine {
        let engine = ComputerEngine(environment: env ?? environment())
        engines.append(engine)
        engine.setAccount(ComputerAccount(client: client, key: key))
        return engine
    }

    func until(_ what: String = "", file: StaticString = #filePath, line: UInt = #line,
                       _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(15)
        while Date() < end {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("timed out \(what): \(engines.last.map { "\($0.state)" } ?? "")", file: file, line: line)
    }

    let online = ComputerState.Phase.connected(.running(online: true))

    func connected(_ env: ComputerEnvironment? = nil) async -> ComputerEngine {
        let e = engine(env)
        await until("not connected") { e.state.phase == .notConnected(existing: nil) }
        e.connect()
        await until("online") { e.state.phase == online && !e.state.busy }
        // It counts as running a moment before its script notes its number.
        await until("noted") { !runs.isEmpty }
        return e
    }

    /// A galopin of another app, holding the pairing in `directory`.
    func other(_ directory: String, binary: String? = nil) async throws -> Process {
        try write(script, to: dir + "/other/galopin", mode: 0o700)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: binary ?? dir + "/other/galopin")
        p.arguments = ["run", "--creds", directory + "/credentials.json"]
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        others.append(p)
        await until("the other galopin") { InstanceLock.holder(credentialsFile: directory + "/credentials.json") != nil }
        await until { runs.contains(p.processIdentifier) }
        return p
    }

    /// A galopin whose starter has ended, as one an app left behind. Returns its process id.
    func orphan(_ binary: String, _ directory: String) async throws -> Int32 {
        let file = directory + "/credentials.json"
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", #""$0" run --creds "$1" >/dev/null 2>&1 &"#, binary, file]
        shell.environment = ["HOME": home, "PATH": "/usr/bin:/bin"]
        // Not waited for: what it leaves behind holds the descriptor Foundation watches.
        try shell.run()
        let starter = shell.processIdentifier
        var found: Int32?
        await until("the orphan") {
            guard let pid = InstanceLock.holder(credentialsFile: file)?.pid,
                  let row = ComputerEnvironment.ps().first(where: { $0.pid == pid }), row.ppid != starter else { return false }
            found = pid
            return true
        }
        let pid = try XCTUnwrap(found)
        orphaned.append(pid)
        return pid
    }

    /// Gone, or ended and not yet collected by whoever got it.
    func ended(_ pid: Int32) -> Bool {
        !ComputerEnvironment.ps().contains { $0.pid == pid && !$0.command.contains("<defunct>") }
    }

    /// The feed says something changed: the engine reads the server again.
    func look(_ e: ComputerEngine) async throws {
        e.computerFeed()
        try await Task.sleep(nanoseconds: 100_000_000)
    }

    // MARK: Pairing

    func testPairingOpensTheBrowserRunsGalopinAndKeepsSecretsOutOfTheLog() async throws {
        let e = await connected()
        XCTAssertEqual(opened.count, 1)
        XCTAssertEqual(enrolls.count, 1)
        for flag in ["--connectors-only", "--loopback", "--creds \(own)/credentials.json"] {
            XCTAssertTrue(enrolls[0].contains(flag), enrolls[0])
        }
        XCTAssertEqual(e.state.name, "Laptop")
        XCTAssertEqual(e.state.version, "1.2.3")
        XCTAssertFalse(e.state.codingAgents)
        XCTAssertEqual(e.state.connectors.map(\.name), ["notes"])
        XCTAssertEqual(e.state.connectors.first?.status, .signInNeeded)
        XCTAssertEqual(alive.count, 1)
        await until { e.state.log.contains { $0.contains("paired as") } }
        let log = e.state.log.joined(separator: "\n")
        for secret in [Self.machine, "s3cret", "abc123"] { XCTAssertFalse(log.contains(secret), log) }
        let choices = read(support + "/this-computer.json")
        XCTAssertFalse(choices.contains(Self.machine) || choices.contains("refresh"), choices)
        let mode = try FileManager.default.attributesOfItem(atPath: support + "/this-computer.json")[.posixPermissions]
        XCTAssertEqual((mode as? NSNumber)?.intValue, 0o600)

        // Quit and start again: galopin starts by itself, and stays off when switched off.
        e.shutdown()
        XCTAssertEqual(alive, [])
        let again = engine()
        await until { again.state.phase == online }
        again.stop()
        await until { alive.isEmpty }
        XCTAssertEqual(again.state.phase, .connected(.off))
        again.shutdown()
        let third = engine()
        await until { third.state.phase == .connected(.off) && !third.state.busy }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(alive, [])
        third.start()
        await until { third.state.phase == online }
    }

    func testASignInAddressElsewhereIsNotOpened() async throws {
        authorize("https://evil.example/a?redirect_uri=http%3A%2F%2F127.0.0.1%3A9%2Fcallback")
        let e = engine()
        await until { e.state.phase == .notConnected(existing: nil) }
        e.connect()
        await until { e.state.problem != nil && !e.state.busy }
        XCTAssertEqual(e.state.problem, .pairingFailed("The sign-in address was not on this server's sign-in provider."))
        XCTAssertEqual(e.state.phase, .notConnected(existing: nil))
        XCTAssertEqual(opened, [])
    }

    func testStopDuringPairing() async throws {
        let e = engine(environment(signsIn: false))
        await until { e.state.phase == .notConnected(existing: nil) }
        e.connect()
        await until { e.state.phase == .signingIn && !opened.isEmpty }
        e.stop()
        await until { e.state.phase == .notConnected(existing: nil) && !e.state.busy }
        XCTAssertNil(e.state.problem)
        FileManager.default.createFile(atPath: dir + "/signed", contents: Data())
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(exists(own + "/credentials.json"))
        XCTAssertEqual(runs, [])
        // And it can be asked again.
        e.connect()
        await until { e.state.phase == online }
    }

    // MARK: Other pairings

    func testTakingOverWhileItsGalopinRuns() async throws {
        try write(credentials(origin, mode: "agent"), to: defaultDirectory + "/credentials.json")
        try write(Self.machine, to: defaultDirectory + "/machine-id")
        let running = try await other(defaultDirectory)
        let e = engine()
        await until {
            guard case .notConnected(let found?) = e.state.phase else { return false }
            return found.codingAgents && found.inUse
        }
        XCTAssertEqual(alive.count, 1, "nothing is touched before the user's yes")
        e.takeOver(stopOther: false)
        await until { e.state.phase == .connected(.heldByAnother(pid: running.processIdentifier)) && !e.state.busy }
        XCTAssertTrue(running.isRunning)
        e.takeOver(stopOther: true)
        await until { e.state.phase == online && !e.state.busy }
        XCTAssertFalse(running.isRunning)
        XCTAssertTrue(e.state.codingAgents)
        XCTAssertEqual(enrolls, [])
        XCTAssertFalse(exists(own + "/credentials.json"))
        // The process counts as running a moment before its script notes its number.
        await until { alive.count == 1 }

        // The choice is kept, and disconnect sets the pairing aside where it is.
        e.shutdown()
        let again = engine()
        await until { again.state.phase == online }
        again.disconnect()
        await until { !again.state.busy && again.state.phase == .notConnected(existing: nil) }
        XCTAssertEqual(server.removed, ["c1"])
        XCTAssertFalse(exists(defaultDirectory + "/credentials.json"))
        let kept = try FileManager.default.contentsOfDirectory(atPath: defaultDirectory)
        XCTAssertEqual(kept.filter { $0.hasPrefix("credentials.json.unpaired-") }.count, 1, "\(kept)")
        XCTAssertEqual(alive, [])
    }

    func testAProcessThatChangedIsNotEnded() async throws {
        try write(credentials(origin), to: profile + "/credentials.json")
        try write(Self.machine, to: profile + "/machine-id")
        let running = try await other(profile)
        var env = environment()
        let looks = Counter()
        env.processes = {
            var rows = ComputerEnvironment.ps()
            // The second look finds another process under that number.
            if looks.next() > 1 {
                for i in rows.indices { rows[i].started = "Thu Jan 1 00:00:00 1970" }
            }
            return rows
        }
        let e = engine(env)
        await until { e.state.phase == .notConnected(existing: .init(codingAgents: false, inUse: true)) }
        e.takeOver(stopOther: true)
        await until { e.state.phase == .connected(.heldByAnother(pid: running.processIdentifier)) && !e.state.busy }
        XCTAssertGreaterThan(looks.value, 1)
        XCTAssertTrue(running.isRunning)
        XCTAssertEqual(e.state.problem, .takeOverFailed("The other app could not be stopped. Quit it, then try again."))
    }

    func testAnotherServersPairingIsLeftAlone() async throws {
        let theirs = credentials("https://other.example")
        try write(theirs, to: defaultDirectory + "/credentials.json")
        try write(theirs, to: own + "/credentials.json")
        let e = await connected()
        XCTAssertEqual(read(defaultDirectory + "/credentials.json"), theirs)
        XCTAssertEqual(read(own + "/credentials.json"), theirs)
        XCTAssertFalse(enrolls[0].contains("--creds \(own)/credentials.json"), enrolls[0])
        XCTAssertFalse(enrolls[0].contains("--yes"))
        e.disconnect()
        await until { !e.state.busy && e.state.phase == .notConnected(existing: nil) }
        XCTAssertEqual(read(own + "/credentials.json"), theirs)
        XCTAssertEqual(read(defaultDirectory + "/credentials.json"), theirs)
    }

    func testDisconnectFindsTheComputerByItsMachineID() async throws {
        server.set { $0.computers.insert(("c0", "Laptop", "f".padding(toLength: 32, withPad: "f", startingAt: 0)), at: 0) }
        let e = await connected()
        e.disconnect()
        await until { !e.state.busy && e.state.phase == .notConnected(existing: nil) }
        XCTAssertEqual(server.removed, ["c1"])
        XCTAssertFalse(exists(own + "/credentials.json"))
        XCTAssertEqual(alive, [])
    }

    // MARK: Folders and connectors

    func testTheFirstFolderTurnsSharedFoldersOnAfterARecentSignIn() async throws {
        server.set { $0.reauth = true }
        let e = await connected()
        XCTAssertFalse(e.state.foldersOn)
        e.addFolder("/data", write: false)
        await until { e.state.problem == .signInAgain && !e.state.busy }
        XCTAssertNotNil(e.reauthentication)
        XCTAssertEqual(e.state.folders, [.init(path: "/data", write: false, missing: false)])
        XCTAssertFalse(e.state.foldersOn)
        server.set { $0.reauth = false }
        e.signedInAgain()
        await until { e.state.foldersOn }
        XCTAssertNil(e.state.problem)
        XCTAssertEqual(server.patches, ["cerea-files=true"])

        e.setFolder("/data", write: true)
        await until { e.state.folders == [.init(path: "/data", write: true, missing: false)] && !e.state.busy }
        e.addFolder("/nope", write: false)
        await until { e.state.problem == .folder("no such folder") && !e.state.busy }
        e.dismissProblem()

        // Switched off by the user: another folder leaves it off.
        e.setFoldersOn(false)
        await until { !e.state.foldersOn }
        e.addFolder("/more", write: true)
        await until { e.state.folders.count == 2 && !e.state.busy }
        e.removeFolder("/data")
        await until { e.state.folders.map(\.path) == ["/more"] && !e.state.busy }
        XCTAssertFalse(e.state.foldersOn)
        XCTAssertEqual(server.patches, ["cerea-files=true", "cerea-files=false"])
    }

    func testConnectorsAreSwitchedAndSignedIn() async throws {
        let e = await connected()
        let id = "local:c1:notes"
        e.setConnector(id, enabled: true)
        await until { e.state.connectors.first?.enabled == true && e.state.connectors.first?.changing == false }

        server.set { $0.signInAddress = "http://evil.example/a" }
        e.signInConnector(id)
        await until { e.state.problem != nil }
        XCTAssertEqual(opened.count, 1, "only the pairing's")

        server.set { $0.signInAddress = "https://id.example/connector" }
        e.signInConnector(id)
        XCTAssertEqual(e.state.connectors.first?.status, .signingIn)
        await until { opened.count == 2 }
        server.set { $0.connectors[2].status = "ready" }
        e.computerFeed()
        await until { e.state.connectors.first?.status == .ready }

        let path = try XCTUnwrap(e.connectorsFile())
        XCTAssertEqual(path, own + "/mcp.json")
        XCTAssertEqual(read(path), "{\"mcpServers\":{}}\n")
        let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
        try write("{\"mine\":1}", to: path)
        XCTAssertEqual(e.connectorsFile(), path)
        XCTAssertEqual(read(path), "{\"mine\":1}")
    }

    // MARK: Server and account

    func testAServerWithoutItOrAUserWithoutTheRight() async throws {
        fake.set { $0.revision = 1 }
        let old = engine()
        await until { old.state.phase == .notAllowed && !old.state.busy }
        XCTAssertNil(old.state.problem)
        old.shutdown()

        fake.set {
            $0.revision = 2
            $0.meExtra = #"{"features":{"localConnectors":false}}"#
        }
        try rereadDiscovery()
        let none = engine()
        await until { none.state.phase == .notAllowed }
        none.connect()
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(enrolls, [])
    }

    func testSignOutStopsGalopinAndAnotherAccountDoesNotGetIt() async throws {
        let e = await connected()
        let first = read(own + "/credentials.json")
        e.setAccount(nil)
        XCTAssertEqual(e.state.phase, .checking)
        XCTAssertEqual(e.state.log, [])
        await until("signed out") { alive.isEmpty }

        e.setAccount(ComputerAccount(client: client, key: "s\nu2"))
        await until { e.state.phase == .notConnected(existing: nil) && !e.state.busy }
        XCTAssertEqual(alive, [])
        e.connect()
        await until { e.state.phase == online && !e.state.busy }
        XCTAssertEqual(read(own + "/credentials.json"), first)
        await until("its galopin runs") { alive.count == 1 }

        // Back to the first: its own pairing again, and only its galopin.
        e.setAccount(ComputerAccount(client: client, key: "s\nu1"))
        await until { e.state.phase == online && !e.state.busy }
        await until { alive.count == 1 }
        XCTAssertEqual(enrolls.count, 2)
    }

    private final class Preferences: LivePreferences {
        var values: [String: String] = [:]
        func string(_ key: String) -> String? { values[key] }
        func set(_ value: String?, forKey key: String) { values[key] = value }
    }

    func testTheChatEngineSaysWhoIsSignedInAndSignOutStopsGalopin() async throws {
        let preferences = Preferences()
        preferences.values = ["server": fake.address.absoluteString, "signedIn": "1"]
        let chat = ChatEngine(environment: LiveEnvironment(directory: dir, downloads: dir + "/downloads", deviceName: "Laptop",
                                                           preferences: preferences) { _ in })
        let computer = ComputerEngine(environment: environment())
        engines.append(computer)
        chat.computer = computer
        chat.start()
        await until("signed in") { computer.state.phase == .notConnected(existing: nil) }
        computer.connect()
        await until { computer.state.phase == online && !computer.state.busy }
        chat.signOut()
        XCTAssertEqual(computer.state.phase, .checking)
        await until { alive.isEmpty }
        chat.suspend()
    }

    func testWithoutGalopinInsideItIsUnavailable() async throws {
        var env = environment()
        env.bundledGalopin = nil
        let e = engine(env)
        await until { e.state.phase == .unavailable }
    }

    func testTheFeedTellsOfComputersAndConnectors() async throws {
        routes { request in
            guard request.route == "/events" else { return nil }
            return eventStream { out in
                out.write(frame("computer", #"{"computerId":"c1"}"#))
                out.write(frame("connector", #"{"connectorId":"k","change":"changed"}"#))
                out.waitForHangUp()
            }
        }
        var seen: [FeedEvent] = []
        for await update in FeedFollower(client: client).updates() {
            seen.append(update.event)
            if seen.count == 2 { break }
        }
        XCTAssertEqual(seen, [.computer(id: "c1"), .connector(id: "k")])
    }

    func testTheLogKeepsNoSecretsAndStaysShort() {
        let log = ComputerLog {}
        log.add("authorize-url: https://id.example/a?state=1")
        log.add("GET https://c.example/x?code=2 Bearer abc cerea_rt_zzz {\"refresh_token\":\"qq\"} 6f1c2a9b0d3e4f5a6b7c8d9e")
        XCTAssertEqual(log.lines[0], "authorize-url: [hidden]")
        for secret in ["code=2", "abc", "zzz", "qq", "6f1c2a9b"] { XCTAssertFalse(log.lines[1].contains(secret), log.lines[1]) }
        for i in 0..<300 { log.add("line \(i)") }
        XCTAssertEqual(log.lines.count, 200)
    }

    // MARK: What a pairing leaves behind

    func setAsideDirectories(_ name: String = "galopin") -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: support)) ?? [])
            .filter { $0.hasPrefix(name + ".unpaired-") }.map { support + "/" + $0 }
    }

    func disconnected(_ e: ComputerEngine) async {
        e.disconnect()
        await until("disconnected") { !e.state.busy && e.state.phase == .notConnected(existing: nil) }
    }

    func testDisconnectSetsTheWholeDirectoryAsideSoNobodyInheritsIt() async throws {
        let e = await connected()
        e.addFolder("/data", write: true)
        await until { e.state.folders.count == 1 && !e.state.busy }
        try write("{\"mine\":1}", to: own + "/mcp.json")
        await disconnected(e)
        XCTAssertFalse(exists(own))
        let kept = try XCTUnwrap(setAsideDirectories().first)
        XCTAssertEqual(read(kept + "/mcp.json"), "{\"mine\":1}")

        server.set { $0.computers = [("c1", "Laptop", Self.machine)] }
        e.setAccount(ComputerAccount(client: client, key: "s\nu2"))
        await until { e.state.phase == .notConnected(existing: nil) && !e.state.busy }
        e.connect()
        await until { e.state.phase == online && !e.state.busy }
        XCTAssertEqual(e.state.folders, [])
        XCTAssertFalse(exists(own + "/mcp.json"))
    }

    func testFilesOfAnotherAccountAreNotReused() async throws {
        let first = engine()
        await until { first.state.phase == .notConnected(existing: nil) }
        XCTAssertEqual(first.connectorsFile(), own + "/mcp.json")
        XCTAssertEqual(first.connectorsFile(), own + "/mcp.json", "its own again")
        first.shutdown()

        let second = engine(key: "s\nu2")
        await until { second.state.phase == .notConnected(existing: nil) }
        XCTAssertNotEqual(second.connectorsFile(), own + "/mcp.json")
        second.connect()
        await until { second.state.phase == online && !second.state.busy }
        XCTAssertFalse(enrolls[0].contains("--creds \(own)/credentials.json"), enrolls[0])
    }

    func testSharedFoldersOfUnknownOwnerAreNotReused() async throws {
        try write("{}", to: own + "/files.json")
        _ = await connected()
        XCTAssertFalse(enrolls[0].contains("--creds \(own)/credentials.json"), enrolls[0])
    }

    // MARK: Another account's pairing

    func otherPairing() throws {
        try write(credentials(origin), to: defaultDirectory + "/credentials.json")
        try write(Self.machine, to: defaultDirectory + "/machine-id")
    }

    let offered = ComputerState.Phase.notConnected(existing: .init(codingAgents: false, inUse: false))

    func testAnotherAccountsPairingIsNotOffered() async throws {
        try otherPairing()
        server.set { $0.computers = [] }
        let e = engine()
        await until { e.state.phase == .notConnected(existing: nil) && !e.state.busy }
    }

    func testNothingIsOfferedUntilTheServerSaysWhoseItIs() async throws {
        try otherPairing()
        server.set { $0.computersStatus = 503 }
        let e = engine()
        await until { e.state.phase == .notConnected(existing: nil) && !e.state.busy }
        server.set { $0.computersStatus = 200 }
        e.refresh()
        await until { e.state.phase == offered }
    }

    func testTakingOverChecksTheAccountAgain() async throws {
        try otherPairing()
        let e = engine()
        await until { e.state.phase == offered && !e.state.busy }
        server.set { $0.computers = [] }
        e.takeOver(stopOther: false)
        await until { e.state.problem == .otherAccount && !e.state.busy }
        XCTAssertEqual(e.state.phase, .notConnected(existing: nil))
        XCTAssertEqual(runs, [])
    }

    func testATakenOverPairingTheServerDoesNotListIsLetGo() async throws {
        try otherPairing()
        let e = engine()
        await until { e.state.phase == offered && !e.state.busy }
        e.takeOver(stopOther: false)
        await until { e.state.phase == online && !e.state.busy }
        let listed = server.computers
        server.set { $0.computers = [] }
        // Quick answers count once.
        for _ in 0..<4 { try await look(e) }
        XCTAssertNil(e.state.problem)
        uptime.advance(61)
        try await look(e)
        // One that lists it starts the count again.
        server.set { $0.computers = listed }
        try await look(e)
        server.set { $0.computers = [] }
        for _ in 0..<2 {
            try await look(e)
            uptime.advance(61)
        }
        XCTAssertNil(e.state.problem)
        try await look(e)
        await until { e.state.problem == .otherAccount }
        XCTAssertEqual(e.state.phase, .notConnected(existing: nil))
        await until { alive.isEmpty }
        XCTAssertTrue(exists(defaultDirectory + "/credentials.json"))
    }

    // MARK: A galopin that holds the pairing

    func testTheAppsOwnGalopinLeftRunningIsEnded() async throws {
        let e = await connected()
        e.shutdown()
        let left = try await orphan(support + "/bin/galopin", own)
        let again = engine()
        await until { again.state.phase == online && !again.state.busy }
        await until { ended(left) }
        // A container without an init keeps `left` as a zombie, which still answers to signal 0.
        await until("ours") { alive.filter { $0 != left }.count == 1 }
    }

    func testTheGalopinOfALiveSecondCopyIsLeftRunning() async throws {
        let e = await connected()
        e.shutdown()
        // Its parent runs: this process, taken as the app.
        let second = try await other(own, binary: support + "/bin/galopin")
        let again = engine()
        await until { again.state.phase == .connected(.heldByAnother(pid: second.processIdentifier)) && !again.state.busy }
        XCTAssertTrue(second.isRunning)
    }

    func testOnlyAnOrphanIsOne() {
        func row(_ pid: Int32, _ parent: Int32, _ command: String) -> ProcessScan.Row {
            ProcessScan.Row(pid: pid, ppid: parent, uid: 1, started: nil, command: command)
        }
        let child = row(10, 5, "galopin run")
        for (parent, linux) in [("/x/Cerea", false), ("/x/Cerea -flag", false), ("/usr/lib/systemd/systemd --user", true)] {
            let rows = [row(5, 1, parent), child]
            XCTAssertEqual(ComputerEngine.isOrphan(child, among: rows, app: "/x/Cerea", isMac: false), linux, parent)
            // A Mac gives orphans to 1 only: another copy elsewhere is a parent that lives.
            XCTAssertFalse(ComputerEngine.isOrphan(child, among: rows, app: "/y/Cerea", isMac: true))
        }
        XCTAssertTrue(ComputerEngine.isOrphan(row(10, 1, "galopin run"), among: [], app: "/x/Cerea", isMac: true))
    }

    func testOrphansAreEndedAtLaunchWhoeverIsSignedIn() async throws {
        let e = await connected()
        e.shutdown()
        let left = try await orphan(support + "/bin/galopin", own)
        engines.append(ComputerEngine(environment: environment()))
        await until("signed out") { ended(left) }

        let next = try await orphan(support + "/bin/galopin", own)
        _ = engine(key: "s\nu2")
        await until("another account") { ended(next) }
    }

    func testAnotherHolderOfTheAppsPairingIsStoppedOnlyWhenAsked() async throws {
        let e = await connected()
        e.shutdown()
        let holder = try await other(own)
        let again = engine()
        await until { again.state.phase == .connected(.heldByAnother(pid: holder.processIdentifier)) && !again.state.busy }
        XCTAssertTrue(holder.isRunning)
        again.takeOver(stopOther: true)
        await until { again.state.phase == online && !again.state.busy }
        XCTAssertFalse(holder.isRunning)
    }

    func testALockRefusalWithoutAPIDIsRecognised() async throws {
        try write("", to: dir + "/locked")
        let e = engine()
        await until { e.state.phase == .notConnected(existing: nil) }
        e.connect()
        await until { e.state.phase == .connected(.heldByAnother(pid: nil)) && !e.state.busy }
    }

    // MARK: Removed computers

    func removedThenPairedAnew(_ marker: String) async throws {
        let e = await connected()
        try write("{\"mine\":1}", to: own + "/mcp.json")
        try write("", to: dir + "/" + marker)
        await until("removed") { e.state.problem == .removed }
        XCTAssertEqual(e.state.phase, .notConnected(existing: nil))
        XCTAssertFalse(exists(own + "/credentials.json"))
        XCTAssertFalse(exists(own + "/revoked"))
        XCTAssertEqual(read(own + "/mcp.json"), "{\"mine\":1}")
        XCTAssertEqual(setAsideDirectories(), [])
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(runs.count, 1, "not restarted")
        e.connect()
        await until { e.state.phase == online && !e.state.busy }
        XCTAssertNil(e.state.problem)
        XCTAssertEqual(enrolls.count, 2)
    }

    func testARevokedComputerIsNotConnected() async throws { try await removedThenPairedAnew("revoke") }

    func testExit78AloneMeansRemoved() async throws { try await removedThenPairedAnew("exit78") }

    func testAComputerRevokedWhileTheAppWasOffIsFound() async throws {
        let e = await connected()
        e.shutdown()
        try write(Self.machine, to: own + "/revoked")
        let again = engine()
        await until { again.state.problem == .removed && !again.state.busy }
        XCTAssertEqual(again.state.phase, .notConnected(existing: nil))
        XCTAssertEqual(runs.count, 1)
    }

    func testARevokedPairingOfAnotherAppIsNotOffered() async throws {
        try otherPairing()
        try write(Self.machine, to: defaultDirectory + "/revoked")
        let e = engine()
        await until { e.state.phase == .notConnected(existing: nil) && !e.state.busy }
    }

    // MARK: A new pairing and the account signed in

    func testAPairingTheServerDoesNotListForTheAccountIsSetAside() async throws {
        server.set { $0.computers = [] }
        let e = engine()
        await until { e.state.phase == .notConnected(existing: nil) }
        e.connect()
        await until("up") { alive.count == 1 && e.state.confirming }
        XCTAssertTrue(e.state.busy)
        e.addFolder("/data", write: true)
        await until { e.state.problem != nil }
        XCTAssertEqual(e.state.folders, [])
        e.dismissProblem()
        for _ in 0..<3 { try await look(e) }
        // An unreachable server does not count, however long.
        server.set { $0.computersStatus = 503 }
        e.computerFeed()
        await until("offline") { e.state.problem == .offline }
        // Only now: a read still under way would come back two minutes late.
        uptime.advance(120)
        try await look(e)
        XCTAssertEqual(e.state.problem, .offline)
        server.set { $0.computersStatus = 200 }
        e.computerFeed()
        await until("read again") { e.state.problem != .offline }
        XCTAssertTrue(exists(own + "/credentials.json"))
        uptime.advance(61)
        await until { e.state.problem == .otherAccount && !e.state.busy }
        XCTAssertEqual(e.state.phase, .notConnected(existing: nil))
        XCTAssertFalse(exists(own + "/credentials.json"))
        await until { alive.isEmpty }
    }

    func testAPairingThatHasNotReachedTheServerIsKept() async throws {
        server.set { $0.computers = [] }
        try write("", to: dir + "/nolink")
        let e = engine()
        await until { e.state.phase == .notConnected(existing: nil) }
        e.connect()
        await until { alive.count == 1 && e.state.confirming }
        try await look(e)
        XCTAssertNil(e.state.problem)
        for _ in 0..<3 {
            uptime.advance(61)
            try await look(e)
        }
        XCTAssertEqual(e.state.problem, .noLink)
        XCTAssertTrue(exists(own + "/credentials.json"))
        XCTAssertTrue(e.state.confirming)
        // Told once.
        e.dismissProblem()
        uptime.advance(300)
        try await look(e)
        XCTAssertNil(e.state.problem)
    }

    func testNoConnectionIsNotWrittenOverAnotherProblem() async throws {
        server.set { $0.computers = [] }
        try write("", to: dir + "/nolink")
        let e = engine()
        await until { e.state.phase == .notConnected(existing: nil) }
        e.connect()
        await until { alive.count == 1 && e.state.confirming }
        try await look(e)
        e.addFolder("/nope", write: false)
        await until { if case .folder = e.state.problem { return true } else { return false } }
        let held = e.state.problem
        for _ in 0..<3 {
            uptime.advance(61)
            try await look(e)
        }
        XCTAssertEqual(e.state.problem, held)
        // Said once the other is gone.
        e.dismissProblem()
        try await look(e)
        XCTAssertEqual(e.state.problem, .noLink)
    }

    func testComingBackToTheAppDoesNotStopTheJudgingOfANewPairing() async throws {
        server.set { $0.computers = [] }
        let e = engine()
        await until { e.state.phase == .notConnected(existing: nil) }
        e.connect()
        await until { alive.count == 1 && e.state.confirming && e.state.log.contains { $0.contains("link: connected") } }
        // Runs a command of its own.
        e.refresh()
        await until { e.state.log.last?.contains("folders") == true }
        try await look(e)
        uptime.advance(61)
        await until { e.state.problem == .otherAccount && !e.state.busy }
    }

    func testAListedPairingCountsThoughItsConnectorsCannotBeRead() async throws {
        server.set { $0.connectorsStatus = 500 }
        let e = engine()
        await until { e.state.phase == .notConnected(existing: nil) }
        e.connect()
        await until { e.state.phase == online && !e.state.confirming && !e.state.busy }
    }

    func testAPairingListedLaterIsKeptAndTakesFolders() async throws {
        server.set { $0.computers = [] }
        let e = engine()
        await until { e.state.phase == .notConnected(existing: nil) }
        e.connect()
        await until { e.state.confirming }
        server.set { $0.computers = [("c1", "Laptop", Self.machine)] }
        await until { e.state.phase == online && !e.state.busy }
        e.addFolder("/data", write: false)
        await until { e.state.folders.count == 1 && e.state.foldersOn }
    }

    func testARemovedComputerKeepsItsFoldersWithTheirSwitchOff() async throws {
        let e = await connected()
        e.addFolder("/data", write: true)
        await until { e.state.foldersOn && !e.state.busy }
        server.set { $0.connectors[0].enabled = false }
        try write("", to: dir + "/revoke")
        await until { e.state.problem == .removed }
        XCTAssertEqual(read(own + "/account").count, 64)
        e.connect()
        await until { e.state.phase == online && !e.state.busy }
        XCTAssertEqual(e.state.folders, [.init(path: "/data", write: true, missing: false)])
        XCTAssertTrue(enrolls[1].contains("--creds \(own)/credentials.json"), enrolls[1])
        e.addFolder("/more", write: false)
        await until { e.state.folders.count == 2 && !e.state.busy }
        try await look(e)
        XCTAssertFalse(e.state.foldersOn)
        XCTAssertEqual(server.patches, ["cerea-files=true"])
    }

    func testFoldersOfARemovedComputerWaitUntilTheServerListsTheNewPairing() async throws {
        let e = await connected()
        e.addFolder("/data", write: true)
        await until { e.state.foldersOn && !e.state.busy }
        try write("", to: dir + "/revoke")
        await until { e.state.problem == .removed }
        // The browser signs in as someone else: this account's server never lists the new pairing.
        let rows = server.computers
        server.set { $0.computers = [] }
        e.connect()
        await until("up") { alive.count == 1 && e.state.confirming }
        XCTAssertFalse(exists(own + "/files.json"))
        XCTAssertTrue(e.state.foldersHeld)
        try await look(e)
        uptime.advance(61)
        await until { e.state.problem == .otherAccount && !e.state.busy }
        XCTAssertTrue(exists(own + "/files.json"))
        XCTAssertFalse(exists(own + "/before-switch/files.json"))
        // Signed in as the right one.
        server.set { $0.computers = rows }
        e.connect()
        await until { e.state.phase == online && !e.state.busy }
        XCTAssertEqual(e.state.folders, [.init(path: "/data", write: true, missing: false)])
        XCTAssertFalse(e.state.foldersHeld)
    }

    func testABrowserSignedInAsSomeoneElseIsNotStarted() async throws {
        fake.set { $0.meExtra = $0.meExtra.replacingOccurrences(of: #""name":"Ada""#, with: #""name":"Ada","email":"ada@example.org""#) }
        var env = environment()
        env.signedInEmail = { _ in "bob@example.org" }
        let e = engine(env)
        await until { e.state.phase == .notConnected(existing: nil) }
        e.connect()
        await until { e.state.problem == .otherAccount && !e.state.busy }
        XCTAssertEqual(e.state.phase, .notConnected(existing: nil))
        XCTAssertFalse(exists(own + "/credentials.json"))
        XCTAssertEqual(runs, [])
        e.shutdown()
        // The same address, however it is written.
        env.signedInEmail = { _ in "Ada@Example.org" }
        let again = engine(env)
        await until { again.state.phase == .notConnected(existing: nil) }
        again.connect()
        await until { again.state.phase == online && !again.state.busy }
    }

    func testAPairingForAnOlderSignInProviderIsSetAside() async throws {
        let e = await connected()
        e.shutdown()
        var env = environment()
        let (address, origin) = (fake.address.absoluteString, origin)
        env.findServer = { _ in Pairing.Server(address: address, origin: origin, identityProvider: "https://new.example") }
        try write(credentials(origin).replacingOccurrences(of: "id.example", with: "new.example"), to: dir + "/creds.json")
        authorize("https://new.example/a?redirect_uri=http%3A%2F%2F127.0.0.1%3A9%2Fcallback")
        let again = engine(env)
        await until { again.state.phase == .notConnected(existing: nil) && !again.state.busy }
        again.connect()
        await until { again.state.phase == online && !again.state.busy }
        XCTAssertNil(again.state.problem)
        let kept = try FileManager.default.contentsOfDirectory(atPath: own)
        XCTAssertEqual(kept.filter { $0.hasPrefix("credentials.json.unpaired-") }.count, 1, "\(kept)")
    }

    func testAPairingWithoutARecordIsUsedAgain() async throws {
        let e = await connected()
        e.shutdown()
        try FileManager.default.removeItem(atPath: support + "/this-computer.json")
        let again = engine()
        await until { again.state.phase == online && !again.state.busy }
        XCTAssertEqual(enrolls.count, 1)
    }

    func testABadRecordDoesNotDiscardTheOthers() throws {
        let text = #"{"accounts":{"a":{"directory":"/d"},"b":{"off":true}}}"#
        try write(text, to: support + "/this-computer.json")
        XCTAssertEqual(ComputerChoices.read(support).accounts.keys.sorted(), ["a"])
        let names = try FileManager.default.contentsOfDirectory(atPath: support)
        let kept = try XCTUnwrap(names.first { $0.hasPrefix("this-computer.json.unreadable-") })
        XCTAssertEqual(read(support + "/" + kept), text)
    }

    // MARK: The recent sign-in

    func testADismissedSignInAgainDoesNotComeBack() async throws {
        server.set { $0.reauth = true }
        let e = await connected()
        e.addFolder("/data", write: false)
        await until { e.state.problem == .signInAgain && !e.state.busy }
        e.dismissProblem()
        e.refresh()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertNil(e.state.problem)
        // Nor at the next launch.
        e.shutdown()
        let again = engine()
        await until { again.state.phase == online && !again.state.busy }
        try await look(again)
        XCTAssertNil(again.state.problem)
        // The user acts: it is asked again.
        again.addFolder("/more", write: false)
        await until { again.state.problem == .signInAgain }
    }

    func testALateRefusalFromBeforeTheSignInIsNotAsked() async throws {
        server.set { $0.patchDelay = 0.5 }
        let e = await connected()
        e.setFoldersOn(true)
        try await Task.sleep(nanoseconds: 100_000_000)
        // The sign-in is made while the first request is still on its way.
        e.signedInAgain()
        await until { e.state.foldersOn }
        XCTAssertNil(e.state.problem)
    }

    func testSomethingStartingTheOtherGalopinAgainIsSaid() async throws {
        try otherPairing()
        let file = defaultDirectory + "/credentials.json"
        try write(script, to: dir + "/other/galopin", mode: 0o700)
        // Its app: it starts galopin again each time it ends.
        let app = Process()
        app.executableURL = URL(fileURLWithPath: "/bin/sh")
        app.arguments = ["-c", #"while :; do "$0" run --creds "$1" >/dev/null 2>&1; sleep 0.05; done"#,
                         dir + "/other/galopin", file]
        try app.run()
        others.append(app)
        await until { InstanceLock.holder(credentialsFile: file) != nil }
        var env = environment()
        env.settle = 1
        env.pacing.sleep = { try await Task.sleep(nanoseconds: UInt64($0 == 1 ? 1e9 : min($0, 0.02) * 1e9)) }
        let e = engine(env)
        await until { e.state.phase == .notConnected(existing: .init(codingAgents: false, inUse: true)) && !e.state.busy }
        e.takeOver(stopOther: true)
        await until { e.state.problem == .takeOverFailed("") && !e.state.busy }
        guard case .connected(.heldByAnother) = e.state.phase else { return XCTFail("\(e.state.phase)") }
    }

    // MARK: Enrolment

    func testEnrolmentGetsTheSignInProviderTheAppRead() async throws {
        var env = environment()
        let (address, origin) = (fake.address.absoluteString, origin)
        env.findServer = { _ in
            Pairing.Server(address: address, origin: origin, identityProvider: "https://id.example",
                           issuer: "https://id.example/realm", clientID: "app-client")
        }
        _ = await connected(env)
        XCTAssertTrue(enrolls[0].contains("--issuer https://id.example/realm"), enrolls[0])
        XCTAssertTrue(enrolls[0].contains("--client-id app-client"), enrolls[0])
    }

    func savedButNotRecorded() async throws -> ComputerEngine {
        try write("", to: dir + "/linger")
        let e = engine()
        await until { e.state.phase == .notConnected(existing: nil) }
        e.connect()
        await until("saved") { exists(own + "/credentials.json") }
        return e
    }

    func testCancelJustAsEnrolmentFinishesLeavesNoPairing() async throws {
        let e = try await savedButNotRecorded()
        e.cancelConnect()
        await until { !e.state.busy && !exists(own + "/credentials.json") }
        XCTAssertEqual(e.state.phase, .notConnected(existing: nil))
        await until { server.removed == ["c1"] }
        XCTAssertEqual(runs, [])
    }

    func testQuitJustAsEnrolmentFinishesLeavesNoPairing() async throws {
        let e = try await savedButNotRecorded()
        await e.shutdownInBackground()
        XCTAssertFalse(exists(own + "/credentials.json"))
    }

    func testAnEnrolmentThatSavesNothingSaysSoWithoutNamingGalopin() async throws {
        try write("", to: dir + "/nosave")
        let e = engine()
        await until { e.state.phase == .notConnected(existing: nil) }
        e.connect()
        await until { e.state.problem == .pairingFailed("The connection was not saved.") && !e.state.busy }
    }

    // MARK: Switches

    func testTheLastSwitchAskedForIsApplied() async throws {
        let e = await connected()
        e.setFoldersOn(true)
        e.setFoldersOn(false)
        await until { server.patches.count == 2 }
        XCTAssertEqual(server.patches, ["cerea-files=true", "cerea-files=false"])
        await until { !e.state.foldersOn }
    }

    func testTheFirstFolderIsSwitchedOnAfterAServerError() async throws {
        server.set { $0.patchStatus = 500 }
        let e = await connected()
        e.addFolder("/data", write: false)
        await until { e.state.problem != nil && !e.state.busy }
        server.set { $0.patchStatus = 200 }
        e.refresh()
        await until { e.state.foldersOn }
    }

    func testARefusedSwitchIsNotTriedAgain() async throws {
        server.set { $0.patchStatus = 409 }
        let e = await connected()
        e.addFolder("/data", write: false)
        await until { e.state.problem != nil && !e.state.busy }
        server.set { $0.patchStatus = 200 }
        e.refresh()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(server.patches, [])
    }

    func testAddingReadOnlyTakesWriteAccessAway() async throws {
        let e = await connected()
        e.addFolder("/data", write: true)
        await until { e.state.folders.first?.write == true && !e.state.busy }
        e.addFolder("/data", write: false)
        await until { e.state.folders == [.init(path: "/data", write: false, missing: false)] && !e.state.busy }
    }

    func testAConnectorSignInIsCancelled() async throws {
        let e = await connected()
        let id = "local:c1:notes"
        e.signInConnector(id)
        await until { opened.count == 2 }
        e.cancelConnectorSignIn(id)
        XCTAssertEqual(e.state.connectors.first?.status, .signInNeeded)
        // And it can be asked again.
        e.signInConnector(id)
        XCTAssertEqual(e.state.connectors.first?.status, .signingIn)
        await until { opened.count == 3 }
        XCTAssertNil(e.state.problem)
    }

    // MARK: What is remembered

    func testAChoicesFileWithFieldsMissingIsKept() throws {
        try write(#"{"accounts":{"a":{"directory":"/d","server":{"address":"x"}}},"later":1}"#,
                  to: support + "/this-computer.json")
        let record = try XCTUnwrap(ComputerChoices.read(support).accounts["a"])
        XCTAssertEqual(record.directory, "/d")
        XCTAssertFalse(record.off || record.takenOver || record.foldersPending)
    }

    func testAnUnreadableChoicesFileIsSetAside() throws {
        try write("{not json", to: support + "/this-computer.json")
        XCTAssertEqual(ComputerChoices.read(support).accounts, [:])
        let names = try FileManager.default.contentsOfDirectory(atPath: support)
        let kept = try XCTUnwrap(names.first { $0.hasPrefix("this-computer.json.unreadable-") })
        XCTAssertEqual(read(support + "/" + kept), "{not json")
    }

    // MARK: A real galopin

    /// The real binary's command line is what the orphan is known by.
    func testARealGalopinLeftRunningIsEnded() async throws {
        guard let binary = ProcessInfo.processInfo.environment["CEREA_GALOPIN_BIN"], !binary.isEmpty else {
            throw XCTSkip("CEREA_GALOPIN_BIN is not set")
        }
        var env = environment()
        env.bundledGalopin = binary
        try write(#"{"issuer":"https://id.example/realm","token_endpoint":"http://127.0.0.1:1/t","client_id":"t","refresh_token":"r","access_token":"a","expires_in":3600,"obtained_at_unix":1,"cerea_origin":"\#(origin)","mode":"connectors"}"#,
                  to: own + "/credentials.json")
        try write(Self.machine, to: own + "/machine-id")
        try write(#"{"accounts":{"s\nu1":{"directory":"\#(own)"}}}"#, to: support + "/this-computer.json")
        let copy = try StableCopy.ensureGalopin(bundled: binary, supportDirectory: support)
        let left = try await orphan(copy, own)
        let e = engine(env)
        await until("ours") { if case .connected(.running) = e.state.phase { return ended(left) }; return false }
    }

    /// `galopin files` as it is. Skipped unless CEREA_GALOPIN_BIN names one.
    func testFoldersWithARealGalopin() async throws {
        guard let binary = ProcessInfo.processInfo.environment["CEREA_GALOPIN_BIN"], !binary.isEmpty else {
            throw XCTSkip("CEREA_GALOPIN_BIN is not set")
        }
        var env = environment()
        env.bundledGalopin = binary
        // A connectors pairing whose server is not there: `run` stays up and retries.
        try write(#"{"issuer":"https://id.example/realm","token_endpoint":"http://127.0.0.1:1/t","client_id":"t","refresh_token":"r","access_token":"a","expires_in":3600,"obtained_at_unix":1,"cerea_origin":"\#(origin)","mode":"connectors"}"#,
                  to: defaultDirectory + "/credentials.json")
        try write(Self.machine, to: defaultDirectory + "/machine-id")
        let shared = dir + "/a shared folder"
        try FileManager.default.createDirectory(atPath: shared, withIntermediateDirectories: true)
        let e = engine(env)
        await until { if case .notConnected(let found?) = e.state.phase { return !found.inUse }; return false }
        e.takeOver(stopOther: false)
        await until { if case .connected(.running) = e.state.phase { return !e.state.busy }; return false }
        e.addFolder(shared, write: false)
        await until { e.state.folders.count == 1 && !e.state.busy }
        XCTAssertEqual(e.state.folders.first?.write, false)
        let path = try XCTUnwrap(e.state.folders.first?.path)
        e.setFolder(path, write: true)
        await until { e.state.folders.first?.write == true && !e.state.busy }
        e.removeFolder(path)
        await until { e.state.folders.isEmpty && !e.state.busy }
        XCTAssertNil(e.state.problem)
    }
}
#endif
