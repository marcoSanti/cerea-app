import XCTest
@testable import CereaCore

final class ArgumentLinesTests: XCTestCase {
    func testLineBreaksInsideStringsAreShownAsLines() {
        let json = "{\n  \"patch\": \"a\\n\\tb \\\"c\\\"\\n\",\n  \"n\": 1\n}"
        XCTAssertEqual(PlainText.arguments(json), "{\n  \"patch\": \"a\n      \tb \\\"c\\\"\n      \",\n  \"n\": 1\n}")
    }

    func testABackslashThatWasWrittenStays() {
        // The two characters \ and n, as a command may hold them.
        let json = "{\"command\": \"printf 'a\\\\n'\"}"
        XCTAssertEqual(PlainText.arguments(json), json)
    }

    func testWhatIsNotJSONIsLeftAsItIs() {
        for text in ["printf 'a\\n'", "{ echo \"a\\n\"; }", "[ -f \"a\\nb\" ] && ls", ""] {
            XCTAssertEqual(PlainText.arguments(text), text)
        }
    }
}
