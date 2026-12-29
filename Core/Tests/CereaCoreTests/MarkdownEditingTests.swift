import XCTest
@testable import CereaCore

final class MarkdownEditingTests: XCTestCase {
    /// `[` and `]` mark the selection, `|` the cursor.
    private func run(_ command: MarkdownEditing.Command, _ marked: String) -> String {
        var text = marked, from = 0, length = 0
        if let cursor = text.range(of: "‸") {
            from = text[..<cursor.lowerBound].utf16.count
            text.removeSubrange(cursor)
        } else if let open = text.range(of: "«") {
            from = text[..<open.lowerBound].utf16.count
            text.removeSubrange(open)
            let close = text.range(of: "»")!
            length = text[..<close.lowerBound].utf16.count - from
            text.removeSubrange(close)
        }
        let change = MarkdownEditing.change(command, in: text, location: from, length: length)
        let out = NSMutableString(string: change.applied(to: text))
        if change.selectionLength == 0 {
            out.insert("‸", at: change.selectionLocation)
        } else {
            out.insert("»", at: change.selectionLocation + change.selectionLength)
            out.insert("«", at: change.selectionLocation)
        }
        return out as String
    }

    func testMarksGoOnAndOff() {
        XCTAssertEqual(run(.bold, "a «word » here"), "a **«word»**  here")
        XCTAssertEqual(run(.bold, "a **«word»** here"), "a «word» here")
        XCTAssertEqual(run(.bold, "a «**word**» here"), "a «word» here")
        XCTAssertEqual(run(.italic, "a **«word»** here"), "a ***«word»*** here")
        XCTAssertEqual(run(.italic, "a ***«word»*** here"), "a **«word»** here")
        XCTAssertEqual(run(.bold, "x ‸"), "x **‸**")
        XCTAssertEqual(run(.code, "«let x»"), "`«let x»`")
        XCTAssertEqual(run(.strikethrough, "è «città»!"), "è ~~«città»~~!")
    }

    func testLineMarksReplaceEachOtherAndToggle() {
        XCTAssertEqual(run(.heading(2), "# Ti‸tle"), "## Ti‸tle")
        XCTAssertEqual(run(.heading(2), "## Ti‸tle"), "Ti‸tle")
        XCTAssertEqual(run(.heading(0), "### T‸"), "T‸")
        XCTAssertEqual(run(.bulletList, "«one\n\n  two\nthree»"), "«- one\n\n  - two\n- three»")
        XCTAssertEqual(run(.numberedList, "«- one\n- two»"), "«1. one\n2. two»")
        XCTAssertEqual(run(.taskList, "«- [x] done\n- [ ] not»"), "«done\nnot»")
        XCTAssertEqual(run(.quote, "«- a\n- b»"), "«> - a\n> - b»")
        XCTAssertEqual(run(.bulletList, "‸"), "- ‸")
        XCTAssertEqual(run(.bulletList, "a‸\r\nb\r\n"), "- a‸\r\nb\r\n")
    }

    func testBlocksStandAlone() {
        XCTAssertEqual(run(.divider, "one‸ line\ntwo"), "one line\n\n---‸\n\ntwo")
        XCTAssertEqual(run(.table, "‸"), "| «Column 1» | Column 2 |\n| --- | --- |\n|  |  |")
        XCTAssertEqual(run(.codeBlock, "a\n\n«x = 1»\n\nb"), "a\n\n```\n«x = 1»\n```\n\nb")
        XCTAssertEqual(run(.codeBlock, "a\n\n‸"), "a\n\n```\n‸\n```")
        XCTAssertEqual(run(.mathBlock, "text‸"), "text\n\n$$\n‸\n$$")
        XCTAssertEqual(run(.picture(alt: "a [b]\nc", reference: "cerea-file:ab"), "‸"), "![a bc](cerea-file:ab)‸")
        XCTAssertEqual(run(.link, "see «this»"), "see [this](«https://»)")
        XCTAssertEqual(run(.link, "«https://e.org/a»"), "[‸](https://e.org/a)")
    }

    func testTheSlashMenuAndWhatItLeaves() {
        XCTAssertEqual(MarkdownEditing.slashQuery(in: "a\n  /hea", location: 8)?.query, "hea")
        XCTAssertNil(MarkdownEditing.slashQuery(in: "a /hea", location: 6))
        XCTAssertNil(MarkdownEditing.slashQuery(in: "```\n/x", location: 6))
        XCTAssertNil(MarkdownEditing.slashQuery(in: "/usr/bin", location: 8))
        for (command, expected) in [(MarkdownEditing.Command.heading(1), "Before\n\n# \n\nAfter"),
                                    (.divider, "Before\n\n---\n\nAfter"),
                                    (.bulletList, "Before\n\n- \n\nAfter")] {
            let text = "Before\n\n/h\n\nAfter"
            let change = MarkdownEditing.slash(command, in: text, start: 8, location: 10)
            XCTAssertEqual(change.applied(to: text), expected)
        }
    }

