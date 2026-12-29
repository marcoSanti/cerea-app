#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

final class AgentFollowerTests: APITestCase {
    private typealias F = Frames
    private let ref = AgentRef(computer: "c1", agent: "s1")

    private func snapshotText(_ text: String, id: String) -> String {
        F.text("reset", [:], id: "e:-1") + F.text("message", ["message": F.assistant("a1", [F.part("p0", text)])])
            + F.text("ready", ["hasMore": false], id: id) + F.text("caughtUp", [:])
    }

    private func states(_ follower: AgentFollower,
                        until done: (AgentFollowSnapshot) -> Bool) async -> AgentFollowSnapshot? {
        for await state in follower.states() where done(state) { return state }
        return nil
    }

    func testItResumesWithTheIDItWasGiven() async throws {
        let connections = Counter()
        let seen = Box<String>()
        routes { r in
            guard r.route == "/agents/events" else { return nil }
            seen.add(r.headers["last-event-id"] ?? "none")
            XCTAssertEqual(r.query["computerId"], "c1")
            XCTAssertEqual(r.query["agentId"], "s1")
            let n = connections.next()
            return eventStream { [self] out in
                if n == 1 { out.write(snapshotText("One", id: "ep:4:a%201::k")) }
                else {
                    out.write(F.text("message", ["message": F.assistant("a1", [F.part("p0", "Two")])])
                        + F.text("ready", [:], id: "ep:9:a1::k"))
                    out.waitForHangUp()
                }
            }
        }
        let time = TestPacing(holds: { $0 >= 2 })
        let found = await states(AgentFollower(client: client, ref: ref, pacing: time.pacing)) {
            $0.fold.texts == ["Two"]
        }
        XCTAssertEqual(found?.phase, .live)
        XCTAssertEqual(seen.all, ["none", "ep:4:a%201::k"])
    }

