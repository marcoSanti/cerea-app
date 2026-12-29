import Foundation
import XCTest
@testable import CereaCore

final class TerminalScreenTests: XCTestCase {
    private func screen(_ columns: Int = 10, _ rows: Int = 4, _ text: String = "") -> TerminalScreen {
        var screen = TerminalScreen(columns: columns, rows: rows)
        screen.feed(Array(text.utf8))
        return screen
    }

    private func shown(_ screen: TerminalScreen) -> [String] {
        screen.lines.map { line in
            var text = line.cells.map(\.text).joined()
            while text.hasSuffix(" ") { text.removeLast() }
            return text
        }
    }

    func testTextWrapsAndScrollsIntoTheHistory() {
        let s = screen(4, 2, "abcdefg\r\nhi")
        XCTAssertEqual(shown(s), ["efg", "hi"])
        XCTAssertEqual(s.historyCount, 1)
        XCTAssertEqual(s.text(from: (0, 0), to: (2, 3)), "abcdefg\nhi")
    }

    func testTheLastColumnDoesNotWrapUntilMoreComes() {
        let s = screen(4, 2, "abcd")
        XCTAssertEqual([s.row, s.column], [0, 3])
        XCTAssertEqual(s.historyCount, 0)
    }

    func testCursorMovementAndErasing() {
        var s = screen(10, 4, "one\r\ntwo\r\nthree")
        s.feed(Array("\u{1b}[1;2HX\u{1b}[2B\u{1b}[3D\u{1b}[K\u{1b}[2;1H\u{1b}[2P".utf8))
        XCTAssertEqual(shown(s), ["oXe", "o", "", ""])
        s.feed(Array("\u{1b}[2J".utf8))
        XCTAssertEqual(shown(s), ["", "", "", ""])
    }

    func testInsertingAndDeletingLinesStaysInTheRegion() {
        let s = screen(5, 4, "a\r\nb\r\nc\r\nd\u{1b}[2;3r\u{1b}[2;1H\u{1b}[L")
        XCTAssertEqual(shown(s), ["a", "", "b", "d"])
        XCTAssertEqual(s.historyCount, 0)
    }

    func testColours() {
        let s = screen(10, 1, "\u{1b}[1;31ma\u{1b}[38;5;208;48;2;1;2;3mb\u{1b}[38:2::4:5:6mc\u{1b}[38:2:7:8:9md\u{1b}[0me")
        let cells = s.lines[0].cells
        XCTAssertEqual(cells[0].style.foreground, .indexed(1))
        XCTAssertTrue(cells[0].style.attributes.contains(.bold))
        XCTAssertEqual(cells[1].style.foreground, .indexed(208))
        XCTAssertEqual(cells[1].style.background, .rgb(1, 2, 3))
        XCTAssertEqual(cells[2].style.foreground, .rgb(4, 5, 6))
        XCTAssertEqual(cells[3].style.foreground, .rgb(7, 8, 9))
        XCTAssertEqual(cells[4].style, TerminalScreen.Style())
    }

    func testTheAlternateScreenLeavesTheFirstAsItWas() {
        var s = screen(10, 3, "shell$ ")
        s.feed(Array("\u{1b}[?1049h\u{1b}[Heditor\n\n\n\n".utf8))
        XCTAssertTrue(s.alternate)
        XCTAssertEqual(s.historyCount, 0)
        s.feed(Array("\u{1b}[?1049l".utf8))
        XCTAssertEqual(shown(s), ["shell$", "", ""])
        XCTAssertEqual(s.column, 7)
    }

    func testTheHistoryIsBounded() {
        var s = screen(4, 2)
        for i in 0..<(TerminalScreen.historyLimit + 1500) { s.feed(Array("\(i % 100)\r\n".utf8)) }
        XCTAssertEqual(s.historyCount, TerminalScreen.historyLimit)
    }

    func testWideAndCombiningCharacters() {
        let s = screen(5, 2, "a中e\u{301}中")
        XCTAssertEqual(s.lines[0].cells.map(\.width), [1, 2, 0, 1, 1])
        XCTAssertEqual(s.lines[0].cells[3].text, "e\u{301}")
        XCTAssertEqual(s.lines[1].cells[0].text, "中")
        var over = s
        over.feed(Array("\u{1b}[1;3Hx".utf8))
        XCTAssertEqual(shown(over)[0], "a xe\u{301}")
    }

