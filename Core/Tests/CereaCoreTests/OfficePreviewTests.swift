#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

private let ref = FileVersionRef(conversationID: "c1", fileID: "f1", versionID: "v1", leaf: "m9")
private let preview = "/conversations/c1/files/f1/versions/v1/preview"

private func request(_ content: String = "1/", tries: Int = 0, version: String = "v1", leaf: String? = "m9")
    -> OfficePreview.Request {
    var ref = ref
    ref.versionID = version
    ref.leaf = leaf
    return OfficePreview.Request(ref: ref, content: content, tries: tries)
}

final class OfficePreviewChoiceTests: XCTestCase {
    func testEndingsOfOfficeFiles() {
        for name in ["a.docx", "Deck.PPTX", "folder/x.xlsm", "n.odg", "old.doc", "k.key"] {
            XCTAssertTrue(OfficePreview.makes(name), name)
        }
        for name in ["a.pdf", "a.csv", "a.md", "docx", "a.docx.png", ""] {
            XCTAssertFalse(OfficePreview.makes(name), name)
        }
    }

    func testWhatStandsInThePanel() {
        let pdf = URL(fileURLWithPath: "/tmp/p.pdf")
        let wanted = request()
        func shown(_ answer: OfficePreview.Answer) -> OfficePreview.Shown {
            OfficePreview.shown(offered: true, wanted: wanted, answered: .init(wanted, answer))
        }
        XCTAssertEqual(shown(.made(pdf)), .pdf(pdf))
        XCTAssertEqual(shown(.cannot), .simplified(tryAgain: false))
        XCTAssertEqual(shown(.failed), .simplified(tryAgain: true))
        XCTAssertEqual(shown(.withheld), .withheld)
        XCTAssertEqual(shown(.gone), .gone)
        XCTAssertEqual(OfficePreview.shown(offered: true, wanted: wanted, answered: nil), .opening)
        // The content is not yet named.
        XCTAssertEqual(OfficePreview.shown(offered: true, wanted: nil, answered: .init(wanted, .made(pdf))), .opening)
        XCTAssertEqual(OfficePreview.shown(offered: false, wanted: nil, answered: nil), .simplified(tryAgain: false))
    }

    func testAnAnswerForAnotherRequestIsNotShown() {
        let answered = OfficePreview.Answered(request(), .made(URL(fileURLWithPath: "/tmp/p.pdf")))
        for wanted in [request(version: "v2"), request("2/"), request(tries: 1)] {
            XCTAssertEqual(OfficePreview.shown(offered: true, wanted: wanted, answered: answered), .opening)
        }
        // Another leaf is the same file.
        XCTAssertEqual(request(leaf: "m10"), request())
    }

    func testWhatARefusalSays() {
        func answer(_ status: Int, _ code: ErrorCode) -> OfficePreview.Answer {
            OfficePreview.answer(for: APIError(status: status, code: Open(code)))
        }
        XCTAssertEqual(answer(404, .not_found), .cannot)
        XCTAssertEqual(answer(415, .unsupported_file_type), .cannot)
        XCTAssertEqual(answer(413, .file_too_large), .cannot)
        XCTAssertEqual(answer(403, .file_withheld), .withheld)
        XCTAssertEqual(answer(410, .gone), .gone)
        XCTAssertEqual(answer(503, .unavailable), .failed)
        XCTAssertEqual(answer(504, .upstream_timeout), .failed)
        XCTAssertEqual(answer(502, .upstream_error), .failed)
        XCTAssertEqual(answer(429, .rate_limited), .failed)
        XCTAssertEqual(OfficePreview.answer(for: SignInError.unavailable(retryAfter: nil)), .failed)
    }
}

final class OfficePreviewCallTests: APITestCase {
    private func pdfReply(_ text: String = "%PDF-1.7 sample") -> FakeCerea.Reply {
        .init(headers: ["Content-Type: application/pdf"], body: Data(text.utf8))
    }

    func testThePDFIsWrittenToTheFile() async throws {
        let seen = Box<FakeCerea.Request>()
        let reply = pdfReply()
        routes { seen.add($0); return $0.route == preview ? reply : nil }
        let file = URL(fileURLWithPath: dir + "/p.pdf")
        try await client.downloadFilePreview(ref, to: file)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "%PDF-1.7 sample")
        XCTAssertEqual(seen.all.first?.query["leafId"], "m9")
        XCTAssertNil(seen.all.first?.headers["range"])
    }

    func testWhatIsNotAPDFIsNotKept() async throws {
        let reply = pdfReply("<html>starting</html>")
        routes { $0.route == preview ? reply : nil }
        let file = URL(fileURLWithPath: dir + "/p.pdf")
        do {
            try await client.downloadFilePreview(ref, to: file)
            XCTFail("taken for a PDF")
        } catch {
            XCTAssertEqual(OfficePreview.answer(for: error), .failed)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    @MainActor func testKeptByVersionAndContent() async throws {
        let asked = Counter()
        let reply = pdfReply()
        routes {
            guard $0.route == preview else { return nil }
            _ = asked.next()
            return reply
        }
        let context = PageContext(client: client, engine: nil)
        context.scratch = URL(fileURLWithPath: dir + "/downloads")
        guard case .made(let first)? = await context.officePreview(request()) else { return XCTFail("no PDF") }
        let again = await context.officePreview(request(tries: 1))
        XCTAssertEqual(again, .made(first))
        XCTAssertEqual(asked.value, 1)
        guard case .made(let rewritten)? = await context.officePreview(request("2/")) else { return XCTFail("no PDF") }
        XCTAssertNotEqual(rewritten, first)
        XCTAssertEqual(asked.value, 2)

        context.close()
        let closed = await context.officePreview(request("3/"))
        XCTAssertNil(closed)
        XCTAssertEqual(asked.value, 2)
    }

    @MainActor func testARefusalIsSaidAndNothingKept() async throws {
        routes {
            $0.route == preview
                ? .json(object(["code": "upstream_timeout", "status": 504, "detail": "Too long."]), status: 504)
                : nil
        }
        let context = PageContext(client: client, engine: nil)
        context.scratch = URL(fileURLWithPath: dir + "/downloads")
        let answer = await context.officePreview(request())
        XCTAssertEqual(answer, .failed)
        // Asked again, not remembered.
        let again = await context.officePreview(request())
        XCTAssertEqual(again, .failed)
    }
}
#endif