    /// The server reads the session from the computer before it answers.
    func testTheHeadOfTheAnswerIsAwaitedForNinetySeconds() async throws {
        let connections = Counter()
        let gate = DispatchSemaphore(value: 0)
        routes { [self] _ in
            if connections.next() == 1 { gate.wait() }
            return eventStream { out in out.write(snapshotText("Late", id: "e:1")); out.waitForHangUp() }
        }
        let time = TestPacing(holds: { $0 >= 2 })
        let shown = Box<[String]>()
        let follower = AgentFollower(client: client, ref: ref, pacing: time.pacing)
        let reading = Task { for await state in follower.states() where state.fold.loaded { shown.add(state.fold.texts) } }
        while connections.value == 0 { try await Task.sleep(nanoseconds: 5_000_000) }
        // Five waits of 15 seconds: still the first connection.
        for _ in 0..<5 {
            await time.waitForSleeper { $0 == 15 }
            time.advance(15)
        }
        XCTAssertEqual(connections.value, 1)
        gate.signal()
        while shown.all.last != ["Late"] { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(connections.value, 1)
        reading.cancel()
    }

    /// 15 seconds without a byte.
    func testSilenceIsNoticedAfterFifteenSeconds() async throws {
        let connections = Counter()
        let gate = DispatchSemaphore(value: 0)
        routes { r in
            let n = connections.next()
            return eventStream { [self] out in
                if n == 1 { out.write(snapshotText("One", id: "e:1")) }
                out.waitForHangUp()
                gate.signal()
            }
        }
        let time = TestPacing(holds: { $0 >= 2 })
        let follower = AgentFollower(client: client, ref: ref, pacing: time.pacing)
        let phases = Box<AgentFollowSnapshot.Phase>()
        let reading = Task { for await state in follower.states() { phases.add(state.phase) } }
        await time.waitForSleeper { $0 == 15 }
        while !phases.all.contains(.live) { try await Task.sleep(nanoseconds: 5_000_000) }
        time.advance(14)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(connections.value, 1)
        await time.waitForSleeper { $0 <= 15 }
        time.advance(2)
        while connections.value < 2 { time.advance(2); try await Task.sleep(nanoseconds: 20_000_000) }
        reading.cancel()
        XCTAssertTrue(phases.all.contains(.connecting))
    }

    func testAComputerThatIsOfflineIsTriedAgainAndAMissingSessionIsNot() async throws {
        let connections = Counter()
        routes { _ in
            connections.next() < 3
                ? .json(#"{"code":"computer_offline","status":409}"#, status: 409)
                : .json(#"{"code":"not_found","status":404}"#, status: 404)
        }
        let time = TestPacing(holds: { $0 >= 2 })
        let phases = Box<AgentFollowSnapshot.Phase>()
        for await state in AgentFollower(client: client, ref: ref, pacing: time.pacing).states() { phases.add(state.phase) }
        XCTAssertEqual(phases.all.last, .gone)
        XCTAssertEqual(connections.value, 3)
    }

    func testAnOldSignInEndsItAndSaysSo() async throws {
        routes { _ in
            var reply = FakeCerea.Reply.json(#"{"code":"reauth_required","status":401}"#, status: 401)
            reply.headers.append("WWW-Authenticate: Bearer error=\"insufficient_user_authentication\", max_age=\"600\"")
            return reply
        }
        var last: AgentFollowSnapshot.Phase?
        for await state in AgentFollower(client: client, ref: ref, pacing: TestPacing(holds: { $0 >= 2 }).pacing).states() { last = state.phase }
        guard case .lapsed(let renewal) = last else { return XCTFail("\(String(describing: last))") }
        XCTAssertEqual(renewal?.maxAge, 600)

        routes { _ in eventStream { out in out.write(F.text("reauth_required", ["code": "reauth_required"])); out.waitForHangUp() } }
        for await state in AgentFollower(client: client, ref: ref, pacing: TestPacing(holds: { $0 >= 2 }).pacing).states() { last = state.phase }
        XCTAssertEqual(last, .lapsed(nil))
    }

    func testHalfAResetIsNeverShown() async throws {
        let gate = DispatchSemaphore(value: 0)
        routes { [self] r in
            eventStream { out in
                out.write(snapshotText("One", id: "e:1"))
                gate.wait()
                out.write(F.text("reset", [:], id: "e:-1"))
                gate.wait()
                out.write(F.text("message", ["message": F.assistant("a1", [F.part("p0", "Two")])])
                    + F.text("ready", ["hasMore": false], id: "e:2"))
                out.waitForHangUp()
            }
        }
        let time = TestPacing(holds: { $0 >= 2 })
        let shown = Box<[String]>()
        let follower = AgentFollower(client: client, ref: ref, pacing: time.pacing)
        let reading = Task { for await state in follower.states() where state.fold.loaded { shown.add(state.fold.texts) } }
        while shown.all.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
        gate.signal()
        try await Task.sleep(nanoseconds: 100_000_000)
        gate.signal()
        while shown.all.last != ["Two"] { try await Task.sleep(nanoseconds: 5_000_000) }
        reading.cancel()
        XCTAssertFalse(shown.all.contains([]))
    }

    /// A burst makes one state, not one each.
    func testABurstIsGathered() async throws {
        let time = TestPacing(holds: { $0 >= 2 || $0 < 0.1 })
        routes { [self] _ in
            eventStream { out in
                var burst = snapshotText("", id: "e:1")
                for _ in 0..<200 { burst += F.text("partDelta", ["messageId": "a1", "id": "p0", "text": "x"]) }
                out.write(burst)
                out.waitForHangUp()
            }
        }
        let shown = Box<Int>()
        let follower = AgentFollower(client: client, ref: ref, pacing: time.pacing)
        let reading = Task { for await state in follower.states() { shown.add(state.fold.texts.first?.count ?? -1) } }
        await time.waitForSleeper { $0 < 0.1 }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertLessThan(shown.all.count, 4)
        time.advance(1)
        while shown.all.last != 200 { try await Task.sleep(nanoseconds: 5_000_000) }
        reading.cancel()
    }

    func testEarlierMessagesAreAdded() async throws {
        let asked = Box<String>()
        routes { r in
            if r.route == "/agents/messages" {
                asked.add(r.query["before"] ?? "")
                return .json(object(["items": [F.user("u0", "Before")], "hasMore": false]))
            }
            return eventStream { out in
                out.write(F.text("reset", [:]) + F.text("message", ["message": F.user("u1", "Now")])
                    + F.text("ready", ["hasMore": true, "before": "u1"], id: "e:1"))
                out.waitForHangUp()
            }
        }
        let follower = AgentFollower(client: client, ref: ref, pacing: TestPacing(holds: { $0 >= 2 }).pacing)
        var states = follower.states().makeAsyncIterator()
        while let state = await states.next(), !state.fold.loaded {}
        try await follower.loadEarlier()
        while let state = await states.next() { if state.fold.ids == ["u0", "u1"] { break } }
        XCTAssertEqual(asked.all, ["u1"])
    }
}
#endif
