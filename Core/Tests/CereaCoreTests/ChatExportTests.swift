import XCTest
@testable import CereaCore

final class ChatExportTests: XCTestCase {
    private func message(_ json: String) throws -> Message {
        try JSONDecoder().decode(Message.self, from: Data(json.utf8))
    }

    private func export(tools: Bool) throws -> ChatExport {
        let asked = try message(#"{"id":"u","role":"user","parts":[{"id":"p","type":"text","text":"Hi","complete":true}],"files":[{"name":"a.txt","mime":"text/plain"}]}"#)
        let answer = try message(#"""
        {"id":"a","parentId":"u","role":"assistant","parts":[{"id":"r","type":"reasoning","text":"hmm","complete":true},
        {"id":"t","type":"text","text":"Done.","complete":true}],
        "updates":[{"type":"tool","subtype":"call","id":"1","afterPart":1,"tool":{"uuid":"c1","call":{"name":"web_search","parameters":{"query":"x```y"}}}},
        {"type":"tool","subtype":"result","id":"2","afterPart":1,"tool":{"uuid":"c1","result":{"status":"success","outputs":[{"text":"found ```` it"}]}}}]}
        """#)
        return ChatExport(id: "conv-123456789", title: "Über: a/b\ntest", model: "M", messages: [asked, answer], includeToolCalls: tools)
    }

    func testFileNames() throws {
        XCTAssertEqual(try export(tools: true).fileName(.markdown), "uber-a-b-test-456789.md")
    }

    func testMarkdownHasTurnsAndFencesThatCannotBeClosed() throws {
        let text = try export(tools: true).markdown()
        XCTAssertTrue(text.hasPrefix("# Über: a/b test\n\n## User\n\nHi\n\n- Attachment: a.txt\n\n---\n\n## Assistant (M)"), text)
        XCTAssertTrue(text.contains("<summary>Thinking</summary>"), text)
        XCTAssertTrue(text.contains("Tool: `web_search` (done)"), text)
        XCTAssertTrue(text.contains("`````\nfound ```` it\n`````"), text)
        let short = try export(tools: false).markdown()
        XCTAssertTrue(short.contains("_Used 1 tool: `web_search`._"), short)
        XCTAssertFalse(short.contains("found"), short)
    }

    func testJSON() throws {
        let value = try JSONDecoder().decode(JSONValue.self, from: try export(tools: true).data(.json))
        XCTAssertEqual(value["format"]?.string, "cerea-conversation-export")
        XCTAssertEqual(value["messages"]?.array?.count, 2)
        XCTAssertEqual(value["messages"]?.array?[1]["toolCalls"]?.array?.first?["name"]?.string, "web_search")
    }
}
