#if os(macOS) || os(Linux)
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import CereaCore

/// Requests, errors, downloads and uploads against `FakeCerea`.
final class CereaClientTests: APITestCase {
    private func asked(_ route: String) throws -> FakeCerea.Request {
        try XCTUnwrap(fake.requests.last { $0.route == route }, route)
    }

    private func failure<T>(_ body: () async throws -> T) async -> Error? {
        do { _ = try await body(); return nil } catch { return error }
    }

    func testRequestsSayWhatTheContractAsks() async throws {
        routes { r in
            switch (r.method, r.route) {
            case ("GET", "/conversations"): return .json(object(["items": [], "nextCursor": "n"]))
            case ("GET", "/models"): return .json(object(["items": [["id": "org/m", "name": "M"]], "nextCursor": NSNull()]))
            default: return .json(object(["id": "c1", "title": "t", "model": "m"]))
            }
        }
        _ = try await client.conversations(cursor: "a+b", limit: 5, search: "x & \"y\" é", content: false, archived: true)
        let list = try asked("/conversations")
        XCTAssertEqual(list.query, ["cursor": "a+b", "limit": "5", "q": "x & \"y\" é", "content": "false", "archived": "true"])
        XCTAssertNil(list.headers["cookie"])

        let model = try await client.model(id: "org/m")
        XCTAssertEqual(model?.name, "M")
        XCTAssertEqual(try asked("/models").query, ["id": "org/m"])

        _ = try await client.move(conversation: "c1", toProject: nil)
        var patch = try asked("/conversations/c1")
        XCTAssertEqual(patch.method, "PATCH")
        XCTAssertEqual(patch.body, #"{"projectId":null}"#)
        _ = try await client.rename(conversation: "c1", title: "New")
        patch = try asked("/conversations/c1")
        XCTAssertEqual(patch.body, #"{"title":"New"}"#)

        var settings = SettingsPatch()
        settings.setInstructions(nil)
        _ = try await client.changeSettings(settings)
        XCTAssertEqual(try asked("/settings").body, #"{"instructions":null}"#)

        _ = try await client.createConversation(model: "m", idempotencyKey: "key-12345")
        let body = try JSONDecoder().decode(JSONValue.self, from: asked("/conversations").data)
        XCTAssertEqual(body, .object(["model": .string("m"), "idempotencyKey": .string("key-12345")]))

        // An id is one segment.
        _ = try await client.conversation("a/b?c")
        XCTAssertEqual(try asked("/conversations/a%2Fb%3Fc").method, "GET")
        let dots = await failure { try await self.client.conversation("..") }
        XCTAssertEqual((dots as? APIError)?.code, Open(.not_found))
    }

    func testARefusalIsATypedError() async throws {
        routes { _ in
            .json(#"{"code":"rate_limited","detail":"Slow down.","requestId":"r7"}"#, status: 429, headers: ["Retry-After: 12"])
        }
        let error = await failure { try await self.client.settings() }
        XCTAssertEqual(error as? APIError, APIError(status: 429, code: Open(.rate_limited), detail: "Slow down.",
                                                    requestID: "r7", retryAfter: 12))
    }

    func testAnUnreadableAnswerDoesNotQuoteIt() async throws {
        routes { _ in .json(#"{"id":5,"title":"SECRET"}"#) }
        let error = await failure { try await self.client.conversation("c") }
        XCTAssertEqual((error as? APIError)?.code, Open(.bad_response))
        XCTAssertFalse("\(String(describing: error))".contains("SECRET"))
    }

    // MARK: Downloads

    /// A version of `content`, served with ranges, an ETag and `If-Range` as the server does.
    private func serve(_ content: Box<Data>) {
        routes { r in
            let data = content.all.last ?? Data()
            let etag = "\"v\(data.count)-\(data.first ?? 0)\""
            var headers = ["Etag: \(etag)", "Accept-Ranges: bytes"]
            if r.headers["if-none-match"] == etag { return .init(status: 304, headers: headers) }
            if let range = r.headers["range"], !data.isEmpty, r.headers["if-range"] == nil || r.headers["if-range"] == etag {
                let ends = range.dropFirst(6).split(separator: "-").compactMap { Int($0) }
                guard ends[0] < data.count else { return .init(status: 416, headers: ["Content-Range: bytes */\(data.count)"]) }
                let end = min(ends[1], data.count - 1)
                headers.append("Content-Range: bytes \(ends[0])-\(end)/\(data.count)")
                return .init(status: 206, headers: headers, body: data[ends[0]...end])
            }
            return .init(headers: headers, body: data)
        }
    }

    private let ref = FileVersionRef(conversationID: "c", fileID: "file_1", versionID: "fver_1", leaf: "m9")
    private var destination: URL { URL(fileURLWithPath: dir + "/got.bin") }
    private var part: URL { destination.appendingPathExtension("part") }

    func testDownloadsInPiecesAndKnowsWhatItHas() async throws {
        let content = Box<Data>()
        let data = Data((0..<25).map { UInt8($0) })
        content.add(data)
        serve(content)
        let seen = Box<Int>()
        let etag = try await client.download(ref, to: destination, pieceBytes: 10) { received, total in
            XCTAssertEqual(total, 25)
            seen.add(received)
        }
        XCTAssertEqual(try Data(contentsOf: destination), data)
        XCTAssertEqual(seen.all, [10, 20, 25])
        XCTAssertFalse(FileManager.default.fileExists(atPath: part.path))
        let last = try XCTUnwrap(fake.requests.last)
        XCTAssertEqual(last.query, ["leafId": "m9"])
        XCTAssertEqual(last.headers["range"], "bytes=20-29")

        let again = try await client.download(ref, to: destination, ifNoneMatch: etag)
        XCTAssertEqual(again, etag)
        XCTAssertEqual(try Data(contentsOf: destination), data)
    }

    func testAnInterruptedDownloadGoesOn() async throws {
        let content = Box<Data>()
        let data = Data((0..<25).map { UInt8($0) })
        content.add(data)
        serve(content)
        try data.prefix(12).write(to: part)
        try "\"v25-0\"".write(to: destination.appendingPathExtension("part-etag"), atomically: true, encoding: .utf8)
        try await client.download(ref, to: destination, pieceBytes: 100)
        XCTAssertEqual(try Data(contentsOf: destination), data)
        XCTAssertEqual(fake.requests.last?.headers["range"], "bytes=12-111")
    }

    func testChangedContentIsNotJoinedToWhatWasHeld() async throws {
        let content = Box<Data>()
        content.add(Data(repeating: 7, count: 30))
        serve(content)
        try Data(repeating: 1, count: 12).write(to: part)
        try "\"old\"".write(to: destination.appendingPathExtension("part-etag"), atomically: true, encoding: .utf8)
        try await client.download(ref, to: destination, pieceBytes: 10)
        XCTAssertEqual(try Data(contentsOf: destination), Data(repeating: 7, count: 30))
    }

    func testAnEmptyFileAndAVanishedOne() async throws {
        let content = Box<Data>()
        content.add(Data())
        serve(content)
        try await client.download(ref, to: destination)
        XCTAssertEqual(try Data(contentsOf: destination), Data())
        routes { _ in .json(#"{"code":"not_found"}"#, status: 404) }
        let error = await failure { try await self.client.download(self.ref, to: self.destination) }
        XCTAssertEqual((error as? APIError)?.code, Open(.not_found))
    }

    func testThumbnailsAreKept() async throws {
        routes { r in .init(body: Data("png\(r.query["thumb"] ?? "")".utf8)) }
        let cache = ByteCache()
        for _ in 0..<2 {
            let data = try await client.thumbnail(ref, size: .small, contentKey: "k1", cache: cache)
            XCTAssertEqual(data, Data("png160".utf8))
        }
        _ = try await client.thumbnail(ref, size: .small, contentKey: "k2", cache: cache)
        XCTAssertEqual(fake.requests.filter { $0.route.hasSuffix("/content") }.count, 2)
    }

    // MARK: Uploads

    /// A tus server holding one upload. `trouble` answers a PATCH before it is acted on.
    private final class Tus: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = Data()
        var size = 0
        var trouble: [Int] = []
        /// Bytes of the next PATCH to keep before answering 503.
        var keep: Int?
        var data: Data { lock.lock(); defer { lock.unlock() }; return stored }

        func answer(_ r: FakeCerea.Request) -> FakeCerea.Reply {
            lock.lock(); defer { lock.unlock() }
            let headers = ["Tus-Resumable: 1.0.0"]
            switch r.method {
            case "POST":
                size = Int(r.headers["upload-length"] ?? "") ?? -1
                return .init(status: 201, headers: headers + ["Location: /chat/api/v3/uploads/up1"])
            case "HEAD":
                return .init(headers: headers + ["Upload-Offset: \(stored.count)", "Upload-Length: \(size)"])
            case "PATCH":
                if !trouble.isEmpty {
                    return .json(#"{"code":"unavailable"}"#, status: trouble.removeFirst(), headers: ["Retry-After: 3"])
                }
                guard Int(r.headers["upload-offset"] ?? "") == stored.count else {
                    return .json(#"{"code":"conflict"}"#, status: 409)
                }
                if let part = keep {
                    keep = nil
                    stored.append(r.data.prefix(part))
                    return .json(#"{"code":"unavailable"}"#, status: 503)
                }
                stored.append(r.data)
                return .init(status: 204, headers: headers + ["Upload-Offset: \(stored.count)"])
            case "DELETE":
                stored = Data()
                return .init(status: 204, headers: headers)
            default:
                return .json(object(["id": "up1", "name": "a b.txt", "type": "text/plain", "size": size,
                                     "offset": stored.count, "state": stored.count == size ? "ready" : "uploading"]))
            }
        }
    }

    private func file(_ count: Int) throws -> (URL, Data) {
        let data = Data((0..<count).map { UInt8($0 % 251) })
        let url = URL(fileURLWithPath: dir + "/up.txt")
        try data.write(to: url)
        return (url, data)
    }

    func testUploadsInPiecesWithProgress() async throws {
        let tus = Tus()
        routes { tus.answer($0) }
        let (url, data) = try file(25_000)
        let seen = Box<Int>(), ids = Box<String>()
        let done = try await client.upload(file: url, name: "a b.txt", type: "text/plain", pieceBytes: 10_000,
                                           created: { ids.add($0) }) { sent, _ in seen.add(sent) }
        XCTAssertEqual(done.state, Open(.ready))
        XCTAssertEqual(tus.data, data)
        XCTAssertEqual(seen.all, [0, 10_000, 20_000, 25_000])
        XCTAssertEqual(ids.all, ["up1"])
        let create = try XCTUnwrap(fake.requests.first { $0.method == "POST" && $0.route == "/uploads" })
        XCTAssertEqual(create.headers["upload-metadata"],
                       "filename \(Data("a b.txt".utf8).base64EncodedString()),filetype \(Data("text/plain".utf8).base64EncodedString())")
        XCTAssertTrue(fake.requests.filter { $0.method == "PATCH" }.allSatisfy {
            $0.headers["content-type"] == "application/offset+octet-stream" && $0.headers["tus-resumable"] == "1.0.0"
        })
    }

    func testAFailedPieceAsksForTheOffsetAndGoesOn() async throws {
        let tus = Tus()
        tus.trouble = [503, 429]
        tus.keep = 4_000
        routes { tus.answer($0) }
        let (url, data) = try file(25_000)
        let time = TestPacing()
        _ = try await client.upload(file: url, name: "f", type: "text/plain", pieceBytes: 10_000, pacing: time.pacing)
        XCTAssertEqual(tus.data, data)
        XCTAssertEqual(time.slept.prefix(2), [3, 3])
        XCTAssertEqual(fake.requests.filter { $0.method == "HEAD" }.count, 3)
    }

    func testAnUploadGivesUpAndCanBeResumed() async throws {
        let tus = Tus()
        tus.trouble = [503, 503, 503]
        routes { tus.answer($0) }
        let (url, data) = try file(5_000)
        let time = TestPacing()
        let error = await failure {
            try await self.client.upload(file: url, name: "f", type: "text/plain", retries: 2, pacing: time.pacing)
        }
        XCTAssertEqual((error as? APIError)?.status, 503)
        let done = try await client.upload(file: url, name: "f", type: "text/plain", resuming: "up1", pacing: time.pacing)
        XCTAssertEqual(done.offset, 5_000)
        XCTAssertEqual(tus.data, data)
        XCTAssertEqual(fake.requests.filter { $0.method == "POST" && $0.route == "/uploads" }.count, 1)
        try await client.cancelUpload("up1")
        XCTAssertEqual(tus.data, Data())
    }

    func testAnotherFilesUploadIsNotContinued() async throws {
        let tus = Tus()
        tus.size = 99
        routes { tus.answer($0) }
        let (url, _) = try file(10)
        let error = await failure { try await self.client.upload(file: url, name: "f", type: "a/b", resuming: "up1") }
        XCTAssertEqual((error as? APIError)?.code, Open(.conflict))
        XCTAssertTrue(fake.requests.allSatisfy { $0.method != "PATCH" })
    }

    func testARefusedFileIsNotRetried() async throws {
        routes { _ in .json(#"{"code":"file_too_large"}"#, status: 413) }
        let (url, _) = try file(10)
        let time = TestPacing()
        let error = await failure { try await self.client.upload(file: url, name: "f", type: "a/b", pacing: time.pacing) }
        XCTAssertEqual((error as? APIError)?.code, Open(.file_too_large))
        XCTAssertTrue(time.slept.isEmpty)
    }

    func testTranscribesAFile() async throws {
        routes { _ in .json(#"{"text":"ciao"}"#) }
        let (url, data) = try file(100)
        let text = try await client.transcribe(file: url, type: "audio/wav")
        XCTAssertEqual(text, "ciao")
        let sent = try asked("/transcriptions")
        let boundary = try XCTUnwrap(sent.headers["content-type"]?.components(separatedBy: "boundary=").last)
        XCTAssertNotNil(sent.data.range(of: data))
        XCTAssertNotNil(sent.data.range(of: Data("name=\"file\"; filename=\"up.txt\"\r\nContent-Type: audio/wav".utf8)))
        XCTAssertNotNil(sent.data.range(of: Data("\r\n--\(boundary)--\r\n".utf8)))
    }
}
#endif
