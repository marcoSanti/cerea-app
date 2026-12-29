import XCTest
@testable import CereaCore

final class TextUnderPointTests: XCTestCase {
    private let long = CGRect(x: 10, y: 80, width: 30, height: 10), short = CGRect(x: 10, y: 60, width: 20, height: 10)

    private func line(_ x: CGFloat, _ y: CGFloat, _ lines: [CGRect]? = nil, turn: Int = 0) -> Int? {
        TextUnderPoint.line(at: CGPoint(x: x, y: y), in: lines ?? [long, .zero, short], turn: PageTurn(turn))
    }

    func testALineUnderThePoint() { XCTAssertEqual(line(25, 85), 0) }
    func testAMarginBelongsToItsLine() {
        XCTAssertEqual(line(300, 65), 2, "not the longer line above")
        XCTAssertEqual(line(35, 65), 2, "past a short line's end, under the longer one")
        XCTAssertEqual(line(0, 65), 2)
    }
    func testBetweenLinesTheNearerOne() { XCTAssertEqual(line(25, 72), 2) }
    func testATurnedPageReadsAlongItsOwnLines() {
        // Side by side on paper, one under the other as seen.
        let lines = [CGRect(x: 10, y: 10, width: 10, height: 100), CGRect(x: 30, y: 10, width: 10, height: 50)]
        XCTAssertEqual(line(34, 90, lines, turn: 90), 1)
        XCTAssertEqual(line(12, 200, lines, turn: 270), 0)
    }
    func testAGapInAColumnStaysInThatColumn() {
        let left = (0..<10).map { CGRect(x: 10, y: 200 - 12 * CGFloat($0), width: 100, height: 11) }
        let right = [CGRect(x: 130, y: 195, width: 100, height: 11), CGRect(x: 130, y: 120, width: 100, height: 11)]
        XCTAssertEqual(line(150, 180, left + right), 10)
        XCTAssertEqual(line(150, 135, left + right), 11)
        XCTAssertEqual(line(300, 180, left + right), 10, "the right margin is the right column's")
        XCTAssertEqual(line(0, 180, left + right), 2)
    }
    func testInALineOnlyTheWayAlongItCounts() {
        // A tall letter, then small ones: the point is above the small ones.
        let characters = [CGRect(x: 10, y: 60, width: 20, height: 30), .zero, CGRect(x: 30, y: 60, width: 5, height: 8),
                          CGRect(x: 35, y: 60, width: 5, height: 8)]
        func at(_ x: CGFloat) -> Int? { TextUnderPoint.character(at: CGPoint(x: x, y: 85), in: characters, turn: PageTurn(0)) }
        XCTAssertEqual(at(37), 3)
        XCTAssertEqual(at(32), 2)
        XCTAssertEqual(at(500), 3)
        XCTAssertEqual(at(0), 0)
    }
    func testAPageWithoutText() {
        XCTAssertNil(line(0, 0, [.zero]))
        XCTAssertNil(TextUnderPoint.character(at: .zero, in: [], turn: PageTurn(0)))
    }
}
