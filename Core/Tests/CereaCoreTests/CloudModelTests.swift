#if os(macOS) || os(Linux)
import Foundation
import XCTest
@testable import CereaCore

@MainActor
final class CloudModelTests: CodeModelCase {
    private func listing(_ states: [String], limit: Int = 3, access: String? = nil) -> FakeCerea.Reply {
        Scripted.json(["enabled": true, "limit": limit, "used": states.count, "hostAvailable": true,
                       "gatewayAccess": ["available": access == nil, "reason": access as Any? ?? NSNull()],
                       "environments": states.enumerated().map { ["id": "e\($0)", "name": "box\($0)", "state": $1] }])
    }

    func testTheStepOfAnEnvironmentOnItsWayUp() {
        func step(_ state: String, computer: String? = nil, machine: String? = nil) -> CloudStep? {
            CodeCloudEnvironment(id: "e", name: "n", state: state, computerId: computer,
                                 machine: machine.map { .init(state: $0) }).step
        }
        XCTAssertEqual(step("creating"), .creating)
        XCTAssertEqual(step("starting", machine: "running"), .starting)
        XCTAssertEqual(step("starting", computer: "c", machine: "running"), .pairing)
        XCTAssertNil(step("ready", computer: "c"))
        XCTAssertNil(step("stopped"))
    }

    func testLimitAndSignInStopCreating() async {
        server.on("GET /cloud-environments", listing(["ready"], limit: 1), listing([], access: "sign_in_again"))
        let model = CloudModel(context)
        await model.load()
        XCTAssertTrue(model.enabled)
        XCTAssertFalse(model.canCreate)
        await model.load()
        XCTAssertTrue(model.signInAgain)
        XCTAssertFalse(model.canCreate)
    }

    func testWhatIsBeingMadeIsNotDeletedAndWhatIsStartingCanBeStopped() async {
        server.on("GET /cloud-environments", listing(["creating", "starting", "stopped"]))
        let model = CloudModel(context)
        await model.load()
        XCTAssertEqual(model.environments.map(\.canDelete), [false, true, true])
        XCTAssertEqual(model.environments.map(\.canStop), [false, true, false])
        XCTAssertEqual(model.environments.map(\.settled), [false, false, true])
    }

    func testAFailedCreateReadsTheListAgain() async {
        server.on("GET /cloud-environments", listing([]), listing(["starting"]))
        server.on("POST /cloud-environments", Scripted.problem(504, "computer_did_not_answer"))
        let model = CloudModel(context)
        await model.load()
        await model.create(name: "  ")
        XCTAssertNil(server.calls("POST /cloud-environments").last?.body["name"])
        XCTAssertEqual(model.problem, .unsure)
        XCTAssertEqual(model.environments.map(\.state), ["starting"])
        XCTAssertFalse(model.creating)
    }

    func testRestartStopsThenStarts() async {
        server.on("GET /cloud-environments", listing(["ready"]))
        server.on("POST /cloud-environments/stop", Scripted.done)
        server.on("POST /cloud-environments/start", Scripted.done)
        server.on("DELETE /cloud-environments", Scripted.done)
        let model = CloudModel(context)
        await model.load()
        await model.restart("e0")
        XCTAssertEqual(server.routes.filter { $0.hasPrefix("POST") },
                       ["POST /cloud-environments/stop", "POST /cloud-environments/start"])
        await model.delete("e0")
        XCTAssertEqual(server.calls("DELETE /cloud-environments").last?.query["environmentId"], "e0")
        XCTAssertTrue(model.busy.isEmpty)
    }
}
#endif
