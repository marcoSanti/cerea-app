#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

@MainActor
final class CodeFilesTests: CodeModelCase {
    private func model() -> CodeFilesModel { CodeFilesModel(context, computer: "c1", folder: "w1") }
    private func text(_ content: String, revision: String, size: Int? = nil) -> FakeCerea.Reply {
        Scripted.json(["path": "a.txt", "revision": revision, "size": size ?? content.utf8.count, "offset": 0,
                       "length": content.utf8.count, "eof": true, "kind": "text", "mime": "text/plain",
                       "encoding": "utf-8", "content": content])
    }
    private func saved(_ revision: String) -> FakeCerea.Reply {
        Scripted.json(["entry": ["name": "a.txt", "path": "a.txt", "type": "file", "size": 3, "revision": revision]])
    }

    func testTheTreeListsFoldersFirstAndHidesDotFiles() async {
        server.on("GET /workspaces/files", json: ["entries": [
            ["name": "z.txt", "path": "z.txt", "type": "file"], ["name": ".env", "path": ".env", "type": "file"],
            ["name": "src", "path": "src", "type": "directory"]]])
        server.on("GET /workspaces/files/status", json: ["isGitRepo": true, "entries": [["path": "src/x.c", "x": ".", "y": "M"]]])
        let files = model()
        await files.refresh()
        XCTAssertEqual(files.rows.map(\.entry.name), ["src", "z.txt"])
        files.showHidden = true
        XCTAssertEqual(files.rows.map(\.entry.name), ["src", ".env", "z.txt"])
        XCTAssertEqual(files.badges, ["src/x.c": "M", "src": "M"])
    }

    func testSavingSendsTheRevisionThatWasRead() async {
        server.on("GET /workspaces/files/content", text("one", revision: "r1"))
        server.on("PUT /workspaces/files/content", saved("r2"))
        let files = model()
        await files.open("a.txt")
        XCTAssertTrue(files.currentFile?.editable == true)
        files.type("a.txt", "two")
        XCTAssertTrue(files.unsaved)
        await files.save("a.txt")
        XCTAssertEqual(server.calls("PUT /workspaces/files/content").first?.body["baseRevision"] as? String, "r1")
        XCTAssertFalse(files.unsaved)
        XCTAssertEqual(files.currentFile?.revision, "r2")
    }

    func testTypedWordsAreSavedAfterAnotherSignIn() async {
        server.on("GET /workspaces/files/content", text("one", revision: "r1"))
        server.on("PUT /workspaces/files/content", saved("r2"))
        let files = model()
        await files.open("a.txt")
        files.type("a.txt", "two")
        context.close()
        XCTAssertTrue(files.orphaned)
        let refused = await files.saveAll()
        XCTAssertFalse(refused)
        files.rebind(PageContext(client: context.client, engine: nil))
        XCTAssertFalse(files.orphaned)
        let saved = await files.saveAll()
        XCTAssertTrue(saved)
        XCTAssertFalse(files.unsaved)
    }

    func testTypedWordsThrownAwayAreNeverSentWithAnotherSignIn() async {
        server.on("GET /workspaces/files/content", text("one", revision: "r1"))
        server.on("PUT /workspaces/files/content", saved("r2"))
        let files = model()
        await files.open("a.txt")
        files.type("a.txt", "two")
        context.close()
        // Another account signs in: the app throws the words away before anything is rebound.
        files.discardAll()
        XCTAssertFalse(files.unsaved)
        XCTAssertNil(files.currentFile?.draft)
        files.rebind(PageContext(client: context.client, engine: nil))
        let saved = await files.saveAll()
        XCTAssertTrue(saved)
        XCTAssertEqual(server.calls("PUT /workspaces/files/content").count, 0)
    }

