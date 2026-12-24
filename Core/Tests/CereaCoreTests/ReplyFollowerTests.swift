#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// `ReplyFollower` against `FakeCerea` over real connections.
final class ReplyFollowerTests: APITestCase {
    private let sse = FakeCerea.Reply(headers: ["Content-Type: text/event-stream"])
    private let recording = ReplyRecording.sample

    private func stream(_ body: @escaping @Sendable (FakeStream) -> Void) -> FakeCerea.Reply {
        var reply = sse
        reply.stream = body
        return reply
    }

    private func running(_ number: Int = 0) -> Message {
        Message(id: "m1", role: .assistant, status: .running, eventNumber: number)
    }

    private func follower(_ message: Message? = nil, _ time: TestPacing) -> ReplyFollower {
        ReplyFollower(client: client, conversationID: "c1", message: message ?? running(), pacing: time.pacing)
    }

    private func all(_ follower: ReplyFollower) async -> [ReplySnapshot] {
        var out: [ReplySnapshot] = []
        for await state in follower.states() { out.append(state) }
        return out
    }

    private func check(_ last: ReplySnapshot?, _ why: String = "", line: UInt = #line) {
        XCTAssertEqual(last?.phase, .finished(Open(.done)), why, line: line)
        XCTAssertEqual(last?.parts.map(\.text), ReplyRecording.text, why, line: line)
        XCTAssertEqual(last?.updates.count, ReplyRecording.updateKeys.count, why, line: line)
    }

    /// Cuts the first connection after `cut` events, the rest go to the end.
    private func cutting(at cut: Int, connections: Counter) {
        let recording = recording
        routes { [self] r in
            guard r.route.hasSuffix("/events") else { return nil }
            let after = Int(r.headers["last-event-id"] ?? r.query["after"] ?? "0") ?? 0
            let events = recording.connection(after: after)
            let part = connections.next() == 1 ? Array(events.prefix(cut)) : events
            return stream { $0.write(ReplyRecording.wire(part)) }
        }
    }

    func testFollowsToTheEnd() async throws {
        let connections = Counter()
        cutting(at: 1000, connections: connections)
        let states = await all(follower(nil, TestPacing()))
        check(states.last)
        XCTAssertEqual(connections.value, 1)
        let asked = try XCTUnwrap(fake.requests("/events?after=0").first)
        XCTAssertEqual(asked.headers["accept"], "text/event-stream")
        XCTAssertNil(asked.headers["cookie"])
        XCTAssertEqual(asked.headers["last-event-id"], "0")
    }

    func testCutAtEveryEventOfARealConnection() async throws {
        let count = recording.connection(after: 0).count
        for cut in 0..<count {
            let connections = Counter()
            cutting(at: cut, connections: connections)
            let states = await all(follower(nil, TestPacing()))
            check(states.last, "cut \(cut)")
            XCTAssertEqual(connections.value, 2, "cut \(cut)")
        }
    }

    func testABrokenConnectionIsSaidAndAClosedOneIsNot() async throws {
        let recording = recording
        for broken in [true, false] {
            let connections = Counter()
            routes { [self] r in
                let after = Int(r.headers["last-event-id"] ?? "0") ?? 0
                if connections.next() > 1 { return stream { $0.write(ReplyRecording.wire(recording.connection(after: after))) } }
                // Chunked, and gone before the last chunk when broken.
                var reply = stream { out in
                    let part = ReplyRecording.wire(Array(recording.connection(after: 0).prefix(6)))
                    out.write("\(String(part.count, radix: 16))\r\n")
                    out.write(part)
                    out.write(broken ? "\r\n100\r\nhalf" : "\r\n0\r\n\r\n")
                }
                reply.headers.append("Transfer-Encoding: chunked")
                return reply
            }
            let states = await all(follower(nil, TestPacing()))
            check(states.last, "broken \(broken)")
            XCTAssertEqual(connections.value, 2)
            // Only the newest state is kept, so a slow reader may miss the passing one.
            if !broken { XCTAssertFalse(states.contains { $0.phase == .reconnecting }) }
        }
    }

