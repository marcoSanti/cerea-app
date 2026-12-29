#if os(macOS) || os(Linux)
import Foundation
import XCTest
@testable import CereaCore

@MainActor
final class CodeReviewTests: CodeModelCase {
    private let ref = AgentRef(computer: "pc", agent: "s")
    private let old = "a\nb\nc\n1\n2\n3\n4\n5\n6\n7\n8\nd\n"
    private let new = "a\nB\nc\n1\n2\n3\n4\n5\n6\n7\n8\nD\n"

    private func change(_ path: String = "x.txt", kind: AgentFileChange.Kind = .modified,
                        old: String? = nil, new: String? = nil) -> AgentFileChange {
        var change = AgentFileChange(path: path, kind: kind)
        change.oldText = old ?? self.old
        change.newText = new ?? self.new
        return change
    }

    private func content(_ text: String, revision: String = "r1") -> FakeCerea.Reply {
        Scripted.json(["path": "x.txt", "kind": "text", "eof": true, "revision": revision, "content": text])
    }

    private func made() async -> ReviewModel {
        server.on("GET /agents/review-marks", json: ["items": [], "nextCursor": NSNull()])
        server.on("PUT /agents/review-marks", Scripted.done)
        return ReviewModel(context, ref: ref, folder: "w", turn: "m1")
    }

    func testRevertingOneChangeWritesTheOtherBack() async {
        let model = await made()
        let file = change()
        await model.load([file])
        XCTAssertEqual(model.hunks(file).count, 2)
        server.on("GET /workspaces/files/content", content(new), content("a\nb\nc\n1\n2\n3\n4\n5\n6\n7\n8\nD\n", revision: "r2"))
        server.on("PUT /workspaces/files/content", json: ["entry": ["name": "x.txt", "path": "x.txt", "type": "file"]])
        await model.revert(file, hunk: model.hunks(file)[0])
        XCTAssertEqual(server.calls("PUT /workspaces/files/content").last?.body["content"] as? String,
                       "a\nb\nc\n1\n2\n3\n4\n5\n6\n7\n8\nD\n")
        XCTAssertEqual(server.calls("PUT /workspaces/files/content").last?.body["baseRevision"] as? String, "r1")
        XCTAssertEqual(model.state(file), .partly)
        await model.revert(file, hunk: model.hunks(file)[1])
        XCTAssertEqual(server.calls("PUT /workspaces/files/content").last?.body["content"] as? String, old)
        XCTAssertEqual(model.state(file), .reverted)
        XCTAssertEqual((server.calls("PUT /agents/review-marks").last?.body["reverted"] as? [String])?.count, 2)
    }

    func testAFileThatChangedSinceIsNotWritten() async {
        let model = await made()
        let file = change()
        await model.load([file])
        server.on("GET /workspaces/files/content", content(new + "more\n"))
        await model.revert(file)
        XCTAssertTrue(model.conflicts.contains("x.txt"))
        XCTAssertTrue(server.calls("PUT /workspaces/files/content").isEmpty)
        XCTAssertNil(model.state(file))
    }

    func testAMadeFileIsRevertedByDeletingItWithTheRevisionRead() async {
        let model = await made()
        let file = change("n.txt", kind: .added, old: "", new: "hi\n")
        await model.load([file])
        XCTAssertFalse(model.canRevert(file, write: true, delete: false))
        await model.revert(file)
        XCTAssertTrue(server.routes.filter { $0.contains("/workspaces/") }.isEmpty)
        server.on("GET /workspaces/files/content", content("hi\n", revision: "r7"))
        server.on("DELETE /workspaces/files/content", Scripted.done)
        await model.deleteCreated(file)
        XCTAssertEqual(server.calls("DELETE /workspaces/files/content").last?.query["baseRevision"], "r7")
        XCTAssertEqual(model.state(file), .reverted)
    }

