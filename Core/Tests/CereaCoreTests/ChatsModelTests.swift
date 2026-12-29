#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

final class SnippetTests: XCTestCase {
    private func snippet(_ text: String, _ spans: [(Int, Int)]) throws -> ConversationSummary.Snippet {
        let body = spans.map { "{\"start\":\($0.0),\"end\":\($0.1)}" }.joined(separator: ",")
        let json = "{\"text\":\"\(text)\",\"spans\":[\(body)],\"from\":\"user\",\"messageId\":\"m\"}"
        return try JSONDecoder().decode(ConversationSummary.Snippet.self, from: Data(json.utf8))
    }

    func testSpansCountUTF16AndBadOnesAreLeftUnmarked() throws {
        // The emoji is two units.
        let parts = SnippetPart.parts(try snippet("🍎 apple pie", [(3, 8), (2, 1), (40, 50)]))
        XCTAssertEqual(parts.map(\.text), ["🍎 ", "apple", " pie"])
        XCTAssertEqual(parts.map(\.found), [false, true, false])
    }
}

/// The "All Chats" page against a server that knows searches and archives.
final class ChatsModelTests: EngineTestCase {
    private let asked = Asked()

    private func serve() {
        fake.set { [chats, asked] server in
            server.routes = { r in
                if r.method == "GET", r.route == "/conversations" {
                    asked.add(r.query)
                    let archived = r.query["archived"] == "true"
                    if r.query["q"] != nil {
                        let snippet = r.query["content"] == "true"
                            ? #","snippet":{"text":"about apples","spans":[{"start":6,"end":11}],"from":"user","messageId":"a-u0"}"# : ""
                        return .json(#"{"items":[{"id":"a","title":"Apples"\#(snippet)}]}"#)
                    }
                    if archived { return .json(#"{"items":[{"id":"z","title":"Old","archivedAt":"2026-01-01T00:00:00.000Z"}]}"#) }
                    if r.query["cursor"] == "2" { return .json(#"{"items":[{"id":"b","title":"Bananas"}]}"#) }
                    return .json(#"{"items":[{"id":"a","title":"Apples"}],"nextCursor":"2"}"#)
                }
                return chats.handle(r)
            }
        }
    }

    private func model() async -> ChatsModel {
        serve()
        await signIn()
        let model = ChatsModel(engine.pages!, sleep: { _ in try await Task.sleep(nanoseconds: 60_000_000_000) })
        await model.open()
        return model
    }

    func testListsAndReadsMore() async throws {
        let model = await model()
        XCTAssertEqual(model.rows.map(\.id), ["a"])
        XCTAssertTrue(model.hasMore)
        await model.more()
        XCTAssertEqual(model.rows.map(\.id), ["a", "b"])
        XCTAssertFalse(model.hasMore)
        // A refresh reads as far as was read.
        await model.reload()
        XCTAssertEqual(model.rows.map(\.id), ["a", "b"])
    }

    func testReturnSearchesTheMessagesAndOneLetterDoesNot() async throws {
        let model = await model()
        model.input = "apple"
        await model.submit()
        XCTAssertEqual(model.query, "apple")
        XCTAssertEqual(asked.last?["content"], "true")
        XCTAssertEqual(model.rows.first?.snippet?.messageId, "a-u0")
        model.input = "a"
        await model.submit()
        XCTAssertEqual(asked.last?["content"], "false")
        XCTAssertNil(model.rows.first?.snippet)
    }

    func testTheArchivedTabAsksForThemAndForgetsTheSearch() async throws {
        let model = await model()
        model.input = "apple"
        await model.submit()
        model.picked.select(["a"])
        await model.show(.archived)
        XCTAssertEqual(model.rows.map(\.id), ["z"])
        XCTAssertEqual(model.input, "")
        XCTAssertEqual(asked.last?["archived"], "true")
        XCTAssertTrue(model.picked.isEmpty)
    }

    func testARevealedMessageIsShownOnItsBranch() async throws {
        _ = await model()
        chats.put(.init(id: "other", parent: "a-u0", role: "assistant", text: "Another answer", status: "done", unlisted: true), in: "a")
        engine.open("a")
        await until { Self.texts($0).contains("Apples answer") || Self.texts($0).contains("Another answer") }
        let shown = await engine.reveal("a-a0", in: "a")
        XCTAssertTrue(shown)
        await until { Self.texts($0) == ["about apples", "Apples answer"] }
        let missing = await engine.reveal("nope", in: "a")
        XCTAssertFalse(missing)
    }
}

final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var queries: [[String: String]] = []
    func add(_ query: [String: String]) { lock.lock(); defer { lock.unlock() }; queries.append(query) }
    var last: [String: String]? { lock.lock(); defer { lock.unlock() }; return queries.last }
}
#endif