    /// Text as awkward as it comes: nothing outside what a command touches changes.
    func testWhatIsNotTouchedStays() {
        let awkward = "Title\n=====\r\n\r\n* one  \n+ two\t\n\n<div a='1'>\n\n| a|b |\n|:--|--:|\n| 1 | \\| |\n\n```\n**x**\n```\nTrailing  \n\n\n"
        for command: MarkdownEditing.Command in [.bold, .italic, .heading(1), .quote, .bulletList, .codeBlock, .table, .link] {
            let at = (awkward as NSString).range(of: "two").location
            let change = MarkdownEditing.change(command, in: awkward, location: at, length: 3)
            let out = change.applied(to: awkward) as NSString, old = awkward as NSString
            XCTAssertEqual(out.substring(to: change.location), old.substring(to: change.location), "\(command)")
            XCTAssertEqual(out.substring(from: change.location + (change.replacement as NSString).length),
                           old.substring(from: change.location + change.length), "\(command)")
        }
    }

    func testATableIsRewrittenOnlyWhereItChanged() throws {
        let text = "Intro\n\n|Name   |  N|\n|:------|--:|\n|  Jam  | 2 |\n|a \\| b|3|\n\nEnd\n"
        let at = (text as NSString).range(of: "Jam").location
        var table = try XCTUnwrap(MarkdownTable.at(at, in: text))
        XCTAssertEqual(table.cells, [["Name", "N"], ["Jam", "2"], ["a | b", "3"]])
        XCTAssertNil(table.rewritten(table.cells))
        var cells = table.cells
        cells[1][1] = "20"
        let new = try XCTUnwrap(table.rewritten(cells))
        XCTAssertEqual(new, "|Name   |  N|\n|:------|--:|\n| Jam | 20 |\n|a \\| b|3|")
        let whole = (text as NSString).replacingCharacters(in: NSRange(location: table.location, length: table.length), with: new)
        XCTAssertTrue(whole.hasPrefix("Intro\n\n|Name") && whole.hasSuffix("|a \\| b|3|\n\nEnd\n"))
        // A column taken out keeps the other's alignment.
        cells = table.cells.map { [$0[1]] }
        XCTAssertEqual(table.rewritten(cells, from: [1]), "| N |\n| --: |\n| 2 |\n| 3 |")
    }

    func testNoSlashMenuInCodeWithWindowsLineEnds() {
        let fenced = "```\r\n/a"
        XCTAssertNil(MarkdownEditing.slashQuery(in: fenced, location: (fenced as NSString).length))
        let closed = "```\r\nx\r\n```\r\n/a"
        XCTAssertEqual(MarkdownEditing.slashQuery(in: closed, location: (closed as NSString).length)?.query, "a")
    }

    @MainActor func testCellsBeyondTheHeaderStayInTheGrid() throws {
        let text = "| a |\n|---|\n| 1 | extra |"
        let grid = TableEditing(try XCTUnwrap(MarkdownTable.at(0, in: text)))
        XCTAssertEqual(grid.cells, [["a", ""], ["1", "extra"]])
        XCTAssertFalse(grid.changed)
        XCTAssertEqual(grid.outcome(in: text), .unchanged)
        XCTAssertEqual(grid.markdown, text)
        grid.rows[1].cells[grid.columns[0].id] = "2"
        guard case .change(let change) = grid.outcome(in: text) else { return XCTFail() }
        XCTAssertEqual(change.applied(to: text), "| a |  |\n| --- | --- |\n| 2 | extra |")
        XCTAssertEqual(grid.outcome(in: "another text"), .gone)
        XCTAssertTrue(grid.markdown.contains("extra"))
    }

    func testWindowsLineEndsAndWhatIsNoTable() throws {
        let text = "| a |\r\n|---|\r\n| 1 |\r\n\r\nx"
        let table = try XCTUnwrap(MarkdownTable.at(2, in: text))
        XCTAssertEqual(table.cells, [["a"], ["1"]])
        let new = try XCTUnwrap(table.rewritten([["a"], ["2"]]))
        XCTAssertEqual((text as NSString).replacingCharacters(in: NSRange(location: table.location, length: table.length), with: new),
                       "| a |\r\n|---|\r\n| 2 |\r\n\r\nx")
        XCTAssertNil(MarkdownTable.at(0, in: "a | b\nnot a table"))
        XCTAssertNil(MarkdownTable.at(5, in: "```\n| a |\n|---|\n```"))
    }
}

final class DocumentPartsTests: XCTestCase {
    func testPicturesAndDiagramsAreSetApartButNotInsideCode() {
        let hash = String(repeating: "a", count: 64)
        let text = "# T\n\n![a [chart]](cerea-file:\(hash))\n\n```mermaid\ngraph TD\n```\n\n```\n![x](cerea-file:\(hash))\n```mermaid\n```\n![no](https://e.org/x.png)\nEnd"
        XCTAssertEqual(DocumentPart.split(text), [
            .text("# T\n"), .picture(alt: "a [chart]", sha256: hash), .diagram("graph TD"),
            .text("\n```\n![x](cerea-file:\(hash))\n```mermaid\n```\n![no](https://e.org/x.png)\nEnd"),
        ])
        XCTAssertEqual(DocumentPart.split("```mermaid\ngraph TD"), [.text("```mermaid\ngraph TD")])
        XCTAssertNil(RasterPicture.type(of: Data("<svg/>".utf8)))
    }
}
