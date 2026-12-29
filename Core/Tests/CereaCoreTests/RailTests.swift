#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

private func message(_ id: String, _ role: String, _ text: String, origin: String? = nil, files: [String] = []) -> Message {
    var parts = ""
    if !text.isEmpty {
        parts = String(decoding: try! JSONSerialization.data(withJSONObject: ["id": "p", "type": "text", "text": text, "complete": true]), as: UTF8.self)
    }
    let extra = origin.map { #","origin":"\#($0)""# } ?? ""
    let listed = files.map { #"{"name":"\#($0)","mime":"text/plain"}"# }.joined(separator: ",")
    let json = #"{"id":"\#(id)","role":"\#(role)","parts":[\#(parts)],"updates":[],"files":[\#(listed)],"children":[]\#(extra)}"#
    return try! JSONDecoder().decode(Message.self, from: Data(json.utf8))
}

final class MessageRailTests: XCTestCase {
    func testOnlyWhatTheUserWroteHasAMark() {
        let path = [message("u1", "user", "  Hello\n\nthere "), message("a1", "assistant", "Hi"),
                    message("w", "user", "woken", origin: "wake"), message("u2", "user", "", files: ["a.txt", "b.txt"])]
        let ticked = path.filter(MessageRail.ticked)
        XCTAssertEqual(ticked.map(\.id), ["u1", "u2"])
        XCTAssertEqual(ticked.map(MessageRail.question), ["Hello there", "a.txt, b.txt"])
        XCTAssertEqual(MessageRail.label(String(repeating: "a", count: 90)).count, 81)
    }

    func testAPreviewIsPlainWords() {
        XCTAssertEqual(MessageRail.preview("<think>hidden</think>## A **bold** word and [a link](https://x.example)."),
                       "A bold word and a link.")
        XCTAssertEqual(MessageRail.preview("Keep `2 * 3`, x ** 2 and __init__.\n- one\n- *two*"),
                       "Keep 2 * 3, x ** 2 and __init__. one two")
        XCTAssertEqual(MessageRail.preview("```python\nprint(1)\n```\n| a | b |\n|---|---|\n| 1 | 2 |"),
                       "print(1) a b 1 2")
        XCTAssertEqual(MessageRail.preview("an odd ` mark"), "an odd ` mark")
    }

    func testTheAnswerIsTheFirstWithWordsOfTheSameTurn() {
        let path = [message("u1", "user", "q"), message("a1", "assistant", "<think>only</think>"),
                    message("a2", "assistant", "Yes."), message("u2", "user", "q2")]
        XCTAssertEqual(MessageRail.answer(path, to: "u1"), "Yes.")
        XCTAssertEqual(MessageRail.answer(path, to: "u2"), "")
    }

    func testTheCurrentMarkIsTheTurnAtTheReadingLine() {
        let ticks = ["u1", "u2", "u3", "u4"]
        XCTAssertEqual(MessageRail.current(ticks: ticks, drawn: [("u3", 400), ("u2", 10)], line: 200), 1)
        // None above the line: the one before the first drawn.
        XCTAssertEqual(MessageRail.current(ticks: ticks, drawn: [("u3", 400)], line: 200), 1)
        XCTAssertEqual(MessageRail.current(ticks: ticks, drawn: [("u1", 400)], line: 200), 0)
        XCTAssertEqual(MessageRail.current(ticks: ticks, drawn: [], line: 200), 3)
        XCTAssertNil(MessageRail.current(ticks: [], drawn: [], line: 0))
    }

    func testMarksShrinkAndThenScroll() {
        XCTAssertEqual(MessageRail.fit(count: 10, available: 500).height, 12)
        XCTAssertEqual(MessageRail.fit(count: 100, available: 500).height, 5)
        XCTAssertTrue(MessageRail.fit(count: 250, available: 500).scrolls)
    }

    func testFiveHundredMessagesAreQuick() {
        let path = (0..<500).map { message("m\($0)", $0 % 2 == 0 ? "user" : "assistant", String(repeating: "word **bold** ", count: 500)) }
        let start = Date()
        XCTAssertEqual(path.filter(MessageRail.ticked).map(MessageRail.question).count, 250)
        for i in stride(from: 0, to: 40, by: 2) { _ = MessageRail.answer(path, to: "m\(i)") }
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }
}

/// The rail of a chat whose messages come in pages.
final class RailEngineTests: EngineTestCase {
    /// 120 turns, newest first, 100 to a page.
    private func paged() {
        let turns = 120
        fake.set { [chats] server in
            server.routes = { r in
                guard r.method == "GET", r.route.hasSuffix("conversations/a/messages") else { return chats.handle(r) }
                var all: [[String: Any]] = []
                for i in 0..<(turns * 2) {
                    var m: [String: Any] = ["id": "m\(i)", "role": i % 2 == 0 ? "user" : "assistant", "updates": [], "files": [],
                                            "createdAt": String(format: "2026-12-22T10:%02d:%02d.000Z", i / 60, i % 60),
                                            "children": i + 1 < turns * 2 ? ["m\(i + 1)"] : [],
                                            "parts": [["id": "p", "type": "text", "text": "message \(i)", "complete": true]]]
                    if i > 0 { m["parentId"] = "m\(i - 1)" }
                    if i % 2 == 1 { m["status"] = "done" }
                    all.append(m)
                }
                let newest = Array(all.reversed())
                let from = Int(r.query["cursor"] ?? "0") ?? 0
                let to = min(from + 100, newest.count)
                var page: [String: Any] = ["items": Array(newest[from..<to])]
                if to < newest.count { page["nextCursor"] = String(to) }
                return .json(String(decoding: try! JSONSerialization.data(withJSONObject: page), as: UTF8.self))
            }
        }
    }

    private func pages() -> Int { chats.logged.filter { $0 == "GET /conversations/a/messages" }.count }

    /// The waits of the background reading are held until the test moves the time.
    private func held() async {
        // The page after the first one too: these start from a chat with one page listed.
        pacing = TestPacing(holds: { $0 == 1.5 || $0 == 0.5 || $0 == 0.3 || $0 > 40 })
        engine.suspend()
        make()
        paged()
        await signIn()
        engine.open("a")
        await until { $0.transcript.messages.count == 100 }
    }

    func testTheRestIsReadALittleLaterAndNotWhileTheAppIsAway() async throws {
        await held()
        await pacing.waitForSleeper { $0 == 1.5 }
        XCTAssertEqual(engine.state.transcript.rail.count, 50)
        let before = pages()
        engine.setActive(false)
        pacing.advance(2)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(pages(), before)
        engine.setActive(true)
        await pacing.waitForSleeper { $0 == 1.5 }
        pacing.advance(2)
        await pacing.waitForSleeper { $0 == 0.5 }
        pacing.advance(1)
        await until { $0.transcript.rail.count == 120 }
    }

    func testALeftChatKeepsItsMarksAndReadsAMessageWhenOneIsClicked() async throws {
        await held()
        await pacing.waitForSleeper { $0 == 1.5 }
        pacing.advance(2)
        await pacing.waitForSleeper { $0 == 0.5 }
        pacing.advance(1)
        await until { $0.transcript.rail.count == 120 }
        engine.open("b")
        await until { $0.transcript.messages.count == 2 }
        engine.open("a")
        await until { $0.transcript.rail.count == 120 }
        // The messages were let go: the answer is not there until they are read again.
        XCTAssertEqual(engine.railAnswer("m0"), "")
        // A click does not wait for the time.
        XCTAssertTrue(engine.revealRail("m4"))
        await until { $0.transcript.messages.count == 240 }
        XCTAssertEqual(engine.state.transcript.rail.count, 120)
    }

    func testEveryMessageOfTheUserHasAMarkAndAJumpListsIt() async throws {
        paged()
        await signIn()
        engine.open("a")
        await until { $0.transcript.rail.count == 120 }
        // The transcript itself holds the two newest pages only.
        await until { $0.transcript.messages.count == 200 }
        XCTAssertTrue(engine.state.transcript.hasEarlier)
        XCTAssertEqual(engine.state.transcript.rail.first?.question, "message 0")
        XCTAssertEqual(engine.railAnswer("m0"), "message 1")
        XCTAssertTrue(engine.revealRail("m4"))
        await until { !$0.transcript.hasEarlier }
        XCTAssertEqual(engine.state.transcript.messages.count, 240)
        XCTAssertEqual(engine.state.transcript.rail.count, 120)
        XCTAssertFalse(engine.revealRail("gone"))
    }
}
#endif
