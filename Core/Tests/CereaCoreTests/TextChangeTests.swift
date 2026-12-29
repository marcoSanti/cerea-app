import XCTest
@testable import CereaCore

final class TextChangeTests: XCTestCase {
    private func caret(_ at: Int) -> NSRange { NSRange(location: at, length: 0) }

    func testOnlyTheChangedPartIsReplaced() {
        let change = TextChange(from: "my words", to: "back\n\nmy words")
        XCTAssertEqual(change.range, NSRange(location: 0, length: 0))
        XCTAssertEqual(change.replacement, "back\n\n")
        XCTAssertEqual(change.applied(to: "my words"), "back\n\nmy words")
        let middle = TextChange(from: "one two", to: "one and two")
        XCTAssertEqual(middle.location, 4)
        XCTAssertEqual(middle.length, 0)
        XCTAssertEqual(middle.replacement, "and ")
    }

    func testACharacterIsNotCutInHalf() {
        // The two share their first half.
        let change = TextChange(from: "a😀", to: "a😁")
        XCTAssertEqual(change.location, 1)
        XCTAssertEqual(change.length, 2)
        XCTAssertEqual(change.replacement, "😁")
    }

    func testTheSelectionStaysWithItsText() {
        let before = TextChange(from: "abc", to: "X\n\nabc")
        XCTAssertEqual(before.moved(caret(1), in: "abc"), caret(4))
        XCTAssertEqual(before.moved(caret(0), in: "abc"), caret(3))
        XCTAssertEqual(before.moved(NSRange(location: 1, length: 2), in: "abc"), NSRange(location: 4, length: 2))
        let after = TextChange(from: "abc", to: "abc\n\nX")
        XCTAssertEqual(after.moved(caret(3), in: "abc"), caret(3), "what is typed next goes on where it was")
        XCTAssertEqual(after.moved(caret(1), in: "abc"), caret(1))
        XCTAssertEqual(TextChange(from: "", to: "offered").moved(caret(0), in: ""), caret(7))
    }

    func testTypingAndWordsPutBackAreBothKept() {
        XCTAssertEqual(TextChange.merged(base: "abc", typed: "abcd", other: "back\n\nabc"), "back\n\nabcd")
        XCTAssertEqual(TextChange.merged(base: "abc", typed: "Zabc", other: "abc\n\nback"), "Zabc\n\nback")
        XCTAssertEqual(TextChange.merged(base: "", typed: "か", other: "back"), "back\n\nか")
        XCTAssertEqual(TextChange.merged(base: "abc", typed: "abcd", other: "abc\n\nback"), "abcd\n\nback")
        XCTAssertEqual(TextChange.merged(base: "a", typed: "a", other: "b"), "b")
        XCTAssertEqual(TextChange.merged(base: "a", typed: "ab", other: "a"), "ab")
    }
}

final class DraftsLeftTests: XCTestCase {
    func testWhatTheServerMayHoldStaysKeptAtLaunch() throws {
        var drafts = Drafts()
        drafts.claim("u")
        drafts.kept = [UnsentText(chatID: "a", text: "only here"), UnsentText(chatID: "a", text: "maybe there", messageID: "m")]
        var saved = try JSONDecoder().decode(Drafts.self, from: JSONEncoder().encode(drafts))
        saved.recover()
        XCTAssertEqual(saved["a"], "only here")
        XCTAssertEqual(saved.saved(for: "u").map(\.text), ["maybe there"])
        XCTAssertEqual(saved.saved(for: "v"), [])
        saved.recover()
        XCTAssertEqual(saved["a"], "only here", "not twice")
    }

    func testADeletedChatsDraftGoesToTheNewChat() {
        var drafts = Drafts()
        drafts[nil] = "new"
        drafts["a"] = "typed"
        drafts.abandon("a")
        XCTAssertEqual(drafts[nil], "new\n\ntyped")
        XCTAssertEqual(drafts["a"], "")
    }
}
