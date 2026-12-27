#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// What is kept of a chat must never show something else than building it anew would.
final class TranscriptCacheTests: XCTestCase {
    private let cache = TranscriptCache()
    private var builder = TranscriptBuilder()
    private var messages: [Message] = []

    private func check(_ step: String, file: StaticString = #filePath, line: UInt = #line) {
        let tree = MessageTree(messages)
        var kept = builder
        kept.cache = cache
        var fresh = builder
        fresh.cache = nil
        // Twice: what the first call kept is what the second one takes.
        for round in 1...2 {
            XCTAssertEqual(kept.messages(tree: tree, path: messages), fresh.messages(tree: tree, path: messages),
                           "\(step), \(round)", file: file, line: line)
        }
    }

    private func user(_ id: String, _ text: String) -> Message {
        Message(id: id, role: .user, parts: [MessagePart(id: "p", type: .text, text: text, complete: true)])
    }

    private func reply(_ id: String, _ parts: [MessagePart], status: ReplyStatus = .done) -> Message {
        Message(id: id, role: .assistant, parts: parts, status: status)
    }

    private func text(_ id: String, _ text: String) -> MessagePart {
        MessagePart(id: id, type: .text, text: text, complete: true)
    }

    private func artifact(_ text: String, update: [(String, String)]? = nil) -> MessagePart {
        var part = MessagePart(id: "art", type: .artifact, text: text, complete: true)
        part.identifier = "page"
        part.operation = Open(update == nil ? .create : .update)
        part.edits = update.map { $0.map { TextEdit(old: $0.0, new: $0.1) } }
        return part
    }

    private func decode<T: Decodable>(_ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    private func ask(_ id: String, message: String) throws -> Approval {
        try decode("""
            {"id":"\(id)","conversationId":"c","messageId":"\(message)","kind":"tool","title":"Run it?",
             "notes":[],"facts":[],"risks":[],"fields":[],"actions":[{"label":"Allow","action":"accept"}]}
            """)
    }

    func testWhatIsKeptIsWhatWouldBeBuilt() throws {
        builder.conversationID = "c"
        let asked: ReplyUpdate = try decode(#"""
            {"type":"elicitation","id":"e1","afterPart":1,
             "elicitation":{"elicitationId":"q1","request":{"elicitationId":"q1","message":"Run it?"}}}
            """#)
        var second = reply("a2", [text("t", "Second.")])
        second.updates = [asked]
        messages = [user("u1", "Make a page"), reply("a1", [artifact("<p>one</p>")]),
                    user("u2", "Change it"), reply("a2", [artifact("", update: [("one", "two")])]),
                    user("u3", "Ask me"), second]
        messages[5].id = "a3"
        check("at first")

        // The page changes in an earlier message: the later one edits what is there now.
        messages[1].parts = [artifact("<p>one more</p>")]
        check("artifact updated")

        messages[2].artifactEdits = [try decode(#"{"id":"e","identifier":"page","content":"<p>one by hand</p>"}"#)]
        check("edited by hand")
        messages[2].artifactEdits = []
        check("the hand edit undone")

        builder.approvals = [try ask("q1", message: "a3")]
        check("an ask opened")
        builder.answering = ["q1"]
        check("its answer on the way")
        let open = builder.approvals[0]
        builder.approvals = []
        builder.answering = []
        builder.answered = [(open, .allowed)]
        check("answered")
        builder.answered = [(open, .denied)]
        check("answered differently")
        builder.answered = []
        check("the answer cleared")

        builder.unsent = ["u2": .offline]
        check("a message not sent")
        builder.unsent = [:]
        check("then sent")

        messages[1].status = Open(.done)
        messages[1].stats = try decode(#"{"model":"m1"}"#)
        builder.modelNames = ["m1": "Model One"]
        check("a model named")
        builder.modelNames = ["m1": "Model 1"]
        check("the model renamed")

        messages[1].parts.append(text("more", "A word after."))
        check("a changed message")

        messages.removeFirst(2)
        check("a shortened path")

        messages[1].status = Open(.running)
        messages[1].eventNumber = 3
        check("a reply being written")
        builder.drafts = [messages[1].id: [try decode(#"""
            {"type":"artifactDraft","id":"d","artifactDraft":{"toolCallId":"x","identifier":"new","content":"<p>"}}
            """#)]]
        check("a draft of an artifact")
        builder.drafts = [:]
        messages[1].status = Open(.done)
        messages[1].eventNumber = nil
        check("the reply finished")

        let call: ReplyUpdate = try decode(#"""
            {"type":"tool","subtype":"call","id":"u1","afterPart":0,"tool":{"uuid":"t1","call":{"name":"search","parameters":{"q":"x"}}}}
            """#)
        messages[1].updates = [call]
        check("a tool called")
        messages[1].updates.append(try decode(#"""
            {"type":"tool","subtype":"result","id":"u2","afterPart":0,"tool":{"uuid":"t1","result":{"status":"success","message":"found"}}}
            """#))
        check("its result came late")

        messages[0].files = [try decode(#"{"fileId":"f","versionId":"v","name":"a.png","mime":"image/png"}"#)]
        check("a picture")
        builder.thumbnail = { _ in Data([1]) }
        check("its thumbnail came")
        builder.thumbnail = { _ in nil }
        check("and was let go")

        XCTAssertFalse(cache.built.isEmpty)
    }

    /// A reply being written below a chat of pictures builds neither them nor what follows them.
    func testAMessageWithPicturesIsBuiltAgainOnlyWhenItsThumbnailsChange() throws {
        builder.conversationID = "c"
        var shown = reply("a1", [artifact("<p>\u{2018}one\u{2019}</p>")])
        shown.files = [try decode(#"{"fileId":"f","versionId":"v","name":"a.png","mime":"image/png"}"#)]
        messages = [user("u1", "Draw"), shown, user("u2", "Change it"), reply("a2", [artifact("", update: [("'one'", "two")])])]
        var thumbnails: [String: Data] = [:]
        func builds(_ step: String) -> [String] {
            builder.thumbnail = { [thumbnails] in thumbnails[$0] }
            let before = cache.built.count
            check(step)
            return Array(cache.built.dropFirst(before))
        }
        XCTAssertEqual(builds("at first"), ["u1", "a1", "u2", "a2"])
        XCTAssertEqual(builds("again"), [])
        thumbnails["v"] = Data([1])
        XCTAssertEqual(builds("the thumbnail came"), ["a1"])
        XCTAssertEqual(builds("still there"), [])
        thumbnails = [:]
        XCTAssertEqual(builds("let go"), ["a1"])
    }

    func testAnUpdateDecodedBeforeSaysWhatItSays() throws {
        var update: ReplyUpdate = try decode(#"""
            {"type":"tool","subtype":"call","id":"u1","afterPart":0,"tool":{"uuid":"t1","call":{"name":"search"}}}
            """#)
        let copy = update
        XCTAssertEqual(update.tool?.uuid, "t1")
        XCTAssertEqual(copy.tool?.uuid, "t1")
        XCTAssertNil(update.plan)
        // Comparing says nothing of what was decoded.
        XCTAssertEqual(update, ReplyUpdate(type: "tool", subtype: "call", id: "u1", afterPart: 0, payload: update.payload))
        update.payload = .object(["uuid": .string("t2")])
        XCTAssertEqual(update.tool?.uuid, "t2")
        XCTAssertEqual(copy.tool?.uuid, "t1")
    }
}
#endif
