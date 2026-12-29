#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

private func galopin(_ how: String?, outdated: Bool = true, possible: Bool = true, run: GalopinInfo.Run? = nil) -> GalopinInfo {
    GalopinInfo(version: "0.90.0", outdated: outdated, possible: possible, how: how, run: run)
}

final class GalopinUpgradeTests: XCTestCase {
    func testTheServersWayIsTheOneOffered() {
        XCTAssertEqual(GalopinUpgrade.advice(galopin("button"), thisMac: false), .button)
        XCTAssertEqual(GalopinUpgrade.advice(galopin("button", possible: false), thisMac: false), .command)
        XCTAssertEqual(GalopinUpgrade.advice(galopin("docker"), thisMac: false), .docker)
        XCTAssertEqual(GalopinUpgrade.advice(galopin("desktop_app"), thisMac: false), .desktopApp)
        XCTAssertEqual(GalopinUpgrade.advice(galopin("mac_app"), thisMac: false), .retiredConnector)
        XCTAssertEqual(GalopinUpgrade.advice(galopin("launchd"), thisMac: false), .launchd)
        XCTAssertEqual(GalopinUpgrade.advice(galopin("something new"), thisMac: false), .command)
        // The one inside this app comes with it, whatever else the server says.
        XCTAssertEqual(GalopinUpgrade.advice(galopin("button"), thisMac: true), .comesWithThisApp)
        XCTAssertNil(GalopinUpgrade.advice(galopin("button", outdated: false), thisMac: false))
        XCTAssertNil(GalopinUpgrade.advice(galopin("button", run: .init(state: .running, target: "1.0.0")), thisMac: false))
    }

    func testCommandsAreQuoted() {
        XCTAssertEqual(GalopinUpgrade.command(server: URL(string: "https://chat.example.org/chat/")!),
                       "curl -fsSL 'https://chat.example.org/chat/galopin/install.sh' | sh -s -- --upgrade")
        XCTAssertEqual(GalopinUpgrade.quoted("a'b"), "'a'\\''b'")
        XCTAssertEqual(GalopinUpgrade.dockerPull(version: "0.100.0"), "docker pull ghcr.io/paoloviviani/galopin:0.100.0")
        XCTAssertNil(GalopinUpgrade.dockerPull(version: "1; rm -rf /"))
        XCTAssertNil(GalopinUpgrade.dockerPull(version: nil))
    }
}

private func computer(_ run: String?, version: String) -> [String: Any] {
    var upgrade: [String: Any] = ["available": run != "done", "possible": run == nil, "how": "button"]
    if let run { upgrade["run"] = ["state": run, "targetVersion": "1.0.0", "startedAt": "2026-12-24T09:00:00.000Z"] }
    var out = FakeAgents.computer("c1", "Laptop")
    out["machineId"] = "m-1"
    out["galopin"] = ["version": version, "upgrade": upgrade]
    return out
}

@MainActor
final class GalopinUpgradeEngineTests: AgentsEngineCase {
    func testAnUpgradeThatRunsIsReadUntilItEnds() async throws {
        agents.computers = [computer("running", version: "0.90.0")]
        serve(); make()
        await until { $0.computers.first?.galopin?.run?.state == .running }
        XCTAssertEqual(engine.state.computers.first?.machineID, "m-1")
        // No event says so: the computers are read again by themselves.
        agents.edit { $0.computers = [computer("done", version: "1.0.0")] }
        await until("the upgrade's end") { $0.computers.first?.galopin?.run?.state == .done }
        XCTAssertEqual(engine.state.computers.first?.galopin?.outdated, false)
    }

    func testWaitingForAComputerReadsOnlyTheComputers() async throws {
        serve(); make()
        await until { $0.computers.first?.folders.isEmpty == false }
        let sessions = agents.calls("GET /agents").count
        agents.edit { $0.computers.append(FakeAgents.computer("c2", "Server")) }
        engine.readComputers()
        for _ in 0..<1000 where agents.calls("GET /agents").count == sessions {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        // Those of the new one are read, not those already held.
        XCTAssertEqual(agents.calls("GET /agents").dropFirst(sessions).map { $0.query["computerId"] }, ["c2"])
    }

    func testAReadThatFailsDoesNotEndTheFollowing() async throws {
        agents.computers = [computer("running", version: "0.90.0")]
        serve(); make()
        await until { $0.computers.first?.galopin?.run?.state == .running }
        agents.edit {
            $0.fail["GET /computers"] = .init(status: 500, code: "internal")
            $0.computers = [computer("done", version: "1.0.0")]
        }
        await until("the upgrade's end") { $0.computers.first?.galopin?.run?.state == .done }
    }
}

@MainActor
final class GalopinUpgradeModelTests: CodeModelCase {
    func testAnUpgradeWhoseAnswerWasLostIsReadAgain() async {
        server.on("POST /computers/upgrade", Scripted.problem(504, "computer_did_not_answer"))
        let model = GalopinUpgradeModel(context, computer: "c1")
        let read = await model.start()
        XCTAssertTrue(read)
        XCTAssertTrue(model.unconfirmed)
        XCTAssertNil(model.problem)
    }

    func testStartingAndItsRefusals() async throws {
        server.on("POST /computers/upgrade", Scripted.json(["upgrade": ["state": "running", "targetVersion": "1.0.0",
                                                                        "startedAt": "2026-12-24T09:00:00.000Z"],
                                                            "unconfirmed": true]),
                  Scripted.problem(409, "computer_offline"))
        let model = GalopinUpgradeModel(context, computer: "c1")
        let started = await model.start()
        XCTAssertTrue(started)
        XCTAssertTrue(model.unconfirmed)
        XCTAssertEqual(server.calls("POST /computers/upgrade").first?.body["id"] as? String, "c1")
        let again = await model.start()
        XCTAssertFalse(again)
        XCTAssertEqual(model.problem, .computerOffline)
        XCTAssertFalse(model.unconfirmed)
    }
}
#endif
