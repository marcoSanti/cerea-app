import XCTest
@testable import CereaCore

final class GrowingMarkdownTests: XCTestCase {
    private let texts = [
        "# Title\n\nSome words\nand more.\n\n- a\n- b\n\n- c\n> said\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\ndone",
        "```swift\nlet a = 1\n\nlet b = 2\n```\n\nafter\n\n```\nopen\n\nstill",
        "so\n\n$$\nx^2\n$$\n\nthen $$y$$ here\n\n\\[\nz\n\\]\n\nend",
        "a $$\n\nnot closed\n\nmore\n\n$$\n\nlast",
        "$$ x\n```\n\n$$\n\ninside\n```\n\nout",
        "$$\na\n\nb\n$$\n\nc\n\n$$\nd\n$$ and\n\n$$\ne\n\n```\nf\n$$\n\ng",
        "Café — è\r\n\r\nnaïve 👩‍👩‍👧\n\n\u{301}x",
    ]

    func testItReadsWhatTheWholeReadingReads() {
        for text in texts {
            var growing = GrowingMarkdown()
            var so = ""
            for scalar in text.unicodeScalars {
                so.unicodeScalars.append(scalar)
                let read = growing.read(so)
                XCTAssertEqual(read.blocks, MarkdownBlock.parse(so), so)
                XCTAssertEqual(read.openCode, MarkdownBlock.endsInCode(so), so)
            }
        }
    }

    func testOnlyWhatFollowsTheLastEmptyLineIsReadAgain() {
        var growing = GrowingMarkdown()
        _ = growing.read("one\n\ntwo\n\nthr")
        XCTAssertEqual(growing.settled, "one\n\ntwo\n\n")
        _ = growing.read("one\n\ntwo\n\nthree\n\n```\ncode\n\nmore")
        XCTAssertEqual(growing.settled, "one\n\ntwo\n\nthree\n\n", "not inside a code block")
        // Another text is read from the start.
        XCTAssertFalse(growing.continues(in: "other"))
        XCTAssertEqual(growing.read("other").blocks, [.paragraph("other")])
        XCTAssertEqual(growing.settled, "")
    }
}
