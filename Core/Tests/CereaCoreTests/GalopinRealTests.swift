#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// Against a real galopin. Skipped unless CEREA_GALOPIN_BIN names one (built from
/// paoloviviani/Cerea's agent/). The connector test also needs CEREA_NPX=1: it downloads from npm
/// and needs Node 24 or newer on PATH.
final class GalopinRealTests: XCTestCase {
    private var dir = ""
    private var binary = ""

    override func setUpWithError() throws {
        guard let path = ProcessInfo.processInfo.environment["CEREA_GALOPIN_BIN"], !path.isEmpty else {
            throw XCTSkip("CEREA_GALOPIN_BIN is not set")
        }
        binary = path
        dir = NSTemporaryDirectory() + "cereareal-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir + "/home", withIntermediateDirectories: true)
    }

    override func tearDown() { if !dir.isEmpty { try? FileManager.default.removeItem(atPath: dir) } }

    private func makeClient() throws -> GalopinClient {
        let home = GalopinHome(support: dir + "/support")
        try home.prepare(home: dir + "/home", environment: [:], isMac: false)
        let copy = try StableCopy.ensureGalopin(bundled: binary, supportDirectory: home.support)
        var base = ProcessInfo.processInfo.environment
        base["HOME"] = dir + "/home"
        base["XDG_CONFIG_HOME"] = nil
        return GalopinClient(executable: copy, home: home, environment: home.environment(base: base, nodeBinDirectory: nil))
    }

    private func wait(_ timeout: TimeInterval = 20, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if condition() { return true }; Thread.sleep(forTimeInterval: 0.05) }
        return condition()
    }

    /// A connectors-only credential for a server that is not there: `run` stays up and retries.
    private func writeUnreachablePairing(_ home: GalopinHome) throws {
        let json = #"{"issuer":"http://127.0.0.1:1/i","token_endpoint":"http://127.0.0.1:1/t","client_id":"t","refresh_token":"r","access_token":"a","expires_in":3600,"obtained_at_unix":1,"cerea_origin":"http://127.0.0.1:1","mode":"connectors"}"#
        try Data(json.utf8).write(to: URL(fileURLWithPath: home.credentialsFile))
    }

    func testVersionRunStopCrashAndLock() throws {
        let client = try makeClient()
        defer { client.shutdown() }
        XCTAssertNotNil(client.version())
        try writeUnreachablePairing(client.home)
        client.startRun(timing: .init(quickExit: 1, retryBase: 0.1))
        let supervisor = try XCTUnwrap(client.run)
        XCTAssertTrue(wait { supervisor.pid != nil })
        Thread.sleep(forTimeInterval: 1.5)
        let first = try XCTUnwrap(supervisor.pid)

        // A second galopin with the same pairing is refused and names the first.
        let second = GalopinSupervisor(executable: client.executable,
                                       arguments: GalopinArguments.withCredentials(["run"], client.home.credentialsFile),
                                       environment: client.environment,
                                       // galopin waits 5 s for a holder that is leaving before it refuses.
                                       timing: .init(quickExit: 30, retryBase: 0.1, maxStrikes: 1))
        second.start()
        XCTAssertTrue(wait { second.state == .gaveUp })
        XCTAssertEqual(second.lockHolder, first)

        kill(first, SIGKILL)
        XCTAssertTrue(wait { supervisor.pid != nil && supervisor.pid != first })
        let again = try XCTUnwrap(supervisor.pid)
        Thread.sleep(forTimeInterval: 1.5)
        client.stopRun()
        XCTAssertTrue(wait { kill(again, 0) != 0 })
    }

    func testConnectorStartedWithNpx() throws {
        guard ProcessInfo.processInfo.environment["CEREA_NPX"] == "1" else { throw XCTSkip("CEREA_NPX is not set") }
        let client = try makeClient()
        try FileManager.default.createDirectory(atPath: dir + "/shared", withIntermediateDirectories: true)
        try ConnectorsFile.write(to: client.home.mcpFile, folder: dir + "/shared")
        let r = client.testConnector()
        XCTAssertEqual(r.code, 0, r.output)
        XCTAssertGreaterThan(ConnectorsFile.toolCount(output: r.output) ?? 0, 0, r.output)
    }
}
#endif
