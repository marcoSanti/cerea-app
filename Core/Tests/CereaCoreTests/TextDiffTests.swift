import XCTest
@testable import CereaCore

final class TextDiffTests: XCTestCase {
    private typealias P = TextDiff.Piece

    func testCodeIsComparedByLine() {
        let diff = TextDiff.lines("a\nb\nc\n", "a\nB\nc\nd\n")
        XCTAssertEqual(diff.pieces, [P(.same, "a"), P(.removed, "b"), P(.added, "B"), P(.same, "c"), P(.added, "d")])
        XCTAssertEqual(diff.added, 2)
        XCTAssertEqual(diff.removed, 1)
    }

    func testWindowsLineEndsAreLines() {
        let diff = TextDiff.lines("a\r\nb\r\nc\r\n", "a\r\nB\r\nc\r\n")
        XCTAssertEqual(diff.pieces, [P(.same, "a"), P(.removed, "b"), P(.added, "B"), P(.same, "c")])
    }

    func testADocumentIsComparedByWordInTheChangedLines() {
        let old = "# Plan\n\nWe ship on Friday, early.\nBye\n", new = "# Plan\n\nWe ship on Monday, early.\nBye\n"
        let diff = TextDiff.words(old, new)
        XCTAssertEqual(diff.added, 1)
        XCTAssertEqual(diff.removed, 1)
        XCTAssertEqual(diff.pieces.filter { $0.kind == .added }.map(\.text), ["Monday"])
        XCTAssertEqual(diff.pieces.filter { $0.kind != .added }.map(\.text).joined(), old)
        XCTAssertEqual(diff.pieces.filter { $0.kind != .removed }.map(\.text).joined(), new)
    }

    func testBothTextsAreAlwaysWholeAgain() {
        for (old, new) in [("", "a b"), ("a b\n", ""), ("x\ny\nz", "z\ny\nx"), ("è\r\nù", "è\r\nù!")] {
            let diff = TextDiff.words(old, new)
            XCTAssertEqual(diff.pieces.filter { $0.kind != .added }.map(\.text).joined(), old)
            XCTAssertEqual(diff.pieces.filter { $0.kind != .removed }.map(\.text).joined(), new)
        }
    }

    func testALongRewriteStaysBounded() {
        let old = (0..<20_000).map { "old \($0)" }.joined(separator: "\n")
        let new = (0..<20_000).map { "new \($0)" }.joined(separator: "\n")
        let started = Date()
        let diff = TextDiff.lines(old, new)
        XCTAssertEqual(diff.added, 20_000)
        XCTAssertEqual(diff.removed, 20_000)
        _ = TextDiff.words(old, new)
        XCTAssertLessThan(-started.timeIntervalSinceNow, 10)
    }
}
