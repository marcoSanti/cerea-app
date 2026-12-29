#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// The tools of a `FakeCerea`.
final class FakeTools: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    private var failures: [String: String] = [:]
    private var length = 0

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }
    var sent: [String] { locked { log } }
    /// The next call of this route is refused with this code.
    func refuse(_ route: String, _ code: String) { locked { failures[route] = code } }

    static let run = #"{"id":"r1","tool":"extraction","name":"paper.pdf","type":"application/pdf","size":5,"createdAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z","results":[{"key":"k1","options":{"model":"ocr/large","language":"it","pages":"2-3"},"chars":4,"createdAt":"2026-01-01T00:00:00Z"}]}"#

    func handle(_ r: FakeCerea.Request) -> FakeCerea.Reply? {
        locked { log.append("\(r.method) \(r.route) \(r.body)") }
        if let code = locked({ failures.removeValue(forKey: r.route) }) {
            return .json(#"{"code":"\#(code)","detail":"No."}"#, status: code == "rate_limited" ? 429 : 404)
        }
        switch (r.method, r.route) {
        case ("POST", "/uploads"):
            locked { length = Int(r.headers.first { $0.key.lowercased() == "upload-length" }?.value ?? "") ?? 0 }
            return .init(status: 201, headers: ["Location: /chat/api/v3/uploads/up1"])
        case ("PATCH", "/uploads/up1"):
            return .init(status: 204, headers: ["Upload-Offset: \(locked { length })"])
        case ("GET", "/uploads/up1"):
            return .json(#"{"id":"up1","name":"paper.pdf","type":"application/pdf","size":5,"offset":5,"state":"ready","expiresAt":"2027-01-01T00:00:00Z"}"#)
        case ("DELETE", "/uploads/up1"): return .init(status: 204)
        case ("POST", "/tools/extractions"):
            return .json(##"{"text":"# Title","name":"paper.pdf","cached":false,"run":\##(Self.run),"pages":2,"type":"application/pdf","wholeRead":true,"pagesIgnored":false,"readerFallback":false}"##)
        case ("POST", "/tools/transcripts"):
            return .json(#"{"text":"ciao","name":"talk.m4a","cached":true,"model":"w","language":"it","durationSeconds":61}"#)
        case ("GET", "/tools/runs"): return .json(#"{"items":[\#(Self.run)]}"#)
        case ("GET", "/tools/runs/r1"):
            return .json(##"{"run":\##(Self.run),"result":{"key":"k1","text":"# Old","name":"paper.pdf","model":"ocr/large"}}"##)
        case ("DELETE", "/tools/runs/r1"): return .init(status: 204)
        case ("GET", "/tools/voices"):
            return .json(#"{"voices":[{"id":"a","label":"Ada"},{"id":"b","label":"Ben"}],"defaultVoice":"b"}"#)
        case ("POST", "/tools/speech"):
            return .init(status: 200, headers: ["Content-Type: audio/mpeg"], body: Data("SOUND".utf8))
        default: return nil
        }
    }
}

@MainActor
final class ToolsTests: APITestCase {
    private var server = FakeTools()
    private var context: PageContext!

    override func setUp() async throws {
        try await super.setUp()
        server = FakeTools()
        routes { [server] in server.handle($0) }
        context = PageContext(client: client, engine: nil)
    }

    private func file(_ name: String, _ text: String = "hello") throws -> URL {
        let url = URL(fileURLWithPath: dir).appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func count(_ prefix: String) -> Int { server.sent.filter { $0.hasPrefix(prefix) }.count }

    func testADocumentIsUploadedReadAndKeptThenRunAgainWithoutASecondUpload() async throws {
        let model = ToolRunModel(context, tool: .extraction)
        model.choose(try file("paper.pdf"), maxBytes: 100)
        model.pages = " 2-3 "
        model.run()
        await model.finished()
        XCTAssertEqual(model.result?.text, "# Title")
        XCTAssertEqual(model.result?.wholeRead, true)
        XCTAssertEqual(model.source?.runID, "r1")
        XCTAssertEqual(model.history.items.map(\.id), ["r1"])
        XCTAssertEqual(model.saveName("md"), "paper.md")
        XCTAssertTrue(server.sent.contains { $0.contains(#""pages":"2-3""#) && $0.contains(#""uploadId":"up1""#) })

        model.run()
        await model.finished()
        XCTAssertEqual(count("POST /uploads"), 1)
        XCTAssertTrue(server.sent.contains { $0.contains(#""runId":"r1""#) })
    }

    func testAFailedRunKeepsItsUploadAndSaysWhenTooManyRun() async throws {
        let model = ToolRunModel(context, tool: .extraction)
        model.choose(try file("paper.pdf"), maxBytes: 100)
        server.refuse("/tools/extractions", "rate_limited")
        model.run()
        await model.finished()
        XCTAssertEqual(model.problem, .tooManyRuns)
        XCTAssertNil(model.result)
        model.run()
        await model.finished()
        XCTAssertNil(model.problem)
        XCTAssertEqual(count("POST /uploads"), 1)
    }

    func testAFileTooLargeIsNotSentAndARecordingIsLetGo() throws {
        let model = ToolRunModel(context, tool: .transcription)
        model.choose(try file("big.m4a", "0123456789"), maxBytes: 4)
        XCTAssertEqual(model.problem, .tooLarge(4))
        XCTAssertFalse(model.canRun)

        let recording = try file("rec.m4a")
        model.choose(recording, maxBytes: 100, temporary: true)
        model.clear()
        XCTAssertFalse(FileManager.default.fileExists(atPath: recording.path))
        XCTAssertEqual(count("POST /uploads"), 0)
    }

    func testARecordingIsSentAsOneAndItsLanguageIsAsked() async throws {
        let model = ToolRunModel(context, tool: .transcription)
        model.choose(try file("talk.m4a"), maxBytes: 100)
        model.language = "it"
        model.run()
        await model.finished()
        XCTAssertEqual(model.result?.language, "it")
        XCTAssertEqual(model.result?.durationSeconds, 61)
        XCTAssertEqual(model.saveName("txt"), "talk.txt")
        XCTAssertTrue(server.sent.contains { $0.hasPrefix("POST /tools/transcripts") && $0.contains(#""language":"it""#) })
    }

    func testAKeptRunIsOpenedWithItsOptionsAndDeleted() async throws {
        let model = ToolRunModel(context, tool: .extraction)
        await model.history.load()
        let run = try XCTUnwrap(model.history.items.first)
        await model.open(run)
        XCTAssertEqual(model.result?.text, "# Old")
        XCTAssertEqual(model.pages, "2-3")
        XCTAssertEqual(model.reader, "ocr/large")
        XCTAssertEqual(model.source?.runID, "r1")
        await model.delete(run)
        XCTAssertNil(model.source)
        XCTAssertNil(model.result)
        XCTAssertEqual(model.history.items, [])
    }

    func testSpeechUsesTheDefaultVoiceAndCanBeStopped() async throws {
        let model = SpeechModel(context)
        await model.choose(model: "tts")
        XCTAssertEqual(model.voice, "b")
        model.speed = "1,5"
        XCTAssertFalse(model.canRun)
        model.text = "Buongiorno"
        model.run(maxCharacters: 100)
        await model.finished()
        XCTAssertEqual(model.audio?.data, Data("SOUND".utf8))
        XCTAssertEqual(model.audio?.speed, 1.5)
        XCTAssertEqual(model.audio?.name, "speech.mp3")
        model.speed = "9"
        XCTAssertFalse(model.canRun)

        model.speed = "1"
        model.run(maxCharacters: 100)
        model.cancel()
        XCTAssertFalse(model.busy)
        XCTAssertNil(model.audio)
    }
}
#endif
