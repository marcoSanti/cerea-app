#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// The supervisor, the commands and the copies, against small shell scripts.
final class GalopinProcessTests: XCTestCase {
    private var dir = ""

    override func setUpWithError() throws {
        dir = NSTemporaryDirectory() + "cereatests-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: dir) }

    private func script(_ name: String, _ body: String) throws -> String {
        let path = dir + "/" + name
        try Data(("#!/bin/sh\n" + body + "\n").utf8).write(to: URL(fileURLWithPath: path))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
        return path
    }

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        func add(_ l: String) { lock.lock(); all.append(l); lock.unlock() }
        var list: [String] { lock.lock(); defer { lock.unlock() }; return all }
    }

    private let fast = GalopinSupervisor.Timing(quickExit: 2, retryBase: 0.05, stopGrace: 0.5)

    private func wait(_ timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if condition() { return true }; Thread.sleep(forTimeInterval: 0.02) }
        return condition()
    }

    func testCommandsLeaveNoDescriptorOpen() throws {
        let s = try script("a", "echo one; echo two >&2")
        let listing = FileManager.default.fileExists(atPath: "/proc/self/fd") ? "/proc/self/fd" : "/dev/fd"
        func open() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: listing).count) ?? 0 }
        func run(_ times: Int) {
            for _ in 0..<times {
                XCTAssertEqual(Command.run(executable: s, arguments: [], environment: [:], timeout: 10).code, 0)
            }
            _ = Command.run(executable: dir + "/absent", arguments: [], environment: [:], timeout: 10)
        }
        run(5)
        let before = open()
        run(50)
        // Other tests may hold a few; a leak of two for each run is a hundred.
        XCTAssertTrue(wait { open() < before + 20 }, "\(before) → \(open())")
    }

    func testRunCollectsBothStreamsAndTheExitCode() throws {
        let s = try script("a", "echo one; echo two >&2; printf last; exit 3")
        let r = Command.run(executable: s, arguments: [], environment: [:], timeout: 10)
        XCTAssertEqual(r.code, 3)
        XCTAssertFalse(r.timedOut)
        XCTAssertEqual(Set(r.output.split(separator: "\n").map(String.init)), ["one", "two", "last"])
    }

    func testRunHasATimeLimit() throws {
        let s = try script("b", "echo started; exec sleep 30")
        let start = Date()
        let r = Command.run(executable: s, arguments: [], environment: [:], timeout: 0.5)
        XCTAssertTrue(r.timedOut)
        XCTAssertNil(r.code)
        XCTAssertTrue(r.output.contains("started"))
        XCTAssertLessThan(Date().timeIntervalSince(start), 8)
    }

    func testFailureReason() {
        XCTAssertEqual(RunResult(code: 1, output: "x\nerror: no pairing\nbye", timedOut: false).failureReason, "no pairing")
        XCTAssertEqual(RunResult(code: 1, output: "bye\n", timedOut: false).failureReason, "bye")
        XCTAssertEqual(RunResult(code: 2, output: "", timedOut: false).failureReason, "exit 2")
    }

    func testAMissingProgramIsAFailureNotACrash() {
        let r = Command.run(executable: dir + "/nothing", arguments: [], environment: [:], timeout: 5)
        XCTAssertNil(r.code)
        XCTAssertTrue(r.failureReason.count > 0)
    }

    func testStopUsesSigterm() throws {
        let s = try script("c", "trap 'echo got-term; exit 0' TERM; echo ready; while :; do sleep 0.05; done")
        let lines = Lines()
        let sup = GalopinSupervisor(executable: s, arguments: [], environment: [:], timing: .init(stopGrace: 5), onLine: { lines.add($0) })
        sup.start()
        XCTAssertTrue(wait { lines.list.contains("ready") })
        sup.stop()
        XCTAssertEqual(sup.state, .stopped)
        XCTAssertNil(sup.pid)
        XCTAssertTrue(wait { lines.list.contains("got-term") })
        XCTAssertEqual(sup.starts, 1)
    }

    func testStopKillsAProcessThatIgnoresSigterm() throws {
        let s = try script("d", "trap '' TERM; echo ready; while :; do sleep 0.05; done")
        let lines = Lines()
        let sup = GalopinSupervisor(executable: s, arguments: [], environment: [:], timing: fast, onLine: { lines.add($0) })
        sup.start()
        XCTAssertTrue(wait { lines.list.contains("ready") })
        let pid = try XCTUnwrap(sup.pid)
        let start = Date()
        sup.stop()
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 0.45)
        XCTAssertTrue(wait { kill(pid, 0) != 0 })
    }

    func testGivesUpAfterThreeQuickExits() throws {
        let s = try script("e", "exit 7")
        let lines = Lines()
        let sup = GalopinSupervisor(executable: s, arguments: [], environment: [:], timing: fast, onLine: { lines.add($0) })
        sup.start()
        XCTAssertTrue(wait { sup.state == .gaveUp })
        XCTAssertEqual(sup.starts, 3)
        XCTAssertTrue(lines.list.contains { $0.contains("not restarting") })
        // A new start clears the strikes.
        sup.start()
        XCTAssertTrue(wait { sup.starts == 6 && sup.state == .gaveUp })
    }

    func testRestartsAfterACrash() throws {
        let s = try script("f", "echo ready; exec sleep 30")
        let sup = GalopinSupervisor(executable: s, arguments: [], environment: [:], timing: fast)
        sup.start()
        XCTAssertTrue(wait { sup.pid != nil })
        let first = try XCTUnwrap(sup.pid)
        kill(first, SIGKILL)
        XCTAssertTrue(wait { sup.pid != nil && sup.pid != first })
        XCTAssertEqual(sup.starts, 2)
        sup.stop()
    }

    func testStopCancelsAPendingRestart() throws {
        let s = try script("g", "exit 1")
        let sup = GalopinSupervisor(executable: s, arguments: [], environment: [:], timing: .init(quickExit: 2, retryBase: 0.3))
        sup.start()
        XCTAssertTrue(wait { sup.state == .waitingToRestart })
        sup.stop()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(sup.starts, 1)
        XCTAssertEqual(sup.state, .stopped)
    }

    func testLockHolderIsReported() throws {
        let s = try script("h", "echo 'error: another galopin is already running with this pairing (PID 99). Stop it' >&2; exit 1")
        let sup = GalopinSupervisor(executable: s, arguments: [], environment: [:], timing: fast)
        sup.start()
        XCTAssertTrue(wait { sup.state == .gaveUp })
        XCTAssertEqual(sup.lockHolder, 99)
    }

    func testStableCopy() throws {
        let bundled = try script("galopin", "echo v1")
        let support = dir + "/support"
        let copy = try StableCopy.ensureGalopin(bundled: bundled, supportDirectory: support)
        XCTAssertEqual(copy, support + "/bin/galopin")
        let mode = { (p: String) in (try? FileManager.default.attributesOfItem(atPath: p)[.posixPermissions] as? NSNumber)??.intValue }
        XCTAssertEqual(mode(support), 0o700)
        XCTAssertEqual(mode(support + "/bin"), 0o700)
        XCTAssertEqual(mode(copy), 0o700)
        XCTAssertTrue(FileManager.default.fileExists(atPath: support + "/bin/" + StableCopy.desktopAppMarker))
        // A changed copy is made again, a new bundled one replaces it, leftovers go.
        try Data("#!/bin/sh\necho tampered\n".utf8).write(to: URL(fileURLWithPath: copy))
        try Data().write(to: URL(fileURLWithPath: support + "/bin/.galopin-old"))
        _ = try StableCopy.ensureGalopin(bundled: bundled, supportDirectory: support)
        XCTAssertEqual(try Digest256.hex(ofFile: copy), try Digest256.hex(ofFile: bundled))
        XCTAssertFalse(FileManager.default.fileExists(atPath: support + "/bin/.galopin-old"))
        let next = try script("galopin2", "echo v2")
        _ = try StableCopy.ensureGalopin(bundled: next, supportDirectory: support)
        XCTAssertEqual(Command.run(executable: copy, arguments: [], environment: [:], timeout: 10).output, "v2")
        // A symlink planted in place of the copy is replaced, not written through.
        try FileManager.default.removeItem(atPath: copy)
        try FileManager.default.createSymbolicLink(atPath: copy, withDestinationPath: bundled)
        _ = try StableCopy.ensureGalopin(bundled: next, supportDirectory: support)
        XCTAssertNil(try? FileManager.default.destinationOfSymbolicLink(atPath: copy))
        XCTAssertEqual(Command.run(executable: bundled, arguments: [], environment: [:], timeout: 10).output, "v1")
    }

    func testASymlinkedDirectoryIsRefused() throws {
        try FileManager.default.createDirectory(atPath: dir + "/real", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: dir + "/link", withDestinationPath: dir + "/real")
        XCTAssertThrowsError(try StableCopy.ensurePrivateDirectory(dir + "/link"))
    }

    func testNodeCopy() throws {
        let node = dir + "/bundled-node"
        try FileManager.default.createDirectory(atPath: node + "/bin", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: node + "/lib", withIntermediateDirectories: true)
        try Data("#!/bin/sh\necho node\n".utf8).write(to: URL(fileURLWithPath: node + "/bin/node"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: node + "/bin/node")
        try Data("cli".utf8).write(to: URL(fileURLWithPath: node + "/lib/npx-cli.js"))
        try FileManager.default.createSymbolicLink(atPath: node + "/bin/npx", withDestinationPath: "../lib/npx-cli.js")
        let hash = try Digest256.hex(ofFile: node + "/bin/node")
        try Data("\(hash)\n24.22.2\n".utf8).write(to: URL(fileURLWithPath: node + "/.node-sha256"))
        let got = try StableCopy.ensureNode(bundled: node, supportDirectory: dir + "/s")
        XCTAssertEqual(got.version, "24.22.2")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: got.binDirectory + "/npx"), "../lib/npx-cli.js")
        XCTAssertEqual(Command.run(executable: got.binDirectory + "/node", arguments: [], environment: [:], timeout: 10).output, "node")
        try Data("#!/bin/sh\necho other\n".utf8).write(to: URL(fileURLWithPath: got.binDirectory + "/node"))
        _ = try StableCopy.ensureNode(bundled: node, supportDirectory: dir + "/s")
        XCTAssertEqual(try Digest256.hex(ofFile: got.binDirectory + "/node"), hash)
        try Data("\(hash)\n../../x\n".utf8).write(to: URL(fileURLWithPath: node + "/.node-sha256"))
        XCTAssertThrowsError(try StableCopy.ensureNode(bundled: node, supportDirectory: dir + "/s"))
    }

    func testTheDefaultGalopinDirectoryIsRefused() throws {
        let home = dir + "/home"
        let reserved = GalopinHome.defaultGalopinDirectory(home: home, environment: [:], isMac: true)
        XCTAssertEqual(reserved, home + "/Library/Application Support/galopin")
        XCTAssertEqual(GalopinHome.defaultGalopinDirectory(home: home, environment: ["XDG_CONFIG_HOME": "/x"], isMac: false), "/x/galopin")
        for bad in [reserved, reserved + "/sub", home + "/Library/Application Support/Galopin"] {
            XCTAssertThrowsError(try GalopinHome(support: bad).prepare(home: home, environment: [:], isMac: true), bad)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: reserved))
        // Reached through a symbolic link too.
        try FileManager.default.createDirectory(atPath: reserved, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: dir + "/app", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: dir + "/app/galopin", withDestinationPath: reserved)
        XCTAssertThrowsError(try GalopinHome(support: dir + "/app").prepare(home: home, environment: [:], isMac: true))
        XCTAssertNoThrow(try GalopinHome(support: dir + "/fine").prepare(home: home, environment: [:], isMac: true))
    }

    func testClientPassesItsOwnCredentialsAndOpensOnlyTheProvidersPage() throws {
        let args = dir + "/args"
        let s = try script("galopin", """
        echo "$@" >> "\(args)"
        if [ "$1" = enroll ]; then
          echo "browser=$GALOPIN_NO_BROWSER"
          echo "authorize-url: https://id.example/a?redirect_uri=http%3A%2F%2F127.0.0.1%3A9%2Fcallback" >&2
          echo "authorize-url: https://evil.example/a?redirect_uri=http%3A%2F%2F127.0.0.1%3A9%2Fcallback" >&2
        fi
        """)
        let home = GalopinHome(support: dir + "/s")
        let client = GalopinClient(executable: s, home: home, environment: ["PATH": "/usr/bin:/bin"])
        let server = Pairing.Server(address: "https://c.example", origin: "https://c.example", identityProvider: "https://id.example")
        let opened = Lines()
        XCTAssertEqual(client.enroll(server: server, options: .init(agent: true, engine: "goose"), userHome: "/h",
                                     openSignIn: { opened.add($0.host ?? "") }), .ok)
        XCTAssertEqual(opened.list, ["id.example"])
        let log = try String(contentsOfFile: args, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(log, ["engine install goose",
                             "enroll --creds \(home.credentialsFile) --cerea https://c.example --loopback --engine goose --allow-file-write"])
    }

    func testStartRunRefusesAnotherServersPairing() throws {
        let s = try script("galopin", "exec sleep 30")
        let home = GalopinHome(support: dir + "/s")
        try FileManager.default.createDirectory(atPath: home.galopinDirectory, withIntermediateDirectories: true)
        try Data(#"{"cerea_origin":"https://other.example"}"#.utf8).write(to: URL(fileURLWithPath: home.credentialsFile))
        let lines = Lines()
        let client = GalopinClient(executable: s, home: home, environment: [:], onLine: { lines.add($0) })
        client.startRun(server: .init(address: "https://c.example", origin: "https://c.example", identityProvider: "https://id.example"))
        XCTAssertNil(client.run)
        XCTAssertTrue(lines.list.contains { $0.contains("Not starting") })
    }
}
#endif
