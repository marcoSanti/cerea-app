#if os(macOS) || os(Linux)
import Foundation
import XCTest
@testable import CereaCore

/// A table on screen: edits land in the row they were made in.
@MainActor
final class TableModelTests: XCTestCase {
    private let text = "name,n\nb,2\nc,3\na,1\n"

    private func column(_ model: TableModel) -> [String] { model.rows.map { model.table!.rows[$0][0] } }

    func testAnEditUnderSortAndFilterLandsInItsRow() {
        let model = TableModel()
        model.load(text)
        model.sort(by: 0)
        XCTAssertEqual(column(model), ["a", "b", "c"])
        // The first row drawn is the third of the table.
        XCTAssertEqual(model.set("z", row: model.rows[0], column: 0), "name,n\nb,2\nc,3\nz,1\n")
        XCTAssertEqual(column(model), ["b", "c", "z"])
        model.filter = "c"
        XCTAssertEqual(model.set("9", row: model.rows[0], column: 1), "name,n\nb,2\nc,9\nz,1\n")
        XCTAssertNil(model.set("9", row: model.rows[0], column: 1), "nothing changed")
    }

    func testDeletingAndAddingKeepPlacesRight() {
        let model = TableModel()
        model.load(text)
        model.sort(by: 0)
        let epoch = model.epoch
        XCTAssertEqual(model.delete([0]), "name,n\nc,3\na,1\n")
        XCTAssertGreaterThan(model.epoch, epoch, "places held from before are of no use")
        XCTAssertEqual(column(model), ["a", "c"])
        _ = model.addRow()
        XCTAssertEqual(column(model), ["a", "c", ""])
        XCTAssertEqual(model.set("d", row: model.rows[2], column: 0), "name,n\nc,3\na,1\nd,\n")
        let revision = model.revision
        model.load("name,n\nc,3\na,1\nd,\n")
        XCTAssertEqual(model.revision, revision, "its own text is not read again")
    }

    func testALargeTableIsReadOffTheMainThreadOnce() async {
        let model = TableModel(atOnce: 0)
        model.load(text)
        XCTAssertTrue(model.reading)
        XCTAssertNil(model.table)
        model.sort(by: 1)
        await model.settle()
        XCTAssertFalse(model.reading)
        XCTAssertEqual(column(model), ["a", "b", "c"])
        model.load("name\nx\n")
        XCTAssertNil(model.set("y", row: 0, column: 0), "not while another text is read")
        await model.settle()
        XCTAssertEqual(column(model), ["x"])
    }

    func testTabSeparatedValues() {
        let model = TableModel()
        model.load("a\tb\n1,5\t\"six\n\t\n", separator: "\t")
        XCTAssertEqual(model.table, CSVTable(header: ["a", "b"], rows: [["1,5", "\"six"], ["", ""]]))
    }
}
#endif
