import Foundation
import XCTest
@testable import CereaCore

/// Marks on a picture of a page.
final class ImageMarksTests: XCTestCase {
    private func marks() -> ImageMarks { ImageMarks(size: CGSize(width: 700, height: 400)) }
    private func shape(_ tool: ImageMarks.Tool, _ points: [(Double, Double)]) -> ImageMarks.Shape {
        .init(tool: tool, color: ImageMarks.colors[0], points: points.map { CGPoint(x: $0.0, y: $0.1) })
    }

    func testATapIsADotOnlyWithThePenAndUndoTakesDrawingsBack() {
        var marks = marks()
        marks.add(shape(.arrow, [(10, 10), (11, 10)]))
        marks.add(shape(.rect, [(10, 10)]))
        XCTAssertTrue(marks.isEmpty)
        marks.add(shape(.pen, [(10, 10)]))
        marks.add(shape(.arrow, [(10, 10), (100, 10)]))
        XCTAssertEqual(marks.shapes.count, 2)
        marks.undo()
        XCTAssertEqual(marks.shapes.map(\.tool), [.pen])
    }

    func testNotesAreNumberedWithoutTheEmptyOnes() {
        var marks = marks()
        let first = marks.addNote(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 11, y: 10))
        let empty = marks.addNote(from: CGPoint(x: 50, y: 50), to: CGPoint(x: 50, y: 50))
        let third = marks.addNote(from: CGPoint(x: 200, y: 100), to: CGPoint(x: 100, y: 200))
        XCTAssertEqual(marks.notes[0].rect.size, .zero)
        XCTAssertEqual(marks.notes[2].rect, CGRect(x: 100, y: 100, width: 100, height: 100))
        marks.write("  Too big ", note: first)
        marks.write("Line one\n\n  line two", note: third)
        marks.leave(note: first)
        XCTAssertEqual(marks.notes.count, 3)
        marks.finish()
        XCTAssertEqual(marks.notes.map(\.id), [first, third])
        XCTAssertFalse(marks.notes.contains { $0.id == empty })
        XCTAssertEqual(marks.text(subject: "\"Timer\" (v2)"),
                       "\"Timer\" (v2) screenshot with numbered marks:\n1. Too big\n2. Line one\n   line two")
        marks.clear()
        XCTAssertNil(marks.text(subject: nil))
    }

    func testANumberStaysInsideThePictureAndCanBeHit() {
        var marks = marks()
        let id = marks.addNote(from: .zero, to: .zero)
        let centre = marks.badgeCentre(marks.notes[0].rect)
        XCTAssertGreaterThan(centre.x, marks.badgeRadius - 1)
        XCTAssertEqual(marks.note(at: centre, scale: 1), id)
        XCTAssertNil(marks.note(at: CGPoint(x: 300, y: 300), scale: 1))
        // Shown small, the hit area is at least 14 screen points.
        XCTAssertEqual(marks.note(at: CGPoint(x: centre.x + 100, y: centre.y), scale: 0.1), id)
        XCTAssertEqual(marks.clamped(CGPoint(x: -5, y: 900)), CGPoint(x: 0, y: 400))
    }

    func testNamesAndTheMessageBox() {
        XCTAssertEqual(ImageMarks.fileName(identifier: "my page/é  1", version: 3), "my-page-1-v3-screenshot.png")
        XCTAssertEqual(ImageMarks.fileName(identifier: "", version: 1), "artifact-v1-screenshot.png")
        XCTAssertEqual(ImageMarks.joined(draft: "  ", notes: "N"), "N")
        XCTAssertEqual(ImageMarks.joined(draft: "See", notes: "N"), "See\n\nN")
        XCTAssertEqual(ImageMarks(size: CGSize(width: 3500, height: 100)).strokeWidth, 10)
    }
}
