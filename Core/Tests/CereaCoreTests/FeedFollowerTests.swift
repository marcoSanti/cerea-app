#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

final class FeedFollowerTests: APITestCase {
    private func stream(_ body: @escaping @Sendable (FakeStream) -> Void) -> FakeCerea.Reply {
        var reply = FakeCerea.Reply(headers: ["Content-Type: text/event-stream"])
        reply.stream = body
        return reply
    }

    private static func events(_ list: [(String, String)]) -> String {
        list.map { "event: \($0.0)\ndata: \($0.1)\n\n" }.joined()
    }

    private static let snapshot = events([("snapshot", """
        {"replies":[{"conversationId":"c1","messageId":"m1","state":"running"},{"bad":1}],\
        "approvals":[{"id":"a1","conversationId":"c1"}],"tasks":[{"id":"t1","conversationId":"c1","state":"running"}],"agents":[]}
        """)])

    private func collect(until count: Int, _ follower: FeedFollower) async -> [FeedUpdate] {
        var out: [FeedUpdate] = []
        for await update in follower.updates() {
            out.append(update)
            if out.count == count { break }
        }
        return out
    }

    func testSnapshotChangesAndUnknownKinds() async throws {
        routes { [self] _ in
            stream { out in
                out.write(Self.snapshot)
                out.write(Self.events([
                    ("reply", #"{"conversationId":"c2","messageId":"m2","state":"awaiting_input"}"#),
                    ("reply", #"{"conversationId":"c1","messageId":"m1","state":"done"}"#),
                    ("reply", #"{"conversationId":"c2","messageId":"m2","state":"dreaming"}"#),
                    ("agent_session", #"{"id":"s"}"#),
                    ("approval", #"{"id":"a1","conversationId":"c1","state":"closed"}"#),
                    ("approval", #"{"id":"a2","conversationId":"c2","state":"open"}"#),
                    ("approval", #"{"id":"a3","conversationId":"c2","state":"paused"}"#),
                    ("task", #"{"id":"t1","conversationId":"c1","state":"done"}"#),
                    ("schedule_run", #"{"scheduleId":"s1","status":"ok","at":"2026-12-22T10:00:00.000Z"}"#),
                    ("conversation", #"{"conversationId":"c1","change":"renamed"}"#),
                    ("conversation", #"{"conversationId":"c1","change":"exploded"}"#),
                ]))
                out.waitForHangUp()
            }
        }
        let updates = await collect(until: 8, FeedFollower(client: client, pacing: TestPacing().pacing))
        XCTAssertEqual(updates[0].event, .snapshot)
        XCTAssertEqual(updates[0].state.replies.map(\.messageId), ["m1"])
        XCTAssertTrue(updates[0].state.connected)
        let end = updates[7].state
        XCTAssertEqual(end.replies.map(\.messageId), ["m2"])
        XCTAssertEqual(end.replies.first?.state, Open(.awaiting_input))
        XCTAssertEqual(end.approvals.map(\.id), ["a2"])
        XCTAssertTrue(end.tasks.isEmpty)
        XCTAssertEqual(updates[7].event, .conversation(id: "c1", change: Open(.renamed)))
    }

    func testThePlannedCloseReconnectsQuietlyAndTheSnapshotReplaces() async throws {
        let connections = Counter()
        routes { [self] _ in
            let first = connections.next() == 1
            return stream { out in
                if first { out.write(Self.snapshot) } else {
                    out.write(Self.events([("snapshot", #"{"replies":[],"approvals":[],"tasks":[]}"#)]))
                    out.waitForHangUp()
                }
            }
        }
        let time = TestPacing()
        let updates = await collect(until: 2, FeedFollower(client: client, pacing: time.pacing))
        XCTAssertEqual(updates.map(\.event), [.snapshot, .snapshot])
        XCTAssertEqual(updates[1].state, FeedState(connected: true))
        XCTAssertEqual(time.slept.count, 1)
    }

    func testALostServerIsSaidAndRetriedWithBackoff() async throws {
        let connections = Counter()
        routes { [self] _ in
            switch connections.next() {
            case 1: return stream { out in out.write(Self.snapshot); out.waitForHangUp() }
            case 2: return .json("{}", status: 429, headers: ["Retry-After: 9"])
            case 3: return .json("{}", status: 503)
            default: return stream { out in out.write(Self.snapshot); out.waitForHangUp() }
            }
        }
        let time = TestPacing()
        let follower = FeedFollower(client: client, pacing: time.pacing)
        var seen: [FeedEvent] = []
        for await update in follower.updates() {
            seen.append(update.event)
            if seen.count == 1 {
                // The connection goes silent.
                await time.waitForSleeper { $0 > 40 }
                time.advance(46)
            }
            if update.event == .disconnected { XCTAssertFalse(update.state.connected) }
            if seen.count == 3 { break }
        }
        XCTAssertEqual(seen, [.snapshot, .disconnected, .snapshot])
        XCTAssertEqual(time.slept.count, 3)
        XCTAssertEqual(time.slept[1], 9)
    }

    func testAnEndedSignInStopsIt() async throws {
        fake.endAll()
        let updates = await collect(until: 5, FeedFollower(client: client, pacing: TestPacing().pacing))
        XCTAssertEqual(updates.map(\.event), [.failed(FollowFailure(SignInError.signInRequired))])
    }
}
#endif
