#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// A long chat opens with a short first page, and the one before it follows.
final class LongChatTests: EngineTestCase {
    private let limits = Log()

    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        func add(_ line: String) { lock.lock(); all.append(line); lock.unlock() }
        var lines: [String] { lock.lock(); defer { lock.unlock() }; return all }
    }

    /// A line of `count` messages, newest first, as many to a page as is asked for.
    private func serve(_ count: Int) {
        fake.set { [chats, limits] server in
            server.routes = { r in
                guard r.method == "GET", r.route.hasSuffix("conversations/a/messages") else { return chats.handle(r) }
                var all: [[String: Any]] = []
                for i in 0..<count {
                    var m: [String: Any] = ["id": "m\(i)", "role": i % 2 == 0 ? "user" : "assistant", "updates": [], "files": [],
                                            "createdAt": String(format: "2026-12-22T10:%02d:%02d.000Z", i / 60, i % 60),
                                            "children": i + 1 < count ? ["m\(i + 1)"] : [],
                                            "parts": [["id": "p", "type": "text", "text": "message \(i)", "complete": true]]]
                    if i > 0 { m["parentId"] = "m\(i - 1)" }
                    if i % 2 == 1 { m["status"] = "done" }
                    all.append(m)
                }
                let newest = Array(all.reversed())
                let from = Int(r.query["cursor"] ?? "0") ?? 0
                let limit = Int(r.query["limit"] ?? "") ?? 100
                limits.add("\(from) \(limit)")
                let to = min(from + limit, newest.count)
                var page: [String: Any] = ["items": Array(newest[from..<to])]
                if to < newest.count { page["nextCursor"] = String(to) }
                return .json(String(decoding: try! JSONSerialization.data(withJSONObject: page), as: UTF8.self))
            }
        }
    }

    private func open(_ count: Int, holding: @escaping @Sendable (TimeInterval) -> Bool) async {
        pacing = TestPacing(holds: holding)
        engine.suspend()
        make()
        serve(count)
        await signIn()
        engine.open("a")
    }

    func testAShortPageFirstThenTheOneBeforeIt() async {
        await open(60) { $0 == 0.3 || $0 == 1.5 || $0 > 40 }
        await until { $0.transcript.messages.count == 16 }
        XCTAssertEqual(limits.lines, ["0 16"])
        XCTAssertTrue(engine.state.transcript.hasEarlier)
        await pacing.waitForSleeper { $0 == 0.3 }
        pacing.advance(0.4)
        await until { $0.transcript.messages.count == 60 }
        XCTAssertEqual(limits.lines, ["0 16", "16 100"])
        XCTAssertFalse(engine.state.transcript.hasEarlier)
    }

    func testGoingToAnOlderMessageLeavesNoGap() async {
        await open(300) { $0 == 0.3 || $0 == 1.5 || $0 > 40 }
        await until { $0.transcript.messages.count == 16 }
        let found = await engine.reveal("m250", in: "a")
        XCTAssertTrue(found)
        let ids = engine.state.transcript.messages.map(\.id)
        XCTAssertEqual(ids, (184..<300).map { "m\($0)" })
    }
}
#endif
