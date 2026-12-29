import XCTest
@testable import CereaCore

final class TerminalLinkTests: XCTestCase {
    private func screen(_ text: String, columns: Int = 80) -> TerminalScreen {
        var screen = TerminalScreen(columns: columns, rows: 10)
        screen.feed(Array(text.utf8))
        return screen
    }

    func testAnAddressIsFoundWithoutWhatSurroundsIt() {
        let s = screen("See (https://example.org/a_(b)?x=1). Done")
        XCTAssertEqual(s.link(line: 0, column: 10)?.absoluteString, "https://example.org/a_(b)?x=1")
        XCTAssertNil(s.link(line: 0, column: 0))
        XCTAssertNil(s.link(line: 0, column: 4))
        XCTAssertNil(s.link(line: 0, column: 39))
    }

    func testAnAddressOverWrappedLines() {
        let s = screen("go http://localhost:5173/deep/path now", columns: 12)
        XCTAssertEqual(s.link(line: 1, column: 2)?.absoluteString, "http://localhost:5173/deep/path")
    }

    func testOnlyWebAddresses() {
        XCTAssertNil(screen("file:///etc/passwd").link(line: 0, column: 3))
        XCTAssertNil(screen("javascript:alert(1)").link(line: 0, column: 3))
        XCTAssertNil(screen("http:// nothing").link(line: 0, column: 3))
        XCTAssertNil(screen("https://known.org@else.org/a").link(line: 0, column: 3))
    }
}