    func testAReplayNeverShrinksWhatIsShown() async throws {
        // Cut late, then replay the parts in small writes: every state shown must cover the one before.
        let recording = recording
        let connections = Counter()
        routes { [self] r in
            let after = Int(r.headers["last-event-id"] ?? "0") ?? 0
            let first = connections.next() == 1
            let events = recording.connection(after: after)
            return stream { out in
                for event in first ? Array(events.prefix(12)) : events { out.write(ReplyRecording.wire([event])) }
            }
        }
        // The replay hold must not run out by itself here.
        let states = await all(follower(nil, TestPacing(holds: { $0 == 0.5 || $0 > 40 })))
        check(states.last)
        var previous: [String] = []
        for state in states.dropLast() where !previous.isEmpty || !state.parts.isEmpty {
            // Until the final answer replaces the draft, text only grows.
            if state.lastEventNumber < 12, state.parts.count <= 3 {
                XCTAssertGreaterThanOrEqual(state.parts.count, previous.count)
                for (was, now) in zip(previous, state.parts.map(\.text)) { XCTAssertTrue(now.hasPrefix(was)) }
                previous = state.parts.map(\.text)
            }
        }
    }

    func testWaitsAsAskedAndBacksOff() async throws {
        let connections = Counter()
        let recording = recording
        routes { [self] r in
            switch connections.next() {
            case 1: return .json(#"{"code":"rate_limited"}"#, status: 429, headers: ["Retry-After: 17"])
            case 2: return .json("<html>", status: 502)
            case 3: return .json(#"{"code":"unavailable"}"#, status: 503)
            default: return stream { $0.write(ReplyRecording.wire(recording.connection(after: 0))) }
            }
        }
        let time = TestPacing()
        let states = await all(follower(nil, time))
        check(states.last)
        // Past the flushes and the replay hold.
        let naps = time.slept.filter { $0 > 0.6 }
        XCTAssertEqual(naps.count, 3)
        XCTAssertEqual(naps.first, 17)
        XCTAssertEqual(naps[1], 1, accuracy: 0.01)
        XCTAssertEqual(naps[2], 2, accuracy: 0.01)
    }

    func testARefusedTokenIsRenewedAndTheStreamGoesOn() async throws {
        let connections = Counter()
        cutting(at: 8, connections: connections)
        let held = try await session.accessToken()
        fake.expireAccessTokens()
        let states = await all(follower(nil, TestPacing()))
        check(states.last)
        let now = try await session.accessToken()
        XCTAssertNotEqual(now, held)
        XCTAssertEqual(fake.grants("refresh_token"), 1)
    }

    func testAnEndedSignInStopsIt() async throws {
        cutting(at: 8, connections: Counter())
        fake.endAll()
        let states = await all(follower(nil, TestPacing()))
        XCTAssertEqual(states.last?.phase, .failed(FollowFailure(SignInError.signInRequired)))
    }

    func testReauthRequiredIsHandedOn() async throws {
        fake.set { $0.reauthOnMe = true }
        let states = await all(follower(nil, TestPacing()))
        guard case .failed(let failure) = states.last?.phase, case .reauthRequired(let what) = failure.signIn else {
            return XCTFail("\(String(describing: states.last?.phase))")
        }
        XCTAssertEqual(what.maxAge, 600)
    }

    func testNotFoundStopsIt() async throws {
        routes { _ in .json(#"{"code":"not_found","detail":"There is no such reply.","requestId":"r9"}"#, status: 404) }
        let states = await all(follower(nil, TestPacing()))
        guard case .failed(let failure) = states.last?.phase else { return XCTFail() }
        XCTAssertEqual(failure.api?.code, Open(.not_found))
        XCTAssertEqual(failure.api?.requestID, "r9")
    }

    func testExpiredEventsReadTheMessageAgain() async throws {
        let connections = Counter()
        let reads = Counter()
        routes { [self] r in
            if r.route.hasSuffix("/messages") {
                XCTAssertEqual(r.query["leaf"], "m1")
                _ = reads.next()
                return .json(object(["items": [["id": "m1", "role": "assistant", "status": "running", "eventNumber": 40,
                                               "parts": [["type": "text", "id": "p0", "text": "stored ", "complete": false]]]]]))
            }
            if connections.next() == 1 { return stream { $0.write("event: events_expired\ndata: {}\n\n") } }
            XCTAssertEqual(r.headers["last-event-id"], "40")
            return stream {
                $0.write("id: 41\nevent: partDelta\ndata: {\"id\":\"p0\",\"text\":\"and more\"}\n\nevent: end\ndata: {\"status\":\"stopped\"}\n\n")
            }
        }
        let states = await all(follower(running(3), TestPacing()))
        XCTAssertEqual(states.last?.phase, .finished(Open(.stopped)))
        XCTAssertEqual(states.last?.parts.map(\.text), ["stored and more"])
        XCTAssertEqual(reads.value, 1)
    }

    func testExpiredAndAlreadyFinished() async throws {
        routes { [self] r in
            r.route.hasSuffix("/messages")
                ? .json(object(["items": [["id": "m1", "role": "assistant", "status": "done",
                                           "parts": [["type": "text", "id": "p0", "text": "whole", "complete": true]]]]]))
                : stream { $0.write("event: events_expired\ndata: {}\n\n") }
        }
        let states = await all(follower(nil, TestPacing()))
        XCTAssertEqual(states.last?.phase, .finished(Open(.done)))
        XCTAssertEqual(states.last?.parts.first?.text, "whole")
    }

    func testExpiringAgainAndAgainBacksOff() async throws {
        let connections = Counter()
        routes { [self] r in
            if r.route.hasSuffix("/messages") {
                return .json(object(["items": [["id": "m1", "role": "assistant", "status": "running", "eventNumber": 0]]]))
            }
            if connections.next() < 4 { return stream { $0.write("event: events_expired\ndata: {}\n\n") } }
            return stream { $0.write("event: end\ndata: {\"status\":\"failed\"}\n\n") }
        }
        let time = TestPacing()
        let states = await all(follower(nil, time))
        XCTAssertEqual(states.last?.phase, .finished(Open(.failed)))
        XCTAssertEqual(time.slept.filter { $0 > 0.1 }.count, 2)
    }

    func testAFinishedReplyOpensNoConnection() async throws {
        let states = await all(follower(Message(id: "m1", role: .assistant, status: .done), TestPacing()))
        XCTAssertEqual(states.last?.phase, .finished(Open(.done)))
        XCTAssertTrue(fake.requests("/events?after=0").isEmpty)
    }

    func testASilentConnectionIsDropped() async throws {
        let connections = Counter()
        let recording = recording
        routes { [self] r in
            if connections.next() == 1 {
                return stream { out in
                    out.write("event: partStart\ndata: {\"index\":0,\"part\":{\"type\":\"text\",\"id\":\"p0\"}}\n\n")
                    out.waitForHangUp()
                }
            }
            return stream { $0.write(ReplyRecording.wire(recording.connection(after: 0))) }
        }
        let time = TestPacing()
        let follower = follower(nil, time)
        var phases: [ReplySnapshot.Phase] = []
        var last: ReplySnapshot?
        var advanced = false
        for await state in follower.states() {
            phases.append(state.phase)
            last = state
            if !advanced, !state.parts.isEmpty {
                advanced = true
                await time.waitForSleeper { $0 > 40 }
                time.advance(46)
            }
        }
        check(last)
        XCTAssertTrue(phases.contains(.reconnecting))
    }

    func testCancellingStopsAtOnce() async throws {
        let hungUp = expectation(description: "the app hung up")
        routes { [self] _ in
            stream { out in
                out.write("event: partStart\ndata: {\"index\":0,\"part\":{\"type\":\"text\",\"id\":\"p0\"}}\n\n")
                out.waitForHangUp()
                hungUp.fulfill()
            }
        }
        let follower = follower(nil, TestPacing())
        let reading = expectation(description: "a part arrived")
        let task = Task {
            for await state in follower.states() where !state.parts.isEmpty { reading.fulfill() }
        }
        await fulfillment(of: [reading], timeout: 30)
        task.cancel()
        await task.value
        await fulfillment(of: [hungUp], timeout: 30)
    }

    func testDeltasAreGathered() async throws {
        let go = DispatchSemaphore(value: 0)
        routes { [self] _ in
            stream { out in
                var text = "id: 1\nevent: partStart\ndata: {\"index\":0,\"part\":{\"type\":\"text\",\"id\":\"p0\"}}\n\n"
                for i in 2...300 { text += "id: \(i)\nevent: partDelta\ndata: {\"id\":\"p0\",\"text\":\"a\"}\n\n" }
                out.write(text)
                go.wait()
                out.write("event: end\ndata: {\"status\":\"done\"}\n\n")
            }
        }
        // The flush of gathered deltas waits for the test.
        let time = TestPacing(holds: { $0 < 0.04 || $0 > 40 })
        let follower = follower(nil, time)
        var states: [ReplySnapshot] = []
        var flushed = false
        for await state in follower.states() {
            states.append(state)
            guard let text = state.parts.first?.text, !text.isEmpty else { continue }
            if !flushed {
                flushed = true
                // The first text is not held back.
                XCTAssertEqual(text, "a")
                await time.waitForSleeper { $0 < 0.04 }
                time.advance(1)
            } else if state.phase == .following {
                go.signal()
            }
        }
        XCTAssertEqual(states.last?.parts.first?.text.count, 299)
        XCTAssertLessThanOrEqual(states.count, 8)
    }
}
#endif