    func testAChangedFileIsNotOverwrittenWithoutTheUsersWord() async {
        server.on("GET /workspaces/files/content", text("one", revision: "r1"), text("theirs", revision: "r9"))
        server.on("PUT /workspaces/files/content", Scripted.problem(409, "file_changed"), saved("r10"))
        let files = model()
        await files.open("a.txt")
        files.type("a.txt", "mine")
        await files.save("a.txt")
        XCTAssertEqual(files.currentFile?.theirs, "theirs")
        XCTAssertEqual(files.currentFile?.draft, "mine")
        await files.save("a.txt")
        XCTAssertEqual(server.calls("PUT /workspaces/files/content").count, 1)
        await files.save("a.txt", overwrite: true)
        XCTAssertEqual(server.calls("PUT /workspaces/files/content")[1].body["baseRevision"] as? String, "r9")
        XCTAssertFalse(files.currentFile?.conflicted ?? true)
    }

    func testAChangeOnTheComputerReloadsOnlyWhatHasNoEdits() async {
        server.on("GET /workspaces/files/content", text("one", revision: "r1"), text("new", revision: "r2"))
        server.on("GET /workspaces/files/detail", json: ["entry": ["name": "a.txt", "path": "a.txt", "type": "file", "revision": "r2"]])
        let files = model()
        await files.open("a.txt")
        await files.changed(.paths(["a.txt"]))
        XCTAssertEqual(files.currentFile?.text, "new")
        files.type("a.txt", "mine")
        server.on("GET /workspaces/files/detail", json: ["entry": ["name": "a.txt", "path": "a.txt", "type": "file", "revision": "r3"]])
        server.on("GET /workspaces/files/content", text("newer", revision: "r3"))
        await files.changed(.paths(["a.txt"]))
        XCTAssertEqual(files.currentFile?.draft, "mine")
        XCTAssertEqual(files.currentFile?.conflictRevision, "r3")
    }

    func testAFilePastTheLimitIsReadAndNotEdited() async {
        server.on("GET /workspaces/files/content", text("abc", revision: "r1", size: 3 << 20))
        let files = model()
        await files.open("big.log")
        XCTAssertFalse(files.currentFile?.whole ?? true)
        XCTAssertFalse(files.currentFile?.editable ?? true)
    }

    func testAnUploadAsksOnceAboutWhatIsThere() async throws {
        let folder = URL(fileURLWithPath: dir + "/up/docs")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("a".utf8).write(to: folder.appendingPathComponent("a"))
        try Data("bb".utf8).write(to: folder.appendingPathComponent("b"))
        server.on("POST /workspaces/uploads", Scripted.problem(409, "file_changed"), Scripted.json(["uploadId": "u1"]),
                  Scripted.json(["uploadId": "u2"]))
        server.on("PATCH /workspaces/uploads", Scripted.done)
        server.on("POST /workspaces/uploads/finish", json: ["entry": ["name": "a", "path": "a", "type": "file"]])
        let files = model()
        let task = Task { await files.upload([folder], into: "") }
        await wait("the question") { !files.clash.isEmpty }
        XCTAssertEqual(files.clash, ["docs/a"])
        files.answerClash(true)
        await task.value
        XCTAssertEqual(files.uploads.first?.done, 2)
        XCTAssertEqual(files.uploads.first?.failed, [])
        let starts = server.calls("POST /workspaces/uploads")
        XCTAssertEqual(starts.map { $0.body["overwrite"] as? Bool }, [nil, true, true])
        XCTAssertEqual(starts.first?.body["path"] as? String, "docs/a")
    }

    /// Answers after a moment, so that the test can type while it is on its way.
    private func slow(_ reply: FakeCerea.Reply) -> FakeCerea.Reply {
        var slow = reply
        slow.delay = 0.3
        return slow
    }

