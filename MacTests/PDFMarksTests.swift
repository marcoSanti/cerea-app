import AppKit
import CereaCore
import PDFKit
import XCTest

/// What is written onto a PDF is still there, as the same kinds of annotation, once the file is
/// saved and read again.
@MainActor
final class PDFMarksTests: XCTestCase {
    /// One page with a line of text and a text field.
    private func document() throws -> PDFDocument {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 400, height: 400)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        ("Demand grows next quarter" as NSString).draw(at: CGPoint(x: 40, y: 340),
                                                       withAttributes: [.font: NSFont.systemFont(ofSize: 14),
                                                                        .foregroundColor: NSColor.black])
        NSGraphicsContext.restoreGraphicsState()
        context.endPDFPage()
        context.closePDF()
        let document = try XCTUnwrap(PDFDocument(data: data as Data))
        let field = PDFAnnotation(bounds: CGRect(x: 40, y: 280, width: 200, height: 24), forType: .widget,
                                  withProperties: nil)
        field.widgetFieldType = .text
        field.fieldName = "name"
        try XCTUnwrap(document.page(at: 0)).addAnnotation(field)
        return try XCTUnwrap(PDFDocument(data: try XCTUnwrap(document.dataRepresentation())))
    }

    private func red() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        return try XCTUnwrap(context.makeImage())
    }

    func testMarksAndFieldsSurviveSavingAndReading() throws {
        let marks = PDFMarks(try document())
        let page = try XCTUnwrap(marks.document.page(at: 0))
        let start = marks.changes

        let found = try XCTUnwrap(marks.document.findString("Demand grows", withOptions: []).first)
        XCTAssertTrue(marks.highlight(found, color: .systemYellow, comment: "Check this"))
        marks.draw([CGPoint(x: 50, y: 200), CGPoint(x: 90, y: 220), CGPoint(x: 130, y: 200)], on: page,
                   color: .systemRed, width: 3)
        marks.write("Seen", at: CGPoint(x: 200, y: 160), on: page, color: .black, size: 12)
        _ = marks.stamp(try red(), size: CGSize(width: 60, height: 60), centre: CGPoint(x: 100, y: 100), on: page)
        try XCTUnwrap(page.annotations.first { $0.type == "Widget" }).widgetStringValue = "Ada"
        XCTAssertNotEqual(marks.changes, start)

        let read = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(marks.bytes())))
        let again = try XCTUnwrap(read.page(at: 0))
        let kinds = again.annotations.compactMap(\.type)
        for kind in ["Highlight", "Ink", "FreeText", "Stamp", "Widget"] { XCTAssertTrue(kinds.contains(kind), kind) }
        XCTAssertEqual(again.annotations.first { $0.type == "Highlight" }?.contents, "Check this")
        XCTAssertEqual(again.annotations.first { $0.type == "FreeText" }?.contents, "Seen")
        XCTAssertEqual(again.annotations.first { $0.type == "Widget" }?.widgetStringValue, "Ada")

        // The picture is part of the saved file, not only of the drawing made here.
        let picture = again.thumbnail(of: CGSize(width: 400, height: 400), for: .mediaBox)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(picture.tiffRepresentation)))
        let scale = CGFloat(bitmap.pixelsWide) / 400
        let colour = try XCTUnwrap(bitmap.colorAt(x: Int(100 * scale), y: Int(300 * scale))?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(colour.redComponent, 0.7)
        XCTAssertLessThan(colour.greenComponent, 0.4)
    }

    func testUndoingEverythingLeavesNothingUnsaved() throws {
        let marks = PDFMarks(try document())
        let page = try XCTUnwrap(marks.document.page(at: 0))
        let start = marks.changes, before = page.annotations.count
        marks.draw([CGPoint(x: 10, y: 10)], on: page, color: .black, width: 1)
        marks.write("A", at: CGPoint(x: 50, y: 50), on: page, color: .black, size: 10)
        marks.undo()
        marks.undo()
        XCTAssertEqual(marks.changes, start)
        XCTAssertEqual(page.annotations.count, before)
        marks.redo()
        XCTAssertNotEqual(marks.changes, start)
        XCTAssertEqual(page.annotations.count, before + 1)
    }
}
