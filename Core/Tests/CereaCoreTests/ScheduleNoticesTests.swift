import XCTest
@testable import CereaCore

/// Events written by the test onto the feed the engine follows.
private final class FeedScript: @unchecked Sendable {
    private let lock = NSLock()
    private let ready = DispatchSemaphore(value: 0)
    private var lines: [String] = []

    func send(_ name: String, _ data: String) {
        lock.lock()
        lines.append("event: \(name)\ndata: \(data)\n\n")
        lock.unlock()
        ready.signal()
    }

    var reply: FakeCerea.Reply {
        var reply = FakeCerea.Reply(headers: ["Content-Type: text/event-stream"])
        reply.stream = { [self] out in
            out.write("event: snapshot\ndata: {\"replies\":[],\"approvals\":[],\"tasks\":[]}\n\n")
            while ready.wait(timeout: .now() + 3) == .success {
                lock.lock()
                let line = lines.removeFirst()
                lock.unlock()
                out.write(line)
            }
        }
        return reply
    }
}

@MainActor
final class ScheduleNoticesTests: EngineTestCase {
    private let feed = FeedScript()

    private func start(run: String) async {
        fake.set { [chats, feed] fake in
            fake.routes = { request in
                if request.path.hasSuffix("/events") { return feed.reply }
                if request.path.contains("/schedules/detail") {
                    return .json(#"{"id":"s1","name":"Morning briefing","target":{"kind":"chat","chat":{"mode":"new"}},"prompt":"p","recurrence":{"type":"daily","daily":{"at":"08:00"}},"timezone":"UTC","enabled":true}"#)
                }
                if request.path.contains("/schedules/runs") { return .json(#"{"items":[\#(run)]}"#) }
                return chats.handle(request)
            }
        }
        await signIn()
    }

    private func told(_ count: Int) async throws -> [LiveNotification] {
        for _ in 0..<600 where notices.count < count { try await Task.sleep(nanoseconds: 5_000_000) }
        return notices
    }

    func testAScheduledChatIsToldWhenItsReplyEnds() async throws {
        await start(run: #"{"id":"o1","scheduleId":"s1","firedAt":"2026-05-04T06:30:00Z","status":"sent","result":{"kind":"chat","chat":{"conversationId":"b"}}}"#)
        feed.send("schedule_run", #"{"scheduleId":"s1","status":"sent","at":"2026-05-04T06:30:00Z"}"#)
        for _ in 0..<600 where fake.requests("/schedules/runs").isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(notices, [], "the reply is not there yet")
        feed.send("reply", #"{"conversationId":"b","messageId":"m","state":"done"}"#)
        let found = try await told(1)
        XCTAssertEqual(found.map(\.schedule), ["Morning briefing"])
        XCTAssertEqual(found.map(\.chatID), ["b"])
        XCTAssertEqual(found.map(\.kind), [.reply])
    }

    func testARunThatDidNotHappenIsToldAtOnce() async throws {
        await start(run: #"{"id":"o1","scheduleId":"s1","firedAt":"2026-05-04T06:30:00Z","status":"skipped-no-access"}"#)
        feed.send("schedule_run", #"{"scheduleId":"s1","status":"skipped-no-access","at":"2026-05-04T06:30:00Z"}"#)
        let found = try await told(1)
        XCTAssertEqual(found.map(\.kind), [.noAccess])
        XCTAssertEqual(found.map(\.title), ["Morning briefing"])
        XCTAssertEqual(found.map(\.chatID), [""])
    }

    func testABackgroundTaskIsToldOnceWhenItEnds() async throws {
        await start(run: "")
        feed.send("task", #"{"id":"t1","conversationId":"a","state":"running"}"#)
        feed.send("task", #"{"id":"t2","conversationId":"a","state":"cancelled"}"#)
        feed.send("task", #"{"id":"t1","conversationId":"a","state":"failed"}"#)
        feed.send("task", #"{"id":"t1","conversationId":"a","state":"failed"}"#)
        feed.send("task", #"{"id":"t3","conversationId":"b","state":"done"}"#)
        let found = try await told(2)
        XCTAssertEqual(found.map(\.task), ["t1", "t3"])
        XCTAssertEqual(found.map(\.kind), [.failed, .reply])
        XCTAssertEqual(found.first?.title, "Apples")
    }
}
