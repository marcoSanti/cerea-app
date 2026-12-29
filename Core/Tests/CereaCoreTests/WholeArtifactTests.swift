#if os(macOS) || os(Linux)
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import CereaCore

/// A version that builds on a deleted one, on a server that sends no whole text with it.
@MainActor
final class WholeArtifactTests: EngineTestCase {
    private func part(_ operation: String, _ extra: [String: Any]) -> [String: Any] {
        ["id": "p-" + operation, "type": "artifact", "identifier": "doc", "operation": operation, "complete": true,
         "artifactType": "text/markdown", "text": ""].merging(extra) { $1 }
    }

    private func reply(_ id: String, after parent: String, _ part: [String: Any]) {
        chats.put(.init(id: id + "-u", parent: parent, role: "user", text: "go on", status: nil), in: "a")
        chats.put(.init(id: id, parent: id + "-u", role: "assistant", text: "", status: "done", parts: [part]), in: "a")
    }

    func testTheNewestVersionsTextIsReadAndLaterUpdatesBuildOnIt() async throws {
        reply("v1", after: "a-a0", part("create", ["deleted": true]))
        reply("v2", after: "v1", part("update", ["edits": [["old": "x", "new": "y"]]]))
        let reads = Counter()
        fake.set { [chats] server in
            server.routes = { r in
                guard r.route == "/conversations/a/artifacts/content" else { return chats.handle(r) }
                // Fails once, for "Try Again".
                if reads.next() == 1 { return .json(#"{"code":"internal","status":500}"#, status: 500) }
                return FakeCerea.Reply(headers: ["Content-Type: text/plain"], body: Data("one two".utf8))
            }
        }
        await signIn()
        engine.open("a")
        await until { $0.transcript.items.wholeKey("doc") != nil }
        let failed = await engine.wholeArtifact("doc")
        XCTAssertNil(failed)
        let text = await engine.wholeArtifact("doc")
        XCTAssertEqual(text, "one two")
        let latest = try XCTUnwrap(engine.state.transcript.items.artifact("doc")?.latest)
        XCTAssertEqual(latest.content, "one two")
        XCTAssertFalse(latest.partial)
        XCTAssertNotNil(engine.state.transcript.items.editable("doc"))
        // Not asked again.
        let again = await engine.wholeArtifact("doc")
        XCTAssertEqual(again, "one two")
        XCTAssertEqual(reads.value, 2)

        reply("v3", after: "v2", part("update", ["edits": [["old": "two", "new": "three"]]]))
        engine.reread()
        await until { $0.transcript.items.artifact("doc")?.versions.count == 3 }
        XCTAssertEqual(engine.state.transcript.items.artifact("doc")?.latest.content, "one three")
        XCTAssertEqual(engine.state.transcript.items.artifact("doc")?.latest.partial, false)
    }

    func testItIsNotAskedForWhereAnotherBranchHoldsTheArtifact() async {
        reply("v1", after: "a-a0", part("create", ["deleted": true]))
        reply("v2", after: "v1", part("update", ["edits": []]))
        // Another answer to the same question, which writes it too.
        chats.put(.init(id: "other", parent: "v1-u", role: "assistant", text: "", status: "done",
                        parts: [part("create", ["text": "elsewhere"])]), in: "a")
        chats.put(.init(id: "v4-u", parent: "v2", role: "user", text: "and", status: nil), in: "a")
        chats.put(.init(id: "v4", parent: "v4-u", role: "assistant", text: "Done", status: "done"), in: "a")
        await signIn()
        engine.open("a")
        await until { !$0.transcript.items.elsewhere.isEmpty }
        XCTAssertEqual(engine.state.transcript.items.artifact("doc")?.latest.partial, true)
        XCTAssertNil(engine.state.transcript.items.wholeKey("doc"))
        let text = await engine.wholeArtifact("doc")
        XCTAssertNil(text)
        XCTAssertFalse(chats.logged.contains { $0.hasSuffix("/artifacts/content") })
    }

    func testAReplyThatWaitsForAnAnswerDoesNotHoldTheTextBack() async {
        versions()
        chats.put(.init(id: "v3-u", parent: "v2", role: "user", text: "and", status: nil), in: "a")
        chats.put(.init(id: "v3", parent: "v3-u", role: "assistant", text: "Which?", status: "awaiting_input"), in: "a")
        await opened()
        await until { $0.transcript.leaf == "v3" }
        XCTAssertEqual(engine.state.transcript.items.resting, ["v3"])
        XCTAssertNotNil(engine.state.transcript.items.wholeKey("doc"))
    }

    func testTheVersionsOwnReplyHoldsItBackWhileItWaits() async {
        reply("v1", after: "a-a0", part("create", ["deleted": true]))
        chats.put(.init(id: "v2-u", parent: "v1", role: "user", text: "on", status: nil), in: "a")
        chats.put(.init(id: "v2", parent: "v2-u", role: "assistant", text: "", status: "awaiting_input",
                        parts: [part("update", ["edits": []])]), in: "a")
        await opened()
        await until { $0.transcript.leaf == "v2" }
        XCTAssertNil(engine.state.transcript.items.wholeKey("doc"))
    }

    func testAChangeToAnArtifactOfAnEarlierPageIsLinkedOnceThatPageIsRead() async throws {
        reply("v1", after: "a-a0", part("create", ["text": "one"]))
        var other = part("create", ["text": "one more"])
        other["identifier"] = "other"
        reply("v2", after: "v1", other)
        reply("v3", after: "v2", part("update", ["edits": [["old": "one", "new": "two"]]]))
        chats.pageSize = 4
        await signIn()
        engine.open("a")
        func card(_ state: LiveState) -> LiveArtifact? {
            state.transcript.messages.first { $0.id == "v3" }?.blocks
                .compactMap { if case .artifact(let card) = $0 { card } else { nil } }.first
        }
        await until { card($0) != nil }
        XCTAssertFalse(engine.state.transcript.items.whole)
        XCTAssertEqual(card(engine.state)?.identifier, "doc")
        XCTAssertEqual(card(engine.state)?.version, -1)
        XCTAssertTrue(engine.state.transcript.items.awaitsHistory(-1))
        XCTAssertEqual(engine.state.transcript.items.artifact("other")?.versions.count, 1)
        engine.loadEarlier()
        await until { $0.transcript.items.whole }
        XCTAssertEqual(card(engine.state)?.version, 2)
        XCTAssertEqual(engine.state.transcript.items.artifact("doc")?.latest.content, "two")
    }

    private func contentReads() -> Int { chats.logged.filter { $0.hasSuffix("/artifacts/content") }.count }
    private func messageReads() -> Int { chats.logged.filter { $0 == "GET /conversations/a/messages" }.count }

    /// Answers the text; `meanwhile` runs before the answer is sent.
    private func serveText(_ meanwhile: @escaping @Sendable () -> Void = {}) {
        fake.set { [chats] server in
            server.routes = { r in
                let answer = chats.handle(r)
                guard r.route == "/conversations/a/artifacts/content" else { return answer }
                _ = chats.handle(r)
                meanwhile()
                return FakeCerea.Reply(headers: ["Content-Type: text/plain"], body: Data("one two".utf8))
            }
        }
    }

    private func versions() {
        reply("v1", after: "a-a0", part("create", ["deleted": true]))
        reply("v2", after: "v1", part("update", ["edits": [["old": "x", "new": "y"]]]))
    }

    private func opened() async {
        await signIn()
        engine.open("a")
        await until { $0.transcript.items.artifact("doc")?.latest.partial == true }
    }

    func testALongChatIsReadWholeWhenTheTextIsNeeded() async throws {
        versions()
        chats.pageSize = 2
        serveText()
        await opened()
        // Not for opening it.
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertFalse(chats.logged.contains { $0.hasSuffix("/artifacts/content") })
        XCTAssertTrue(engine.state.transcript.hasEarlier)
        let text = await engine.wholeArtifact("doc")
        XCTAssertEqual(text, "one two")
        XCTAssertFalse(engine.state.transcript.hasEarlier)
        XCTAssertEqual(engine.state.transcript.items.artifact("doc")?.latest.content, "one two")
    }

    func testABranchInAnUnreadPageIsFoundBeforeTheTextIsAsked() async throws {
        // The first message written again: a branch of its own, older than what is shown.
        chats.add("c", title: "Cherries", turns: [])
        chats.put(.init(id: "o-u", parent: nil, role: "user", text: "first try", status: nil), in: "c")
        chats.put(.init(id: "o", parent: "o-u", role: "assistant", text: "", status: "done",
                        parts: [part("create", ["text": "elsewhere"])]), in: "c")
        chats.put(.init(id: "v-u", parent: nil, role: "user", text: "go", status: nil), in: "c")
        chats.put(.init(id: "v1", parent: "v-u", role: "assistant", text: "", status: "done",
                        parts: [part("create", ["deleted": true])]), in: "c")
        chats.put(.init(id: "w-u", parent: "v1", role: "user", text: "on", status: nil), in: "c")
        chats.put(.init(id: "v2", parent: "w-u", role: "assistant", text: "", status: "done",
                        parts: [part("update", ["edits": []])]), in: "c")
        // The first page and the one read after it leave a page with the other branch.
        chats.pageSize = 2
        await signIn()
        engine.open("c")
        await until { $0.transcript.items.artifact("doc")?.latest.partial == true }
        XCTAssertFalse(engine.state.transcript.hasEarlier)
        XCTAssertTrue(engine.state.transcript.items.unread)
        let text = await engine.wholeArtifact("doc")
        XCTAssertNil(text)
        XCTAssertFalse(engine.state.transcript.items.unread)
        XCTAssertNil(engine.state.transcript.items.wholeKey("doc"))
        XCTAssertFalse(chats.logged.contains { $0.hasSuffix("/artifacts/content") })
    }

    /// The server would fold such an update onto "doc", whatever it calls it.
    func testItIsNotAskedForWhereAnotherBranchHoldsAnyArtifact() async {
        versions()
        var other = part("update", ["edits": []])
        other["identifier"] = "Docs"
        chats.put(.init(id: "other", parent: "v1-u", role: "assistant", text: "", status: "done", parts: [other]), in: "a")
        chats.put(.init(id: "v4-u", parent: "v2", role: "user", text: "and", status: nil), in: "a")
        chats.put(.init(id: "v4", parent: "v4-u", role: "assistant", text: "Done", status: "done"), in: "a")
        serveText()
        await opened()
        let text = await engine.wholeArtifact("doc")
        XCTAssertNil(text)
        XCTAssertEqual(contentReads(), 0)
    }

    func testItIsNotAskedForWhileALaterReplyIsWritten() async {
        versions()
        chats.put(.init(id: "v3-u", parent: "v2", role: "user", text: "more", status: nil), in: "a")
        chats.put(.init(id: "v3", parent: "v3-u", role: "assistant", text: "", status: "running"), in: "a")
        chats.holdReplies = true
        serveText()
        await opened()
        XCTAssertNil(engine.state.transcript.items.wholeKey("doc"))
        let text = await engine.wholeArtifact("doc")
        XCTAssertNil(text)
        XCTAssertEqual(contentReads(), 0)
    }

    func testATextIsDroppedWhenTheChatChangedWhileItWasRead() async {
        versions()
        serveText { [chats] in
            chats.put(.init(id: "v3-u", parent: "v2", role: "user", text: "more", status: nil), in: "a")
            chats.put(.init(id: "v3", parent: "v3-u", role: "assistant", text: "", status: "done", parts: [
                ["id": "p3", "type": "artifact", "identifier": "doc", "operation": "update", "complete": true,
                 "artifactType": "text/markdown", "text": "", "edits": []]]), in: "a")
        }
        await opened()
        let text = await engine.wholeArtifact("doc")
        XCTAssertNil(text)
        XCTAssertEqual(engine.state.transcript.items.artifact("doc")?.versions.count, 3)
        XCTAssertEqual(engine.state.transcript.items.artifact("doc")?.latest.partial, true)
    }

    func testTheChatIsReadAgainInTurnWithARefreshUnderWay() async throws {
        versions()
        serveText()
        await opened()
        let arrived = expectation(description: "held")
        let gate = chats.hold("messages") { arrived.fulfill() }
        engine.reread()
        await fulfillment(of: [arrived], timeout: 10)
        let before = messageReads()
        let text = Task { await engine.wholeArtifact("doc") }
        try await Task.sleep(nanoseconds: 300_000_000)
        // Not beside it: an older page that came last would undo the newer one.
        XCTAssertEqual(messageReads(), before)
        gate.signal()
        let read = await text.value
        XCTAssertEqual(read, "one two")
        XCTAssertEqual(messageReads(), before + 1)
    }

    func testAChatThatWasLeftIsNotReadAgain() async throws {
        versions()
        let gate = DispatchSemaphore(value: 0)
        let arrived = expectation(description: "asked")
        serveText { arrived.fulfill(); gate.wait() }
        await opened()
        let text = Task { await engine.wholeArtifact("doc") }
        await fulfillment(of: [arrived], timeout: 10)
        engine.open("b")
        await until { $0.transcript.phase == .ready && $0.openID == "b" }
        let before = messageReads()
        gate.signal()
        let read = await text.value
        XCTAssertNil(read)
        // Reading it would mark it read.
        XCTAssertEqual(messageReads(), before)
    }
}
#endif
