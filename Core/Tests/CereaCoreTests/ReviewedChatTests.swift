#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// Faults found in review of the chat.
final class ReviewedChatTests: XCTestCase {
    func testASearchResultIsReadOnce() {
        let found = "1. A page\nhttps://example.com/once\nWords."
        let before = ToolResults.reads
        XCTAssertEqual(ToolResults.webHits(found).map(\.title), ["A page"])
        for _ in 0..<50 { XCTAssertEqual(ToolResults.webHits(found).count, 1) }
        XCTAssertEqual(ToolResults.reads, before + 1)
        // What cannot hold a hit is not read at all.
        XCTAssertEqual(ToolResults.webHits(String(repeating: "1. no address\n", count: 1000)), [])
        XCTAssertEqual(ToolResults.reads, before + 1)
    }

    func testTheExportKeepsBlankLinesInCode() throws {
        let text = "One\n\n\n\nTwo\n\n```py\na\n\n\n\nb\n```\n\n\n\n~~~~\n~~~\n\n\n~~~~\nEnd"
        XCTAssertEqual(ChatExport.spaced(text), "One\n\nTwo\n\n```py\na\n\n\n\nb\n```\n\n~~~~\n~~~\n\n\n~~~~\nEnd")
    }

    func testRecordingsLeftBehindAreRemoved() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("rec-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["dictation-old.m4a", "dictation-now.m4a", "other.m4a", "dictation-note.txt"] {
            try Data("x".utf8).write(to: folder.appendingPathComponent(name))
        }
        Recordings.sweep(folder, keeping: [folder.appendingPathComponent("dictation-now.m4a")])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(),
                       ["dictation-note.txt", "dictation-now.m4a", "other.m4a"])
    }
}

/// The same, through the engine.
final class ReviewedEngineTests: EngineTestCase {
    func testChoicesMadeWhileTheChatIsBeingMadeAreKept() async throws {
        await signIn()
        engine.open(nil)
        let arrived = XCTestExpectation(description: "create")
        let gate = chats.hold("create") { arrived.fulfill() }
        XCTAssertTrue(engine.send("hello"))
        await fulfillment(of: [arrived], timeout: 10)
        engine.setAsks(false)
        engine.setWebSearch(true)
        engine.setKnowledge([.init(id: "kb1", name: "Notes")])
        gate.signal()
        await until { $0.transcript.messages.count == 2 && !$0.composer.streaming }
        let patches = chats.patches.joined()
        XCTAssertTrue(patches.contains("\"toolApproval\":\"always-allow\""), patches)
        XCTAssertTrue(patches.contains("\"webSearch\":true"), patches)
        XCTAssertTrue(patches.contains("kb1"), patches)
    }

    func testWordsTheAppWroteLeaveTheFilesBeingAdded() async throws {
        await signIn()
        engine.open("a")
        await until { $0.transcript.messages.count == 2 }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try Data("x".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        engine.attach([(url: file, type: "text/plain")])
        XCTAssertTrue(engine.sendBare("Continue the background task."))
        XCTAssertEqual(engine.state.composer.attachments.count, 1)
        await until { _ in self.chats.posts.count == 1 }
        XCTAssertFalse(chats.posts[0].contains("uploadIds"), chats.posts[0])
    }

    func testTryAgainWithAnotherModelThatIsRefusedPutsTheModelBack() async throws {
        await signIn()
        engine.open("a")
        await until { $0.transcript.messages.count == 2 }
        chats.refuse = (409, "reply_running")
        engine.retry("a-a0", model: "m2")
        await until { _ in self.chats.patches.count == 2 }
        XCTAssertTrue(chats.patches[0].contains("\"model\":\"m2\""), chats.patches[0])
        XCTAssertTrue(chats.patches[1].contains("\"model\":\"m1\""), chats.patches[1])
        // One that can't be asked again changes nothing.
        engine.retry("a-u0", model: "m2")
        XCTAssertEqual(chats.patches.count, 2)
    }

    func testALateTranscriptAndExportReachNobodyAfterSigningOut() async throws {
        await signIn()
        engine.open("a")
        await until { $0.transcript.messages.count == 2 }
        let arrived = XCTestExpectation(description: "leaf")
        let gate = chats.hold("leaf") { arrived.fulfill() }
        let export = Task { await engine.export(includeToolCalls: false) }
        await fulfillment(of: [arrived], timeout: 10)
        engine.signOut()
        gate.signal()
        let found = await export.value
        XCTAssertNil(found)
        XCTAssertNil(engine.state.notice)
    }
}
#endif
