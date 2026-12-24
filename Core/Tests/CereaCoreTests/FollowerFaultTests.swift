#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// What goes wrong under the `FeedFollower`, an upload, a download and a list.
final class FeedFollowerFaultTests: APITestCase {
    private static let snapshot = frame("snapshot", #"{"replies":[],"approvals":[],"tasks":[]}"#)

    private func states(_ follower: FeedFollower, until count: Int) async -> [FeedUpdate] {
        var out: [FeedUpdate] = []
        for await update in follower.updates() {
            out.append(update)
            if out.count == count { break }
        }
        return out
    }

    func testRetryAfterZeroStillBacksOff() async throws {
        let connections = Counter()
        routes { _ in
            connections.next() < 4 ? .json("{}", status: 429, headers: ["Retry-After: 0"])
                : eventStream { out in out.write(Self.snapshot); out.waitForHangUp() }
        }
        let time = TestPacing()
        _ = await states(FeedFollower(client: client, pacing: time.pacing), until: 1)
        XCTAssertEqual(time.slept.count, 3)
        for (nap, least) in zip(time.slept, [0.49, 0.99, 1.99]) { XCTAssertGreaterThan(nap, least) }
    }

    func testShortConnectionsKeepBackingOffAndALongOneStartsOver() async throws {
        let connections = Counter()
        let time = TestPacing()
        routes { _ in
            let n = connections.next()
            return eventStream { out in
                // The fourth lasts half a minute.
                if n == 4 { time.advance(31) }
                out.write(Self.snapshot)
                if n == 5 { out.waitForHangUp() }
            }
        }
        _ = await states(FeedFollower(client: client, pacing: time.pacing), until: 5)
        let naps = time.slept
        XCTAssertEqual(naps.count, 4)
        for (nap, least) in zip(naps, [0.49, 0.99, 1.99, 0.49]) {
            XCTAssertGreaterThan(nap, least)
            XCTAssertLessThan(nap, least + 0.02)
        }
    }

    func testATokenFileThatCannotBeReadIsTriedAgain() async throws {
        routes { _ in eventStream { out in out.write(Self.snapshot); out.waitForHangUp() } }
        try breakTokenFile()
        let time = TestPacing(holds: { $0 < 1 || $0 > 40 })
        let follower = FeedFollower(client: client, pacing: time.pacing)
        async let first = states(follower, until: 1)
        await time.waitForSleeper { $0 < 1 }
        try mendTokenFile()
        time.advance(1)
        let events = await first.map(\.event)
        XCTAssertEqual(events, [.snapshot])
    }

    func testTheTransportIsInvalidatedWhenItEnds() async throws {
        fake.endAll()
        let follower = FeedFollower(client: client, pacing: TestPacing().pacing)
        _ = await states(follower, until: 5)
        let invalidated = await follower.transport?.isInvalidated
        XCTAssertEqual(invalidated, true)
    }
}

final class TransferFaultTests: APITestCase {
    private let ref = FileVersionRef(conversationID: "c", fileID: "file_1", versionID: "fver_1")
    private var destination: URL { URL(fileURLWithPath: dir + "/got.bin") }

    /// Ranges with an `ETag`, and `If-Range` as the server does: the whole file when it differs.
    /// `sent` is told the size of every body.
    private func serve(_ content: @escaping @Sendable () -> Data, sent: Box<Int>) {
        routes { r in
            let data = content()
            let etag = "\"\(data.first ?? 0)-\(data.count)\""
            let headers = ["Etag: \(etag)"]
            guard let range = r.headers["range"], r.headers["if-range"] == nil || r.headers["if-range"] == etag else {
                sent.add(data.count)
                return .init(headers: headers, body: data)
            }
            let ends = range.dropFirst(6).split(separator: "-").compactMap { Int($0) }
            guard ends[0] < data.count else { return .init(status: 416, headers: ["Content-Range: bytes */\(data.count)"]) }
            let end = min(ends[1], data.count - 1)
            sent.add(end - ends[0] + 1)
            return .init(status: 206, headers: headers + ["Content-Range: bytes \(ends[0])-\(end)/\(data.count)"],
                         body: data[ends[0]...end])
        }
    }

    /// The file changes after the first piece: it starts again, and never arrives whole.
    func testAChangedFileStartsAgainPieceByPiece() async throws {
        let asked = Counter(), sent = Box<Int>()
        serve({ Data(repeating: asked.next() == 1 ? 1 : 2, count: 25) }, sent: sent)
        try await client.download(ref, to: destination, pieceBytes: 10)
        XCTAssertEqual(try Data(contentsOf: destination), Data(repeating: 2, count: 25))
        XCTAssertLessThanOrEqual(sent.all.max() ?? 0, 10)
        XCTAssertTrue(fake.requests.allSatisfy { $0.headers["if-range"] == nil })
        XCTAssertEqual(fake.requests.compactMap { $0.headers["range"] },
                       ["bytes=0-9", "bytes=10-19", "bytes=0-9", "bytes=10-19", "bytes=20-29"])
    }

