import Foundation
import XCTest
#if canImport(CoreGraphics)
import CoreGraphics
#endif
@testable import CereaCore

/// Putting things upright on turned pages, and what goes with marking a PDF.
final class PageTurnTests: XCTestCase {
    func testABoxStandsAtItsTopLeftAsSeen() {
        let at = CGPoint(x: 100, y: 200), size = CGSize(width: 60, height: 20)
        let expected: [(Int, CGRect, CGPoint)] = [
            (0, CGRect(x: 100, y: 180, width: 60, height: 20), CGPoint(x: 160, y: 180)),
            (90, CGRect(x: 100, y: 200, width: 20, height: 60), CGPoint(x: 120, y: 260)),
            (180, CGRect(x: 40, y: 200, width: 60, height: 20), CGPoint(x: 40, y: 220)),
            (-90, CGRect(x: 80, y: 140, width: 20, height: 60), CGPoint(x: 80, y: 140)),
        ]
        for (rotation, rect, corner) in expected {
            let turn = PageTurn(rotation)
            XCTAssertEqual(turn.rect(topLeft: at, visual: size), rect, "\(rotation)")
            XCTAssertEqual(turn.topLeft(of: rect), at, "\(rotation)")
            XCTAssertEqual(turn.bottomRight(of: rect), corner, "\(rotation)")
            XCTAssertEqual(turn.turned(rect.size), size, "\(rotation)")
        }
        XCTAssertEqual(PageTurn(450).degrees, 90)
        XCTAssertEqual(PageTurn(270), PageTurn(-90))
    }

    func testResizingByTheCornerKeepsTheTopLeftAndTheShape() {
        for rotation in [0, 90, 180, 270] {
            let turn = PageTurn(rotation), at = CGPoint(x: 300, y: 300)
            let rect = turn.rect(topLeft: at, visual: CGSize(width: 100, height: 50))
            // Dragged 40 to the right, as seen.
            let larger = turn.resized(rect, by: turn.offset(right: 40, down: 7))
            XCTAssertEqual(turn.topLeft(of: larger), at, "\(rotation)")
            XCTAssertEqual(turn.turned(larger.size), CGSize(width: 140, height: 70), "\(rotation)")
            XCTAssertEqual(turn.turned(turn.resized(rect, by: turn.offset(right: -500, down: 0)).size),
                           CGSize(width: 24, height: 12), "\(rotation)")
        }
    }

    func testMarksAreGoneThroughAsThePageIsRead() {
        let turn = PageTurn(90)
        // On a page turned a quarter, "further down" is a larger x.
        let places = [
            MarkOrder.Place(page: 1, rect: CGRect(x: 0, y: 0, width: 10, height: 10), turn: PageTurn(0)),
            MarkOrder.Place(page: 0, rect: CGRect(x: 200, y: 10, width: 10, height: 10), turn: turn),
            MarkOrder.Place(page: 0, rect: CGRect(x: 100, y: 90, width: 10, height: 10), turn: turn),
            MarkOrder.Place(page: 0, rect: CGRect(x: 100, y: 10, width: 10, height: 10), turn: turn),
        ]
        XCTAssertEqual(MarkOrder.sorted(places), [3, 2, 1, 0])
        XCTAssertEqual(MarkOrder.step(3, from: nil, by: 1, wrapping: false), 0)
        XCTAssertEqual(MarkOrder.step(3, from: nil, by: -1, wrapping: false), 2)
        XCTAssertEqual(MarkOrder.step(3, from: 0, by: 1, wrapping: false), 1)
        XCTAssertNil(MarkOrder.step(3, from: 2, by: 1, wrapping: false))
        XCTAssertNil(MarkOrder.step(3, from: 0, by: -1, wrapping: false))
        XCTAssertEqual(MarkOrder.step(3, from: 0, by: -1, wrapping: true), 2)
        XCTAssertNil(MarkOrder.step(0, from: nil, by: 1, wrapping: true))
    }

    func testAWrittenFileThatLostSomethingIsNoticed() {
        let before = PDFCounts(pages: 2, fields: 3, annotations: 5, hasForm: true)
        XCTAssertTrue(before.allKept(in: before))
        XCTAssertTrue(before.allKept(in: PDFCounts(pages: 2, fields: 3, annotations: 6, hasForm: true)))
        for lost in [PDFCounts(pages: 1, fields: 3, annotations: 5, hasForm: true),
                     PDFCounts(pages: 2, fields: 2, annotations: 5, hasForm: true),
                     PDFCounts(pages: 2, fields: 3, annotations: 4, hasForm: true),
                     PDFCounts(pages: 2, fields: 3, annotations: 5, hasForm: false)] {
            XCTAssertFalse(before.allKept(in: lost), "\(lost)")
        }
    }

    func testAFormWithoutFieldsNeedNotBeThereAgain() {
        let before = PDFCounts(pages: 1, fields: 0, annotations: 0, hasForm: true)
        XCTAssertTrue(before.allKept(in: PDFCounts(pages: 1, fields: 0, annotations: 1, hasForm: false)))
    }

    func testOnlyAPureXFAFormIsRefused() {
        XCTAssertTrue(PDFForm.isPureXFA(hasXFA: true, needsRendering: true, fields: 0))
        XCTAssertFalse(PDFForm.isPureXFA(hasXFA: true, needsRendering: true, fields: 4))
        XCTAssertFalse(PDFForm.isPureXFA(hasXFA: true, needsRendering: false, fields: 0))
        XCTAssertFalse(PDFForm.isPureXFA(hasXFA: false, needsRendering: true, fields: 0))
    }

    func testAPictureCountsOnlyIfOneViewHeldTheVersionAllTheWhile() {
        final class View {}
        let one = View(), other = View()
        let held = PageOnScreen(view: ObjectIdentifier(one), content: "v2")
        XCTAssertTrue(PageOnScreen.pictureShows("v2", before: held, after: held))
        // The view still holds the version before.
        XCTAssertFalse(PageOnScreen.pictureShows("v3", before: held, after: held))
        XCTAssertFalse(PageOnScreen.pictureShows("v2", before: held,
                                                 after: PageOnScreen(view: ObjectIdentifier(other), content: "v2")))
        XCTAssertFalse(PageOnScreen.pictureShows("v2", before: held,
                                                 after: PageOnScreen(view: ObjectIdentifier(one), content: "v3")))
        XCTAssertFalse(PageOnScreen.pictureShows("v2", before: nil, after: nil))
    }
}
