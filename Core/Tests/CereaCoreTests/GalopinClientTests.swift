#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// Stop, quit and pairing against slow fake galopin scripts: what happens when they overlap.
final class GalopinClientTests: XCTestCase {
    private var dir = ""
    private var home: GalopinHome { GalopinHome(support: dir + "/s") }
    private let server = Pairing.Server(address: "https://c.example", origin: "https://c.example",
                                        identityProvider: "https://id.example")

    override func setUpWithError() throws {
        dir = NSTemporaryDirectory() + "cereaclient-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir + "/s/galopin", withIntermediateDirectories: true)
    }

    override func tearDown() {
        // No test may leave a galopin behind.
        for pid in runs() { kill(pid, SIGKILL) }
        try? FileManager.default.removeItem(atPath: dir)
    }

    private final class Box<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: T
        init(_ value: T) { self.value = value }
        var get: T { lock.lock(); defer { lock.unlock() }; return value }
        func set(_ v: T) { lock.lock(); value = v; lock.unlock() }
    }

    /// A galopin whose `run` writes its pid to `runs` and stays. `engine` and `enroll` are bodies.
    private func client(engine: String = "exit 0", enroll: String = "exit 0",
                        connectors: String = "exit 0") throws -> GalopinClient {
        let path = dir + "/galopin"
        let text = """
        #!/bin/sh
        case "$1" in
        run) echo $$ >> "\(dir)/runs"; exec sleep 30 ;;
        engine) echo x >> "\(dir)/installs"; \(engine) ;;
        enroll) echo x >> "\(dir)/enrolls"; \(enroll) ;;
        connectors) \(connectors) ;;
        esac
        """
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
        return GalopinClient(executable: path, home: home, environment: ["PATH": "/usr/bin:/bin"])
    }

    private func pair(_ json: String) throws {
        try Data(json.utf8).write(to: URL(fileURLWithPath: home.credentialsFile))
    }

    private let goose = #"{"cerea_origin":"https://c.example","engine":"goose"}"#
    private let connectorsOnly = #"{"cerea_origin":"https://c.example","mode":"connectors"}"#

    private func lines(_ name: String) -> [String] {
        ((try? String(contentsOfFile: dir + "/" + name, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    private func runs() -> [Int32] { lines("runs").compactMap { Int32($0) } }
    private func alive() -> [Int32] { runs().filter { kill($0, 0) == 0 } }

    private func wait(_ timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if condition() { return true }; Thread.sleep(forTimeInterval: 0.02) }
        return condition()
    }

    private func inBackground(_ body: @escaping @Sendable () -> Void) -> DispatchGroup {
        let group = DispatchGroup()
        group.enter()
        Thread { body(); group.leave() }.start()
        return group
    }

    func testQuitWhileACommandIsSlowToEndStartsNoGalopin() throws {
        // The first command takes the whole grace to end; the install ends by itself meanwhile.
        let c = try client(engine: "sleep 1", connectors: "trap '' TERM; echo x >> \"\(dir)/testing\"; exec sleep 30")
        try pair(goose)
        let testing = inBackground { _ = c.testConnector() }
        XCTAssertTrue(wait { !lines("testing").isEmpty })
        let starting = inBackground { c.startRun() }
        XCTAssertTrue(wait { !lines("installs").isEmpty })
        c.shutdown()
        starting.wait()
        testing.wait()
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(runs(), [])
        XCTAssertNil(c.run)
        // Nor later.
        c.startRun()
        XCTAssertNil(c.run)
    }

    func testStopPressedDuringEnrolmentIsKept() throws {
        let c = try client(enroll: "sleep 1")
        let server = self.server
        let result = Box<GalopinClient.EnrollResult?>(nil)
        let intent = c.intent
        let enrolling = inBackground {
            result.set(c.enroll(server: server, options: .init(agent: false), userHome: "/h", since: intent) { _ in })
            c.startRun(since: intent)
        }
        XCTAssertTrue(wait { !lines("enrolls").isEmpty })
        c.stopRun()
        enrolling.wait()
        XCTAssertEqual(result.get, .ok)
        XCTAssertNil(c.run)
        XCTAssertEqual(runs(), [])
        // A new request is not held back.
        c.startRun()
        XCTAssertTrue(wait { alive().count == 1 })
        c.stopRun()
    }

    func testTwoStartsAtOnceLeaveNothingBehind() throws {
        let c = try client(engine: "sleep 0.5")
        try pair(goose)
        let first = inBackground { c.startRun() }
        let second = inBackground { c.startRun() }
        first.wait()
        second.wait()
        XCTAssertTrue(wait { !runs().isEmpty })
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(runs().count, 1)
        c.stopRun()
        XCTAssertTrue(wait { alive().isEmpty })
    }

    func testStopEndsAnEngineInstall() throws {
        let c = try client(engine: "exec sleep 20")
        try pair(goose)
        let started = Date()
        let starting = inBackground { c.startRun() }
        XCTAssertTrue(wait { !lines("installs").isEmpty })
        c.stopRun()
        starting.wait()
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
        XCTAssertNil(c.run)
        XCTAssertEqual(runs(), [])
    }

    func testAFailedEngineInstallLeavesTheRunningGalopin() throws {
        let c = try client(engine: "echo 'error: offline' >&2; exit 1")
        try pair(connectorsOnly)
        c.startRun()
        XCTAssertTrue(wait { alive().count == 1 })
        let pid = alive()
        let result = c.enroll(server: server, options: .init(agent: true, engine: "goose"), userHome: "/h") { _ in }
        XCTAssertEqual(result, .failed("goose could not be installed: offline"))
        XCTAssertEqual(alive(), pid)
        XCTAssertEqual(lines("enrolls"), [])
        c.stopRun()
    }

    func testAFailedEnrolmentStartsThePreviousGalopinAgain() throws {
        let c = try client(enroll: "echo 'error: sign-in failed' >&2; exit 1")
        try pair(connectorsOnly)
        c.startRun()
        XCTAssertTrue(wait { alive().count == 1 })
        let result = c.enroll(server: server, options: .init(agent: false), userHome: "/h", replace: true) { _ in }
        XCTAssertEqual(result, .failed("sign-in failed"))
        XCTAssertTrue(wait { runs().count == 2 && alive().count == 1 })
        c.stopRun()
        XCTAssertTrue(wait { alive().isEmpty })
    }

    func testTheRestartAfterAFailedEnrolmentInstallsNothing() throws {
        let c = try client(enroll: "echo 'error: sign-in failed' >&2; exit 1")
        try pair(goose)
        XCTAssertTrue(c.startRun())
        XCTAssertTrue(wait { alive().count == 1 })
        XCTAssertEqual(lines("installs").count, 1)
        _ = c.enroll(server: server, options: .init(agent: false), userHome: "/h", replace: true) { _ in }
        XCTAssertTrue(wait { runs().count == 2 && alive().count == 1 })
        XCTAssertEqual(lines("installs").count, 1)
        c.stopRun()
    }

    func testStartSaysWhetherItStartedAnything() throws {
        let c = try client()
        try pair(#"{"cerea_origin":"https://other.example"}"#)
        XCTAssertFalse(c.startRun(server: server))
        try pair(connectorsOnly)
        let before = c.intent
        c.stopRun()
        XCTAssertFalse(c.startRun(server: server, since: before))
        XCTAssertTrue(c.startRun(server: server))
        c.shutdown()
        XCTAssertFalse(c.startRun(server: server))
    }

    func testAnotherServersPairingIsNeverOverwritten() throws {
        let c = try client()
        let other = #"{"cerea_origin":"https://other.example"}"#
        try pair(other)
        let result = c.enroll(server: server, options: .init(agent: false), userHome: "/h", replace: true) { _ in }
        guard case .failed(let why) = result else { return XCTFail("enrolled over another server's pairing") }
        XCTAssertTrue(why.contains("other.example"), why)
        XCTAssertEqual(lines("enrolls"), [])
        XCTAssertEqual(try String(contentsOfFile: home.credentialsFile, encoding: .utf8), other)
    }

    func testARefusedSignInAddressEndsTheEnrolment() throws {
        let c = try client(enroll: """
        echo "authorize-url: https://evil.example/a?redirect_uri=http%3A%2F%2F127.0.0.1%3A9%2Fcallback"; \
        echo "authorize-url: https://id.example/a?redirect_uri=http%3A%2F%2F127.0.0.1%3A9%2Fcallback"; exec sleep 30
        """)
        let opened = Box(0)
        let started = Date()
        let result = c.enroll(server: server, options: .init(agent: false), userHome: "/h", timeout: 20) { _ in
            opened.set(opened.get + 1)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
        XCTAssertEqual(result, .failed("The sign-in address was not on this server's sign-in provider."))
        XCTAssertEqual(opened.get, 0)
    }
}
#endif