    func testAFileNowShorterThanWhatIsHeldStartsAgain() async throws {
        serve({ Data(repeating: 3, count: 8) }, sent: Box())
        try Data(repeating: 1, count: 12).write(to: destination.appendingPathExtension("part"))
        try "\"old\"".write(to: destination.appendingPathExtension("part-etag"), atomically: true, encoding: .utf8)
        try await client.download(ref, to: destination, pieceBytes: 10)
        XCTAssertEqual(try Data(contentsOf: destination), Data(repeating: 3, count: 8))
        XCTAssertEqual(fake.requests.compactMap { $0.headers["range"] }, ["bytes=12-21", "bytes=0-9"])
    }

    /// PATCHes are answered 503 at the tries in `fail`, with `Retry-After` when given.
    private func tus(fail: Set<Int>, wait: String? = nil) {
        let tries = Counter(), held = Box<Int>()
        routes { r in
            let offset = held.all.reduce(0, +)
            switch r.method {
            case "POST": return .init(status: 201, headers: ["Location: /chat/api/v3/uploads/up1"])
            case "HEAD": return .init(headers: ["Upload-Offset: \(offset)", "Upload-Length: 20"])
            case "PATCH":
                if fail.contains(tries.next()) {
                    return .json("{}", status: 503, headers: wait.map { ["Retry-After: \($0)"] } ?? [])
                }
                held.add(r.data.count)
                return .init(status: 204, headers: ["Upload-Offset: \(offset + r.data.count)"])
            default:
                return .json(object(["id": "up1", "name": "f", "type": "a/b", "size": 20, "offset": 20, "state": "ready"]))
            }
        }
    }

    private func upload(_ time: TestPacing) async throws {
        let file = URL(fileURLWithPath: dir + "/up.bin")
        try Data(count: 20).write(to: file)
        _ = try await client.upload(file: file, name: "f", type: "a/b", pieceBytes: 10, pacing: time.pacing)
    }

    func testAnUploadToldToWaitZeroStillBacksOff() async throws {
        tus(fail: [1, 2], wait: "0")
        let time = TestPacing()
        try await upload(time)
        XCTAssertEqual(time.slept.count, 2)
        for (nap, least) in zip(time.slept, [0.49, 0.99]) { XCTAssertGreaterThan(nap, least) }
    }

    func testAnUploadThatGetsOnStartsItsBackoffOver() async throws {
        tus(fail: [1, 2, 4])
        let time = TestPacing()
        try await upload(time)
        XCTAssertEqual(time.slept.count, 3)
        XCTAssertLessThan(time.slept.last ?? 100, 0.6)
    }

    func testASendToldToWaitZeroStillBacksOff() async throws {
        let tries = Counter()
        routes { _ in
            tries.next() < 3 ? .json("{}", status: 503, headers: ["Retry-After: 0"])
                : .json(object(["messageId": "u", "replyId": "a", "eventNumber": 1]), status: 202)
        }
        let time = TestPacing()
        _ = try await APISender(client: client, pacing: time.pacing).send(OutgoingMessage(conversationID: "c", text: "hi"))
        XCTAssertEqual(time.slept.count, 2)
        for (nap, least) in zip(time.slept, [0.49, 0.99]) { XCTAssertGreaterThan(nap, least) }
    }

    func testARepeatedCursorDoesNotGoOnForEver() async throws {
        struct Item: Decodable, Sendable, Identifiable { var id: String }
        let calls = Counter()
        let stuck = Box<Bool>()
        let pager = CursorPager<Item> { cursor in
            let n = calls.next()
            if stuck.all.isEmpty { return Page(items: [Item(id: "\(n)")], nextCursor: n < 3 ? "c\(n)" : nil) }
            // The same item and the same cursor, again and again (it ends, so as not to hang).
            return Page(items: [Item(id: "x")], nextCursor: n < 20 ? "same" : nil)
        }
        for _ in 0..<3 { try await pager.loadMore() }
        stuck.add(true)
        try await pager.refresh()
        XCTAssertEqual(calls.value, 5)
    }

    // MARK: What the server sends

    func testAnAnswerWithoutABodyIsNamedByItsStatus() {
        for (status, code): (Int, ErrorCode) in [(410, .gone), (413, .body_too_large), (415, .unsupported_media_type)] {
            XCTAssertEqual(APIError.from(status: status, data: Data(), retryAfter: nil).code, Open(code), "\(status)")
        }
    }

