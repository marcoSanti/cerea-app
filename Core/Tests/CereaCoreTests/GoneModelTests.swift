#if os(macOS) || os(Linux)
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import CereaCore

/// "This chat's model is no longer available" is said only after the lists were read again.
@MainActor
final class GoneModelTests: EngineTestCase {
    private let reads = Counter()

    /// The first read of the models lists m1 alone; `later` answers the others.
    private func serve(model: String, _ later: FakeCerea.Reply) {
        chats.chosen["a"] = model
        let reads = reads
        fake.set { [chats] server in
            server.routes = { r in
                guard r.route == "/models" else { return chats.handle(r) }
                return reads.next() == 1 ? chats.handle(r) : later
            }
        }
    }

    private func list(_ ids: [String]) -> FakeCerea.Reply {
        .json(#"{"items":[\#(ids.map { #"{"id":"\#($0)","name":"\#($0)"}"# }.joined(separator: ","))]}"#)
    }

    private func settle() async throws { try await Task.sleep(nanoseconds: 300_000_000) }

    func testAModelThatTurnsUpIsNeverSaidToBeGone() async throws {
        serve(model: "m2", list(["m1", "m2"]))
        await signIn()
        engine.open("a")
        await until { $0.composer.modelID == "m2" && $0.composer.models.contains { $0.id == "m2" } }
        try await settle()
        XCTAssertFalse(states.contains { $0.composer.modelGone })
        XCTAssertEqual(reads.value, 2)
    }

    func testAModelThatStaysAwayIsSaidToBeGoneAfterOneMoreRead() async throws {
        serve(model: "m2", list(["m1"]))
        await signIn()
        engine.open("a")
        await until { $0.composer.modelGone }
        try await settle()
        XCTAssertEqual(reads.value, 2)
    }

    func testAFailedReadSaysNothing() async throws {
        serve(model: "m2", .json(#"{"code":"internal","status":500}"#, status: 500))
        await signIn()
        engine.open("a")
        // Once it is read: before that the list already names the model.
        await until { $0.composer.modelID == "m2" && $0.transcript.phase == .ready }
        try await settle()
        XCTAssertFalse(states.contains { $0.composer.modelGone })
        // At sign-in, for the chat, and three more times, each after the half minute.
        XCTAssertEqual(reads.value, 5)
        XCTAssertEqual(pacing.slept.filter { $0 > 25 && $0 <= 30 }.count, 3)
    }

    func testAReadThatFailedIsTriedAgainWhileTheChatStaysOpen() async throws {
        chats.chosen["a"] = "m2"
        let reads = reads, gone = list(["m1"])
        fake.set { [chats] server in
            server.routes = { r in
                guard r.route == "/models" else { return chats.handle(r) }
                switch reads.next() {
                case 1: return chats.handle(r)
                case 2: return .json(#"{"code":"internal","status":500}"#, status: 500)
                default: return gone
                }
            }
        }
        await signIn()
        engine.open("a")
        await until { $0.composer.modelGone }
        XCTAssertEqual(reads.value, 3)
    }

    func testAModelOfTheUsersOwnWaitsForTheirList() async throws {
        chats.customFailures = 100
        serve(model: "custom:c9", list(["m1"]))
        await signIn()
        engine.open("a")
        await until { $0.composer.modelID == "custom:c9" }
        try await settle()
        XCTAssertFalse(states.contains { $0.composer.modelGone })
        chats.customFailures = 0
        engine.open("b")
        engine.open("a")
        await until { $0.composer.modelGone }
    }
}
#endif