    func testWhatIsTypedWhileAChangedFileIsReadAgainStays() async {
        server.on("GET /workspaces/files/content", text("one", revision: "r1"), slow(text("new", revision: "r2")))
        server.on("GET /workspaces/files/detail", json: ["entry": ["name": "a.txt", "path": "a.txt", "type": "file", "revision": "r2"]])
        let files = model()
        await files.open("a.txt")
        let task = Task { await files.changed(.paths(["a.txt"])) }
        await wait("the second read") { server.calls("GET /workspaces/files/content").count == 2 }
        files.type("a.txt", "mine")
        await task.value
        XCTAssertEqual(files.currentFile?.draft, "mine")
        XCTAssertEqual(files.currentFile?.theirs, "new")
        XCTAssertEqual(files.currentFile?.conflictRevision, "r2")
        await files.read("a.txt")
        XCTAssertEqual(files.currentFile?.draft, "mine")
        await files.takeTheirs("a.txt")
        XCTAssertNil(files.currentFile?.draft)
        XCTAssertEqual(files.currentFile?.text, "new")
    }

    func testSavingAllSaysWhatCouldNotBeSaved() async {
        server.on("GET /workspaces/files/content", text("one", revision: "r1"))
        server.on("PUT /workspaces/files/content", Scripted.problem(409, "computer_offline"), saved("r2"))
        let files = model()
        await files.open("a.txt")
        files.type("a.txt", "two")
        let first = await files.saveAll()
        XCTAssertFalse(first)
        XCTAssertEqual(files.currentFile?.draft, "two")
        let second = await files.saveAll()
        XCTAssertTrue(second)
        XCTAssertFalse(files.unsaved)
    }

    func testAPictureIsFetchedToBeShown() async {
        server.on("GET /workspaces/files/content", json: ["path": "p.png", "revision": "r1", "size": 4, "offset": 0,
                                                          "length": 0, "eof": false, "kind": "image", "mime": "image/png",
                                                          "encoding": "none"])
        server.on("GET /workspaces/files/download", .init(headers: ["Content-Type: image/png"], body: Data("\u{89}PNG".utf8)))
        let files = model()
        await files.open("p.png")
        XCTAssertEqual(files.currentFile?.kind, .image)
        XCTAssertEqual(files.currentFile?.image, Data("\u{89}PNG".utf8))
        XCTAssertEqual(server.calls("GET /workspaces/files/download").first?.query["as"], "image")
    }

    func testWhatGitIgnoresShowsOnlyWhenAskedFor() async {
        server.on("GET /workspaces/files", json: ["entries": [
            ["name": "a", "path": "a", "type": "file"], ["name": "out", "path": "out", "type": "file", "ignored": true]]])
        let files = model()
        await files.refresh()
        XCTAssertEqual(files.rows.map(\.entry.name), ["a"])
        XCTAssertEqual(server.calls("GET /workspaces/files").first?.query["ignored"], "true")
        files.showIgnored = true
        XCTAssertEqual(files.rows.map(\.entry.name), ["a", "out"])
    }

    func testTheWatchGoesOnWhileTheComputerIsOffline() {
        XCTAssertFalse(CodeFilesModel.watchIsOver(APIError(status: 409, code: Open(.computer_offline))))
        XCTAssertTrue(CodeFilesModel.watchIsOver(APIError(status: 404, code: Open(.not_found))))
        XCTAssertTrue(CodeFilesModel.watchIsOver(APIError(status: 401, code: Open(.invalid_token))))
    }

    private func local(_ name: String) throws -> URL {
        let url = URL(fileURLWithPath: dir + "/" + name)
        try Data("abc".utf8).write(to: url)
        return url
    }

    func testTwoUploadsThatBothClashAreAskedAboutInTurn() async throws {
        let a = try local("a"), b = try local("b")
        server.on("POST /workspaces/uploads", Scripted.problem(409, "file_changed"))
        let files = model()
        let first = Task { await files.upload([a], into: "") }
        await wait("the first question") { files.clash == ["a"] }
        let second = Task { await files.upload([b], into: "") }
        await wait("both listed") { files.uploads.count == 2 }
        files.answerClash(false)
        await first.value
        await wait("the second question") { files.clash == ["b"] }
        files.answerClash(false)
        await second.value
        XCTAssertEqual(files.uploads.map(\.finished), [true, true])
    }