    func testKeepOnlyMarksAndAMarkOfOtherTextKeepsNoWholeFile() async {
        let model = await made()
        let file = change()
        await model.load([file])
        await model.keep(file, hunk: model.hunks(file)[0])
        await model.keep(file)
        XCTAssertEqual(model.state(file), .kept)
        XCTAssertTrue(server.calls("PUT /workspaces/files/content").isEmpty)
        // The session went on: the first change is still there, the file as a whole was not looked at.
        let later = change(new: new + "e\n")
        await model.load([later])
        XCTAssertNil(model.state(later))
        XCTAssertTrue(model.isKept(later, hunk: model.hunks(later)[0]))
    }

    func testAMarkThatCannotBeStoredIsSaid() async {
        let model = await made()
        server.on("PUT /agents/review-marks", Scripted.problem(500, "internal"))
        let file = change()
        await model.load([file])
        await model.keep(file)
        XCTAssertTrue(model.marksFailed)
        XCTAssertEqual(model.state(file), .kept)
    }

    // MARK: git

    private let state: [String: Any] = ["branch": "main", "changes": [
        ["path": "new.c", "origPath": "old.c", "staged": "renamed"],
        ["path": "m.c", "unstaged": "modified"],
    ]]

    func testTheServersWordsReadAsGitsLetters() {
        XCTAssertEqual(["added", "modified", "deleted", "renamed", "copied", "type_changed", "untracked", "new_one"]
            .map(CodeGitState.letter), ["A", "M", "D", "R", "C", "T", "?", "M"])
        XCTAssertEqual(CodeGitState.letter(nil), "")
    }

    func testADiffIsCutWhenItArrives() async {
        server.on("GET /workspaces/git/diff", json: ["path": "m.c", "before": "a\n", "after": "b\n"])
        let model = GitModel(context, computer: "pc", folder: "w")
        await model.diff("m.c", staged: false)
        XCTAssertEqual(model.hunks[GitModel.diffKey("m.c", staged: false)]?.map(\.added), [1])
    }

    func testUnstagingARenameSendsBothNames() async {
        server.on("GET /workspaces/git", json: state)
        server.on("POST /workspaces/git/stage", Scripted.done)
        let model = GitModel(context, computer: "pc", folder: "w")
        await model.load()
        XCTAssertEqual(model.staged.map(\.path), ["new.c"])
        XCTAssertEqual(model.unstaged.map(\.path), ["m.c"])
        await model.stage(model.staged, staged: false)
        XCTAssertEqual(server.calls("POST /workspaces/git/stage").last?.body["paths"] as? [String], ["new.c", "old.c"])
    }

    func testARefusedCommitKeepsTheMessageAndShowsWhatTheHookPrinted() async {
        server.on("GET /workspaces/git", json: state)
        server.on("POST /workspaces/git/commit",
                  Scripted.problem(422, "commit_failed", details: ["output": "lint: no", "reason": "failed"]),
                  Scripted.json(["commit": "abc", "summary": "fix"]))
        let model = GitModel(context, computer: "pc", folder: "w")
        await model.load()
        XCTAssertFalse(model.canCommit)
        model.message = "fix"
        await model.commit()
        XCTAssertEqual(model.problem, .commitFailed(output: "lint: no", timedOut: false))
        XCTAssertEqual(model.message, "fix")
        await model.commit()
        XCTAssertNil(model.problem)
        XCTAssertEqual(model.committed?.commit, "abc")
        XCTAssertEqual(model.message, "")
    }

    func testAnUnansweredSwitchReadsTheStateAgain() async {
        server.on("GET /workspaces/git", json: state)
        server.on("POST /workspaces/git/branches", Scripted.problem(504, "computer_did_not_answer"))
        let model = GitModel(context, computer: "pc", folder: "w")
        await model.load()
        let done = await model.branch("dev", create: false)
        XCTAssertFalse(done)
        XCTAssertEqual(model.problem, .unsure)
        XCTAssertEqual(server.calls("GET /workspaces/git").count, 2)
    }
}
#endif
