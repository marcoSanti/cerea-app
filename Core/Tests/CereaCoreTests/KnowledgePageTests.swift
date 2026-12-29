#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// A knowledge base of a `FakeCerea`, with its uploads.
final class FakeKnowledge: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    private var reads = 0
    private var added = false
    private var length = 0

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }
    var sent: [String] { locked { log } }

    static let base = #"{"id":"k1","name":"Protocols","description":null,"documentCounts":{"inProgress":0,"completed":1,"failed":0,"total":1},"stale":false,"owned":true,"role":"owner","project":null,"later":1}"#

    private func document(_ id: String, _ status: String) -> String {
        #"{"id":"\#(id)","createdAt":"2026-01-01T00:00:00Z","status":"\#(status)","title":"\#(id)","filename":"\#(id).txt","hasFile":true,"chunkCount":2,"error":null}"#
    }

    func handle(_ r: FakeCerea.Request) -> FakeCerea.Reply? {
        if r.method != "GET" { locked { log.append("\(r.method) \(r.route) \(r.body)") } }
        switch (r.method, r.route) {
        case ("GET", "/knowledge-bases"): return .json(#"{"items":[\#(Self.base)]}"#)
        case ("GET", "/knowledge-bases/status"):
            return .json(#"{"ready":true,"detail":null,"embeddingModelIds":["e1"],"maxDocumentBytes":64}"#)
        case ("GET", "/knowledge-bases/k1"): return .json(Self.base)
        case ("GET", "/knowledge-bases/k1/documents"):
            // The new one is ready at the third look.
            let (added, reads) = locked { () -> (Bool, Int) in
                if self.added { self.reads += 1 }
                return (self.added, self.reads)
            }
            let new = added ? "," + document("new", reads < 3 ? "embedding" : "ready") : ""
            return .json(#"{"items":[\#(document("old", "ready"))\#(new)]}"#)
        case ("POST", "/uploads"):
            locked { length = Int(r.headers.first { $0.key.lowercased() == "upload-length" }?.value ?? "") ?? 0 }
            return .init(status: 201, headers: ["Location: /chat/api/v3/uploads/up1"])
        case ("PATCH", "/uploads/up1"):
            return .init(status: 204, headers: ["Upload-Offset: \(locked { length })"])
        case ("GET", "/uploads/up1"):
            return .json(#"{"id":"up1","name":"new.txt","type":"text/plain","size":5,"offset":5,"state":"ready","expiresAt":"2027-01-01T00:00:00Z"}"#)
        case ("POST", "/knowledge-bases/k1/documents"):
            locked { added = true }
            return .json(document("new", "pending"), status: 202)
        case ("DELETE", "/knowledge-bases/k1/documents/old"):
            return .json(#"{"code":"forbidden","detail":"Only the owner can change this."}"#, status: 403)
        case ("POST", "/knowledge-bases/k1/shares"):
            return .json(#"{"code":"not_found","detail":"No such user: nobody@example.org"}"#, status: 404)
        case ("POST", "/knowledge-bases/k1/documents/text"): return .json(document("note", "pending"), status: 202)
        default: return nil
        }
    }
}

@MainActor
final class KnowledgePageTests: APITestCase {
    private var server = FakeKnowledge()
    private var page: KnowledgePageModel!

    override func setUp() async throws {
        try await super.setUp()
        server = FakeKnowledge()
        routes { [server] in server.handle($0) }
        page = KnowledgePageModel(PageContext(client: client, engine: nil), pacing: TestPacing().pacing)
        await page.load()
        page.show("k1")
        await page.follow()
    }

    private func until(_ done: () -> Bool) async {
        for _ in 0..<2000 where !done() { try? await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertTrue(done())
    }

    private func file(_ name: String, _ text: String) throws -> URL {
        let url = URL(fileURLWithPath: dir).appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    func testAFileIsUploadedAddedAndFollowedUntilReady() async throws {
        let queue = try XCTUnwrap(page.uploads)
        let before = page.work
        queue.add([try file("new.txt", "hello")])
        await until { queue.items.isEmpty && page.work > before }
        XCTAssertTrue(server.sent.contains { $0.hasPrefix("POST /knowledge-bases/k1/documents") && $0.contains("up1") })
        await page.follow()
        XCTAssertEqual(page.documents.map(\.status), ["ready", "ready"])
    }

    func testAFileTooLargeOrUnreadableIsNotSent() async throws {
        let queue = try XCTUnwrap(page.uploads)
        queue.add([try file("big.txt", String(repeating: "x", count: 65)), URL(fileURLWithPath: dir + "/none")])
        XCTAssertEqual(queue.items.map(\.state), [.tooLarge, .unreadable])
        XCTAssertFalse(queue.active)
        XCTAssertFalse(server.sent.contains { $0.hasPrefix("POST /uploads") })
    }

    func testARefusedRemovalSaysWhyAndKeepsTheDocument() async {
        await page.remove(document: "old")
        XCTAssertNotNil(page.problem)
        XCTAssertEqual(page.documents.map(\.id), ["old"])
    }

    func testSharingWithSomeoneUnknownSaysSo() async {
        let shared = await page.share(kind: "user", principal: "nobody@example.org")
        XCTAssertFalse(shared)
        XCTAssertEqual(page.problem, .server("No such user: nobody@example.org"))
    }

    func testANoteIsNamedByItsFirstLine() async {
        page.noteDraft = "  Buffer recipe\nTris 1 M\n"
        let done = await page.addNote()
        XCTAssertTrue(done)
        XCTAssertTrue(server.sent.contains { $0.contains(#""title":"Buffer recipe""#) })
        XCTAssertEqual(page.noteDraft, "")
    }

    func testOpeningAnotherBaseStopsNoUploadOfTheFirst() async throws {
        let queue = try XCTUnwrap(page.uploads)
        queue.add([try file("new.txt", "hello")])
        page.show("other")
        XCTAssertFalse(page.uploads === queue)
        await until { queue.items.isEmpty && server.sent.contains { $0.hasPrefix("POST /knowledge-bases/k1/documents") } }
        page.show("k1")
        XCTAssertTrue(page.uploads === queue)
    }

    func testANoteThatCannotBeAddedStays() async {
        await page.fill("gone", files: [], note: "Do not lose me")
        XCTAssertNotNil(page.problem)
        page.show("gone")
        XCTAssertEqual(page.noteDraft, "Do not lose me")
    }
}
#endif