    func testAnUploadCanBeStoppedAndAFailureSaysWhy() async throws {
        let a = try local("a"), b = try local("b")
        server.on("POST /workspaces/uploads", Scripted.problem(409, "computer_offline"), slow(Scripted.json(["uploadId": "u1"])))
        server.on("DELETE /workspaces/uploads", Scripted.done)
        let files = model()
        await files.upload([a], into: "")
        XCTAssertEqual(files.uploads[0].failed.map(\.reason), [.problem(.computerOffline)])
        let task = Task { await files.upload([b], into: "") }
        await wait("the start") { server.calls("POST /workspaces/uploads").count == 2 }
        files.cancelUpload(files.uploads[1].id)
        await task.value
        XCTAssertTrue(files.uploads[1].stopped)
        XCTAssertEqual(files.uploads[1].done, 0)
        XCTAssertEqual(files.uploads[1].failed, [])
        XCTAssertEqual(server.calls("DELETE /workspaces/uploads").count, 1)
        XCTAssertTrue(server.calls("PATCH /workspaces/uploads").isEmpty)
    }

    func testADownloadIsMarkedAndLeavesWhatIsBesideItAlone() async throws {
        server.on("GET /workspaces/files/download", .init(headers: ["Content-Type: text/plain"], body: Data("new".utf8)))
        let to = URL(fileURLWithPath: dir + "/out.txt"), beside = URL(fileURLWithPath: dir + "/out.txt.part")
        try Data("old".utf8).write(to: to)
        try Data("mine".utf8).write(to: beside)
        var marked: [URL] = []
        context.quarantine = {
            // Before it takes its name: the file of before is still there.
            XCTAssertEqual(try? String(contentsOf: to, encoding: .utf8), "old")
            marked.append($0)
        }
        let entry = CodeFileEntry(name: "out.txt", path: "out.txt", type: "file")
        let problem = await model().download(entry, to: to)
        XCTAssertNil(problem)
        XCTAssertEqual(marked.count, 1)
        XCTAssertTrue(marked[0].lastPathComponent.hasSuffix(".part"))
        XCTAssertEqual(try String(contentsOf: to, encoding: .utf8), "new")
        XCTAssertEqual(try String(contentsOf: beside, encoding: .utf8), "mine")
        try Data("older".utf8).write(to: to)
        context.quarantine = { _ in throw CocoaError(.fileWriteUnknown) }
        let refused = await model().download(entry, to: to)
        XCTAssertNotNil(refused)
        XCTAssertEqual(try String(contentsOf: to, encoding: .utf8), "older", "the user's file stays")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir).filter { $0.hasPrefix(".cerea-") }, [])
    }

    func testSearchSaysWhatItFound() async {
        server.on("GET /workspaces/files/search", json: ["matches": [["path": "a", "line": 3, "column": 1, "text": "x"]], "truncated": true])
        let files = model()
        await files.search("x", inNames: false, regex: true)
        XCTAssertEqual(files.matches.map(\.line), [3])
        XCTAssertTrue(files.searchTruncated)
        XCTAssertEqual(server.calls("GET /workspaces/files/search").first?.query["regex"], "true")
    }

    func testADownloadIsWrittenToTheChosenPlace() async {
        server.on("GET /workspaces/files/download", .init(headers: ["Content-Type: application/zip"], body: Data("zip!".utf8)))
        let files = model()
        let to = URL(fileURLWithPath: dir + "/out.zip")
        let problem = await files.download(CodeFileEntry(name: "src", path: "src", type: "directory"), to: to)
        XCTAssertNil(problem)
        XCTAssertEqual(try? String(contentsOf: to, encoding: .utf8), "zip!")
        XCTAssertEqual(server.calls("GET /workspaces/files/download").first?.query["as"], "zip")
    }
}
#endif
