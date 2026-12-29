import XCTest
@testable import CereaCore

/// The keys and texts are what the web's `diffHunks.ts` gives for the same pairs.
final class DiffHunksTests: XCTestCase {
    private let a = "one\ntwo\nthree\nfour\nfive\nsix\nseven\neight\nnine\nten\neleven\ntwelve\n"
    private let b = "one\nTWO\nthree\nfour\nfive\nsix\nseven\neight\nnine\nten\neleven and è 😀\ntwelve\nthirteen\n"

    func testHunksAreTheWebs() {
        let hunks = DiffHunks.hunks(old: a, new: b)
        XCTAssertEqual(hunks.map(\.key), ["a0cvkz", "1a113pw", "olsska"])
        XCTAssertEqual(hunks.map(\.added), [1, 1, 1])
        XCTAssertEqual(hunks.map(\.removed), [1, 1, 0])
        XCTAssertEqual(hunks.map(\.lines.count), [6, 6, 1])
        XCTAssertEqual(DiffHunks.pairKey(old: a, new: b), "qzb34x")
        XCTAssertEqual(DiffHunks.pairKey(old: "", new: ""), "1efc4f")
    }

    func testNoLineIsShownTwiceAndNoneOfAnotherChange() {
        let old = "a\nb\nc\nd\ne\n", new = "a\nB\nc\nd\nE\n"
        let shown = DiffHunks.hunks(old: old, new: new).map { $0.lines.map(\.text) }
        XCTAssertEqual(shown, [["a", "b", "B", "c", "d"], ["e", "E"]])
    }

    func testRevertingPutsOnlyThoseBack() {
        XCTAssertEqual(DiffHunks.applying(reverted: [0], old: a, new: b),
                       "one\ntwo\nthree\nfour\nfive\nsix\nseven\neight\nnine\nten\neleven and è 😀\ntwelve\nthirteen\n")
        XCTAssertEqual(DiffHunks.applying(reverted: [1], old: a, new: b),
                       "one\nTWO\nthree\nfour\nfive\nsix\nseven\neight\nnine\nten\neleven\ntwelve\nthirteen\n")
        XCTAssertEqual(DiffHunks.applying(reverted: [0, 1, 2], old: a, new: b), a)
        XCTAssertEqual(DiffHunks.applying(reverted: [], old: a, new: b), b)
    }

    func testCarriageReturnsStayWithTheirLine() {
        let old = "x\r\ny\r\n", new = "x\r\nz\r\n"
        XCTAssertEqual(DiffHunks.hunks(old: old, new: new).map(\.key), ["1er2txa"])
        XCTAssertEqual(DiffHunks.applying(reverted: [0], old: old, new: new), old)
    }

    func testQuoteFencesAroundBackticks() {
        XCTAssertEqual(DiffHunks.quote(path: "a.md", from: 2, to: 3, text: "```\nx\n"),
                       "`a.md:2-3`\n````\n```\nx\n````\n\n")
        XCTAssertEqual(DiffHunks.quote(path: "a", from: 4, to: 4, text: "y", note: "removed"),
                       "`a:4` (removed)\n```\ny\n```\n\n")
    }
}