    func testCharactersSplitBetweenMessages() {
        var s = screen()
        for byte in Array("é中\u{1b}[31mx".utf8) { s.feed([byte]) }
        XCTAssertEqual(shown(s)[0], "é中x")
        XCTAssertEqual(s.lines[0].cells[3].style.foreground, .indexed(1))
    }

    func testLineDrawing() {
        XCTAssertEqual(shown(screen(10, 1, "\u{1b}(0lqk\u{1b}(Bq"))[0], "┌─┐q")
    }

    func testOnlyCursorAndDeviceQuestionsAreAnswered() {
        var s = screen(10, 4, "ab")
        s.feed(Array("\u{1b}[6n\u{1b}[5n\u{1b}[c".utf8))
        XCTAssertEqual(String(decoding: s.takeReplies(), as: UTF8.self), "\u{1b}[1;3R\u{1b}[0n\u{1b}[?1;2c")
        // Titles, the clipboard, window reports, device strings and questions about settings.
        s.feed(Array(("\u{1b}]0;title\u{7}\u{1b}]52;c;aGk=\u{7}\u{1b}]52;c;?\u{1b}\\\u{1b}]11;?\u{7}\u{1b}[21t"
                      + "\u{1b}[14t\u{1b}P$qm\u{1b}\\\u{1b}[>c\u{1b}[?996n\u{5}\u{1b}_x\u{1b}\\").utf8))
        XCTAssertEqual(s.takeReplies(), [])
        XCTAssertEqual(shown(s)[0], "ab")
    }

    func testAFloodOfQuestionsGetsFewAnswers() {
        var s = screen()
        s.feed(Array(String(repeating: "\u{1b}[5n", count: 10_000).utf8))
        XCTAssertLessThan(s.takeReplies().count, 300)
    }

    func testAnEndlessStringKeepsNothingAndHugeNumbersAreHarmless() {
        var s = screen()
        s.feed(Array("\u{1b}]0;".utf8) + [UInt8](repeating: 65, count: 100_000))
        XCTAssertEqual(shown(s)[0], "")
        s.feed(Array("\u{7}\u{1b}[99999999999999999999;99999999H\u{1b}[99999999@\u{1b}[99999999b\u{1b}[99999999Lz".utf8))
        XCTAssertEqual(s.row, 3)
    }

    func testPasting() {
        var s = screen()
        XCTAssertEqual(s.paste("a\r\nb\nc\u{1b}[201~d\u{3}"), Array("a\rb\rc[201~d".utf8))
        s.feed(Array("\u{1b}[?2004h".utf8))
        XCTAssertEqual(s.paste("ls\u{1b}"), Array("\u{1b}[200~ls\u{1b}[201~".utf8))
    }

    func testResize() {
        var s = screen(10, 3, "one\r\ntwo\r\nthree")
        s.resize(columns: 4, rows: 2)
        XCTAssertEqual(shown(s), ["two", "thre"])
        XCTAssertEqual(s.historyCount, 1)
        XCTAssertEqual([s.row, s.column], [1, 3])
        s.resize(columns: 8, rows: 4)
        XCTAssertEqual(shown(s), ["one", "two", "thre", ""])
        XCTAssertEqual(s.historyCount, 0)
        s.resize(columns: 0, rows: 0)
        XCTAssertEqual([s.columns, s.rows], [2, 1])
        s.feed(Array("中中中".utf8))
    }

    func testRandomBytesDoNotBreakIt() {
        var generator = SystemRandomNumberGenerator()
        let pieces = ["\u{1b}[", "\u{1b}", "?", ";", "1", "9", "H", "J", "K", "L", "M", "P", "@", "X", "r", "h", "l",
                      "中", "a", "\n", "\r", "\t", "\u{8}", "S", "T", "b", "1049", "7", "\u{1b}7", "\u{1b}8", "\u{1b}M"]
        var s = screen(7, 3)
        for step in 0..<30_000 {
            s.feed(Array(pieces.randomElement(using: &generator)!.utf8))
            if step % 997 == 0 { s.resize(columns: Int.random(in: 1...12), rows: Int.random(in: 1...5)) }
        }
        XCTAssertEqual(s.lines.count, s.rows)
        XCTAssertTrue(s.lines.allSatisfy { $0.cells.count == s.columns })
    }

