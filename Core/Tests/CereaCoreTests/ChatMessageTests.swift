import XCTest
@testable import CereaCore

final class ChatMessageTests: XCTestCase {
    func testRichTextEscapesAndLinksOnlyTheWeb() {
        let html = RichText.html("# A <b>\n\n- one **bold**\n- two\n  - deeper\n\n[ok](https://example.org/a?x=1&y=2) [no](javascript:alert)\n\n`<i>`")
        XCTAssertTrue(html.contains("<h1>A &lt;b&gt;</h1>"), html)
        XCTAssertTrue(html.contains("<li>one <strong>bold</strong>"), html)
        XCTAssertTrue(html.contains("<a href=\"https://example.org/a?x=1&amp;y=2\">ok</a>"), html)
        XCTAssertFalse(html.contains("href=\"javascript"), html)
        XCTAssertTrue(html.contains("<code>&lt;i&gt;</code>"), html)
        XCTAssertEqual(html.components(separatedBy: "<ul>").count, html.components(separatedBy: "</ul>").count, html)
    }

    func testALongTextWithManyLinksIsCopiedQuickly() {
        let text = String(repeating: "see [a page](https://example.com/x) and more words here. ", count: 8000)
        let start = Date()
        let html = RichText.html(text)
        // Under a second here; searching the rest again after each link took about ten.
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        XCTAssertEqual(html.components(separatedBy: "<a href=").count, 8001)
    }

    func testRichTextTable() {
        let html = RichText.html("| a | b |\n|---|---|\n| <x> | 2 |")
        XCTAssertTrue(html.contains("<th>a</th>"), html)
        XCTAssertTrue(html.contains("<td>&lt;x&gt;</td>"), html)
    }

    func testRedactionGroupsByRule() throws {
        let json = #"{"applied":true,"blocked":false,"entities":[{"type":"PERSON","count":2,"mode":"restore","sources":["user"],"rule":{"owner":"admin","name":"Cloud"}},{"type":"EMAIL_ADDRESS","count":1,"mode":"off","sources":["mcp_tool"]},{"type":"PERSON","count":1,"rule":{"owner":"admin","name":"Cloud"}}]}"#
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        let found = try XCTUnwrap(Redaction(value))
        XCTAssertTrue(found.applied)
        XCTAssertEqual(found.entities[0].mode, .restored)
        XCTAssertNil(found.entities[1].mode)
        XCTAssertEqual(found.entities[1].sources, [.tool])
        XCTAssertEqual(found.groups.count, 2)
        XCTAssertEqual(found.groups[0].kinds.first?.count, 3, "\(found.entities)")
        XCTAssertNil(Redaction(nil))
    }

    func testRefusals() {
        XCTAssertEqual(Refusals.provider("402 Insufficient balance"), .credit)
        XCTAssertEqual(Refusals.provider("401 Incorrect API key provided"), .key)
        XCTAssertNil(Refusals.provider("429 Rate limit reached"))
        XCTAssertNil(Refusals.provider("403 Quota exceeded. user limit of 5"))
        XCTAssertNil(Refusals.provider("500 insufficient balance"))
        XCTAssertEqual(Refusals.effort(#"400 unsupported X reasoning_effort "medium"; expected xhigh, high, low, or off"#),
                       ["off", "low", "high", "xhigh"])
        XCTAssertEqual(Refusals.effort("reasoning_effort is not supported"), [])
        XCTAssertNil(Refusals.effort("500 upstream error"))
    }
}

final class DictationTextTests: XCTestCase {
    func testWordsGoInAtTheCaretWithSpaces() {
        XCTAssertEqual(DictationText.insert("two", into: "one three", at: 3).text, "one two three")
        XCTAssertEqual(DictationText.insert("two", into: "", at: 9).text, "two")
        XCTAssertEqual(DictationText.insert("yes", into: "no.", at: 2).text, "no yes.")
        let inside = DictationText.insert("x", into: "a😀b", at: 2)
        XCTAssertEqual(inside.text, "a x 😀b")
    }
}