    func testHalfASurrogatePairDoesNotLoseThePartOrTheEvent() async throws {
        routes { _ in
            .json(#"{"items":[{"id":"m","role":"assistant","parts":[{"type":"text","id":"p0","text":"a \ud83d b","complete":true}]}],"nextCursor":null}"#)
        }
        let page = try await client.messages(conversation: "c")
        XCTAssertEqual(page.items.first?.parts.map(\.text), ["a \u{FFFD} b"])

        var fold = ReplyFold()
        _ = fold.apply(ServerSentEvent(event: "partStart", data: #"{"index":0,"part":{"type":"text","id":"p0"}}"#))
        XCTAssertEqual(fold.apply(ServerSentEvent(id: "2", event: "partDelta", data: #"{"id":"p0","text":"x\ude00y"}"#)), .changed)
        XCTAssertEqual(fold.parts.first?.text, "x\u{FFFD}y")
    }

    func testOnlyLoneHalvesAreRepaired() {
        func repaired(_ text: String) -> String { String(decoding: repairingLoneSurrogates(Data(text.utf8)), as: UTF8.self) }
        for kept in [#""\ud83d\ude00""#, #""\\ud83d""#, #""\n \u00e9""#, #""plain""#, #""\u"#] {
            XCTAssertEqual(repaired(kept), kept)
        }
        XCTAssertEqual(repaired(#""\ud83d\ud83d\ude00""#), #""\ufffd\ud83d\ude00""#)
        XCTAssertEqual(repaired(#""\\\uD800""#), #""\\\ufffd""#)
        XCTAssertEqual(repaired(#""\ude00\ud83d""#), #""\ufffd\ufffd""#)
    }

    func testDraftsAreHeldUntilTheCallIsWrittenDown() {
        var fold = ReplyFold()
        func draft(_ id: String, _ text: String) {
            _ = fold.apply(ServerSentEvent(event: "draft", data: #"{"type":"artifactDraft","id":"\#(id)","artifactDraft":{"toolCallId":"t","content":"\#(text)"},"pad":"  "}"#))
        }
        draft("d", "a")
        draft("d", "ab")
        draft("e", "z")
        XCTAssertEqual(fold.drafts.compactMap(\.artifactDraft?.content), ["ab", "z"])
        _ = fold.apply(ServerSentEvent(event: "tool", data: #"{"type":"tool","subtype":"call","id":"t","afterPart":0,"tool":{"uuid":"t"}}"#))
        XCTAssertEqual(fold.drafts, [])
        draft("d", "c")
        _ = fold.apply(ServerSentEvent(event: "end", data: #"{"status":"done"}"#))
        XCTAssertEqual(fold.drafts, [])
    }

    func testTheNewRoutes() async throws {
        routes { r in
            switch (r.method, r.route) {
            case ("POST", "/conversations/c/code-runs/e1"): return .json(#"{"messageId":"m"}"#)
            case ("PATCH", "/conversations/c/tasks/t"):
                return .json(object(["id": "t", "conversationId": "c", "title": "x", "state": "done", "archived": true]))
            case ("POST", "/uploads"): return .init(status: 201, headers: ["Location: /chat/api/v3/uploads/up1"])
            default: return .init(status: 204)
            }
        }
        let answered = try await client.answer(codeRun: "e1", conversation: "c",
                                               CodeRunAnswer(ok: true, stdout: "4", notSent: [.init(name: "n", size: 2)]))
        XCTAssertEqual(answered.messageId, "m")
        let sent = try JSONDecoder().decode(JSONValue.self, from: XCTUnwrap(fake.requests.last).data)
        XCTAssertEqual(sent, .object(["ok": .bool(true), "stdout": .string("4"), "stderr": .string(""), "uploads": .array([]),
                                      "notSent": .array([.object(["name": .string("n"), "size": .int(2)])])]))
        let task = try await client.setArchived(task: "t", conversation: "c", true)
        XCTAssertEqual(task.archived, true)
        XCTAssertEqual(fake.requests.last?.body, #"{"archived":true}"#)
        try await client.setArchived(subAgent: "s", conversation: "c", false)
        try await client.delete(subAgent: "s", conversation: "c")
        try await client.delete(task: "t", conversation: "c")
        XCTAssertEqual(fake.requests.suffix(3).map { "\($0.method) \($0.route)" },
                       ["PATCH /conversations/c/subagents/s", "DELETE /conversations/c/subagents/s",
                        "DELETE /conversations/c/tasks/t"])
        _ = try await client.createUpload(name: "a", type: "b", size: 1, purpose: "code_output")
        XCTAssertEqual(fake.requests.last?.headers["upload-metadata"]?.hasSuffix(",purpose Y29kZV9vdXRwdXQ="), true)
    }
}
#endif
