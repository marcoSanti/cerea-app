import XCTest
@testable import CereaCore

final class PointedSelectionTests: XCTestCase {
    private var state = PointedSelection<String>()

    func testTheTextThePointerComesToIsSelectableUntilItLeaves() {
        XCTAssertEqual(state.selectable, [])
        state.entered("a")
        XCTAssertEqual(state.selectable, ["a"])
        state.left("a")
        XCTAssertEqual(state.selectable, [])
    }

    func testTheNextTextCanSayItFirst() {
        state.entered("a")
        state.entered("b")
        state.left("a")
        XCTAssertEqual(state.selectable, ["b"])
        XCTAssertEqual(state.under, "b")
    }

    func testAPressedTextStaysAlsoThroughAPressOnNoText() {
        state.entered("a")
        state.pressed()
        state.left("a")
        XCTAssertEqual(state.selectable, ["a"])
        // Passing over others does not end it.
        state.entered("b")
        XCTAssertEqual(state.selectable, ["a", "b"])
        state.left("b")
        XCTAssertEqual(state.selectable, ["a"])
        // A press on no text: a Copy button, the sidebar.
        state.pressed()
        XCTAssertEqual(state.selectable, ["a"])
        XCTAssertEqual(state.held, "a")
    }

    func testAPressInAnotherTextMovesTheHold() {
        state.entered("a")
        state.pressed()
        state.left("a")
        state.entered("b")
        state.pressed()
        XCTAssertEqual(state.selectable, ["b"])
        XCTAssertEqual(state.held, "b")
    }

    func testAScrollDoesNotMakeSelectableWhatItMovesUnderThePointer() {
        state.scrolled()
        state.entered("a")
        state.left("a")
        state.entered("b")
        XCTAssertEqual(state.selectable, [])
        state.moved()
        XCTAssertEqual(state.selectable, ["b"])
    }

    func testMovingThePointerDuringAScrollIsEnough() {
        state.scrolled()
        state.entered("a")
        state.moved()
        XCTAssertEqual(state.selectable, ["a"])
        XCTAssertFalse(state.scrolling)
    }

    func testNothingIsTurnedDuringAScroll() {
        state.entered("a")
        state.scrolled()
        state.left("a")
        state.entered("b")
        XCTAssertEqual(state.selectable, ["a"])
        state.left("b")
        state.moved()
        XCTAssertEqual(state.selectable, [])
    }

    func testAPartThatGoesDuringAScrollIsNotSelectable() {
        state.entered("a")
        state.scrolled()
        state.gone("a")
        XCTAssertEqual(state.selectable, [])
    }

    func testAHeldSelectionLastsThroughScrolling() {
        state.entered("a")
        state.pressed()
        state.scrolled()
        state.left("a")
        state.entered("b")
        state.moved()
        XCTAssertEqual(state.selectable, ["a", "b"])
    }

    func testAPressThatEndsAScrollTakesTheTextUnderIt() {
        state.scrolled()
        state.entered("a")
        state.pressed()
        XCTAssertEqual(state.selectable, ["a"])
        XCTAssertEqual(state.held, "a")
    }

    func testATextThatGoesIsNotPointedButKeepsItsHold() {
        state.entered("a")
        state.pressed()
        state.gone("a")
        XCTAssertNil(state.under)
        XCTAssertNil(state.pointed)
        XCTAssertEqual(state.selectable, ["a"])
    }

    func testALongTextIsDividedAndKeepsItsPartsAsItGrows() {
        typealias State = PointedSelection<String>
        XCTAssertEqual(State.parts(of: []), [])
        XCTAssertEqual(State.parts(of: [5000]), [0..<1])
        XCTAssertEqual(State.parts(of: [10, 10, 10, 10, 10]), [0..<4, 4..<5])
        XCTAssertEqual(State.parts(of: [700, 700, 5000, 10]), [0..<1, 1..<2, 2..<3, 3..<4])
        let weights = (0..<40).map { ($0 * 379) % 900 }
        for count in 1..<weights.count {
            let before = State.parts(of: Array(weights.prefix(count))), after = State.parts(of: Array(weights.prefix(count + 1)))
            XCTAssertEqual(before.map(\.lowerBound), Array(after.map(\.lowerBound).prefix(before.count)))
            XCTAssertEqual(after.last?.upperBound, count + 1)
        }
    }
}
