import XCTest
@testable import CereaCore

final class ReplyPacerTests: XCTestCase {
    func testWhatIsThereAlreadyIsShownAtOnce() {
        var pacer = ReplyPacer(shown: "Hello there. ")
        XCTAssertTrue(pacer.done)
        XCTAssertEqual(pacer.step("Hello there. ", at: 5), "Hello there. ")
    }

    func testAJumpOfTextIsWrittenWordByWordAndSoonWhole() {
        var pacer = ReplyPacer(shown: "")
        let text = String(repeating: "word ", count: 40)
        pacer.take(text, at: 0)
        var seen: [String] = []
        for tick in 0...16 {
            seen.append(pacer.step(text, at: Double(tick) / 30))
        }
        XCTAssertTrue(seen[0].count < text.count / 2, seen[0])
        XCTAssertTrue(seen.allSatisfy { $0.isEmpty || $0.hasSuffix(" ") }, "whole words")
        XCTAssertEqual(seen, seen.sorted { $0.count < $1.count }, "only grows")
        // Nothing is held longer than 0.4 s.
        XCTAssertEqual(pacer.step(text, at: 0.41), text)
        XCTAssertTrue(pacer.done)
    }

    func testASlowReplyIsNotHeldBack() {
        var pacer = ReplyPacer(shown: "")
        pacer.take("One ", at: 0)
        XCTAssertEqual(pacer.step("One ", at: 0), "One ")
        pacer.take("One two ", at: 1)
        XCTAssertEqual(pacer.step("One two ", at: 1), "One two ")
    }

    func testTextWithoutSpacesKeepsItsCharacters() {
        var pacer = ReplyPacer(shown: "")
        let text = String(repeating: "漢", count: 100)
        pacer.take(text, at: 0)
        let first = pacer.step(text, at: 0)
        XCTAssertFalse(first.isEmpty)
        XCTAssertTrue(first.allSatisfy { $0 == "漢" }, first)
        XCTAssertEqual(pacer.step(text, at: 0.5), text)
    }

    func testAShorterTextIsShownAsItIs() {
        var pacer = ReplyPacer(shown: "a long first version")
        pacer.take("short", at: 0)
        XCTAssertEqual(pacer.step("short", at: 0), "short")
        XCTAssertTrue(pacer.done)
    }
}