    func testTextFromPastTheLastLineIsEmpty() {
        var s = screen(10, 6, "a\r\nb\r\nc")
        s.resize(columns: 10, rows: 2)
        XCTAssertEqual(s.text(from: (s.lineCount + 3, 0), to: (s.lineCount + 5, 2)), "")
        XCTAssertEqual(s.text(from: (s.lineCount - 1, 0), to: (s.lineCount + 5, 2)), "c")
    }

    private func selection(_ screen: TerminalScreen, _ from: Int, _ to: Int) -> TerminalSelection {
        TerminalSelection(from: .init(line: from, column: 0), to: .init(line: to, column: 3), on: screen)
    }

    func testASelectionGoesWhenTheScreenShrinksItsHistoryIsClearedOrItIsReset() {
        var s = screen(10, 3, "1\r\n2\r\n3\r\n4\r\n5")
        for change in ["\u{1b}[3J", "\u{1b}c"] {
            var picked = selection(s, 3, 4)
            var after = s
            after.feed(Array(change.utf8))
            XCTAssertFalse(picked.follow(after), change)
        }
        var picked = selection(s, 3, 4)
        s.feed(Array("\u{1b}[H".utf8))
        s.resize(columns: 10, rows: 1)
        XCTAssertFalse(picked.follow(s))
    }

    func testASelectionStaysOnItsTextWhenTheHistoryDropsLines() {
        var s = screen(10, 2, "")
        for i in 0..<(TerminalScreen.historyLimit + 2) { s.feed(Array("line\(i)\r\n".utf8)) }
        var picked = TerminalSelection(from: .init(line: 3, column: 0), to: .init(line: 3, column: 9), on: s)
        let text = picked.text(on: s)
        s.feed(Array("a\r\nb\r\n".utf8))
        XCTAssertTrue(picked.follow(s))
        XCTAssertEqual(picked.start.line, 1)
        XCTAssertEqual(picked.text(on: s), text)
        s.feed(Array("c\r\nd\r\n".utf8))
        XCTAssertFalse(picked.follow(s))
    }

    func testShrinkingUnderAFullScreenProgramKeepsTheShellsLastLines() {
        var s = screen(10, 6, "1\r\n2\r\n3\r\n4\r\n$ \u{1b}[?1049h")
        s.resize(columns: 10, rows: 3)
        s.feed(Array("\u{1b}[?1049l".utf8))
        XCTAssertEqual(shown(s), ["3", "4", "$"])
        XCTAssertEqual(s.text(from: (0, 0), to: (1, 9)), "1\n2")
        XCTAssertEqual([s.row, s.column], [2, 2])
    }

    func testHostileOutputIsCutShort() {
        var s = TerminalScreen(columns: 1000, rows: 500)
        let started = Date()
        for piece in ["x\u{1b}[65535b", "\u{1b}[65535I", "\u{1b}[65535Z", "\u{1b}[65535S", "\u{1b}[65535T",
                      "\u{1b}[2J", "\u{1b}c", "\u{1b}[?1049h\u{1b}[?1049l", "\u{1b}#8"] {
            s.feed(Array(String(repeating: piece, count: 3000).utf8))
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 30)
        s.feed(Array("\u{1b}c\u{1b}[2Jstill here".utf8))
        XCTAssertEqual(shown(s)[0], "still here")
    }

    func testOneRepeatFillsNoMoreThanALine() {
        let s = screen(5, 4, "x\u{1b}[65535b")
        XCTAssertEqual(shown(s), ["xxxxx", "x", "", ""])
    }

    func testKeys() {
        XCTAssertEqual(TerminalKeys.bytes(.up), Array("\u{1b}[A".utf8))
        XCTAssertEqual(TerminalKeys.bytes(.up, applicationCursor: true), Array("\u{1b}OA".utf8))
        XCTAssertEqual(TerminalKeys.bytes(.left, control: true), Array("\u{1b}[1;5D".utf8))
        XCTAssertEqual(TerminalKeys.bytes(.function(5)), Array("\u{1b}[15~".utf8))
        XCTAssertEqual(TerminalKeys.control("c"), 3)
    }
}
