import AppKit
import CereaCore
import PDFKit
import XCTest

/// What the editor writes onto pages that are turned or cropped, and what is left of a file that is
/// written anew. The files are made here, object by object.
@MainActor
final class PDFRewriteTests: XCTestCase {
    /// A PDF of these objects, numbered from 1; the first is the catalog, the second the page tree.
    private func pdf(_ objects: [String]) throws -> PDFDocument {
        var out = Data("%PDF-1.7\n".utf8)
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(out.count)
            out.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let table = out.count
        var tail = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { tail += String(format: "%010d 00000 n \n", offset) }
        tail += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(table)\n%%EOF\n"
        out.append(Data(tail.utf8))
        return try XCTUnwrap(PDFDocument(data: out))
    }

    private func stream(_ dictionary: String, _ content: String) -> String {
        "<< \(dictionary) /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream"
    }

    private let font = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"

    /// One page with two lines of text. `page` adds to the page's dictionary.
    private func plain(_ page: String = "") throws -> PDFDocument {
        try pdf(["<< /Type /Catalog /Pages 2 0 R >>",
                 "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
                 "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 400] /Contents 4 0 R "
                    + "/Resources << /Font << /F1 5 0 R >> >> \(page) >>",
                 stream("", "BT /F1 14 Tf 40 340 Td (Demand grows next quarter) Tj 0 -40 Td (Supply stays flat) Tj ET"),
                 font])
    }

    private func block(_ colour: (CGFloat, CGFloat, CGFloat), width: Int, height: Int) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: colour.0, green: colour.1, blue: colour.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    /// Red above, blue below.
    private func flag() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 10))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 10, width: 40, height: 10))
        return try XCTUnwrap(context.makeImage())
    }

    /// The colour at a point of the page's own coordinates, as the page is drawn when turned.
    private func colour(_ page: PDFPage, at point: CGPoint) throws -> NSColor {
        let box = page.bounds(for: .cropBox), turn = PageTurn(page.rotation)
        let seen = turn.turned(box.size)
        let corner = turn.topLeft(of: box)
        let dx = point.x - corner.x, dy = point.y - corner.y
        let right = dx * turn.right.x + dy * turn.right.y, down = dx * turn.down.x + dy * turn.down.y
        let picture = page.thumbnail(of: seen, for: .cropBox)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(picture.tiffRepresentation)))
        let scale = CGFloat(bitmap.pixelsWide) / seen.width
        return try XCTUnwrap(bitmap.colorAt(x: Int(right * scale), y: Int(down * scale))?.usingColorSpace(.sRGB))
    }

    private func again(_ marks: PDFMarks) throws -> PDFDocument {
        try XCTUnwrap(PDFDocument(data: try XCTUnwrap(marks.bytes())))
    }

    func testAFormWithoutFieldsDoesNotStopASave() throws {
        let marks = PDFMarks(try pdf(["<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [] >> >>",
                                      "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
                                      "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 400] >>"]))
        let page = try XCTUnwrap(marks.document.page(at: 0))
        marks.write("Seen", at: CGPoint(x: 100, y: 200), on: page, color: .black, size: 12)
        XCTAssertTrue(marks.keeps(try XCTUnwrap(marks.bytes())))
    }

    func testAPictureAndTextStandUprightOnATurnedPage() throws {
        for rotation in [0, 90, 180, 270] {
            let marks = PDFMarks(try plain("/Rotate \(rotation)"))
            let page = try XCTUnwrap(marks.document.page(at: 0))
            let turn = PageTurn(rotation), centre = CGPoint(x: 200, y: 150)
            let stamp = marks.stamp(try flag(), size: CGSize(width: 80, height: 40), centre: centre, on: page)
            XCTAssertEqual(turn.turned(stamp.bounds.size), CGSize(width: 80, height: 40), "\(rotation)")
            let text = marks.write("A line of words", at: CGPoint(x: 100, y: 100), on: page, color: .black, size: 12)
            XCTAssertGreaterThan(turn.turned(text.bounds.size).width, turn.turned(text.bounds.size).height, "\(rotation)")
            XCTAssertEqual(turn.topLeft(of: text.bounds), CGPoint(x: 100, y: 100), "\(rotation)")

            let read = try XCTUnwrap(try again(marks).page(at: 0))
            // Above the centre as seen is red, below it blue.
            let up = turn.offset(right: 0, down: -10)
            let above = try colour(read, at: CGPoint(x: centre.x + up.x, y: centre.y + up.y))
            let below = try colour(read, at: CGPoint(x: centre.x - up.x, y: centre.y - up.y))
            XCTAssertGreaterThan(above.redComponent, 0.7, "\(rotation)")
            XCTAssertLessThan(above.blueComponent, 0.4, "\(rotation)")
            XCTAssertGreaterThan(below.blueComponent, 0.7, "\(rotation)")
            XCTAssertLessThan(below.redComponent, 0.4, "\(rotation)")
        }
    }

    func testAClearTextBoxLeavesThePageUnderItWhite() throws {
        for rotation in [0, 90] {
            let marks = PDFMarks(try plain("/Rotate \(rotation)"))
            let page = try XCTUnwrap(marks.document.page(at: 0))
            let box = marks.write("i", at: CGPoint(x: 100, y: 100), on: page, color: .black, size: 24)
            let read = try XCTUnwrap(try again(marks).page(at: 0))
            // Just inside a corner, away from the letter.
            let inside = PageTurn(rotation).bottomRight(of: box.bounds)
            let towards = CGPoint(x: inside.x + (box.bounds.midX > inside.x ? 2 : -2),
                                  y: inside.y + (box.bounds.midY > inside.y ? 2 : -2))
            let at = try colour(read, at: towards)
            XCTAssertGreaterThan(at.redComponent, 0.9, "\(rotation)")
            XCTAssertGreaterThan(at.greenComponent, 0.9, "\(rotation)")
        }
    }

    func testMarksReadAgainKeepTheirLookWhenOneIsChanged() throws {
        let first = PDFMarks(try plain())
        let page = try XCTUnwrap(first.document.page(at: 0))
        let found = try XCTUnwrap(first.document.findString("Demand grows", withOptions: []).first)
        XCTAssertTrue(first.highlight(found, color: .systemYellow, comment: "Before"))
        _ = first.stamp(try block((0, 1, 0), width: 20, height: 20), size: CGSize(width: 60, height: 60),
                        centre: CGPoint(x: 200, y: 150), on: page)

        let second = PDFMarks(try again(first))
        let reread = try XCTUnwrap(second.document.page(at: 0))
        let highlight = try XCTUnwrap(reread.annotations.first { $0.type == "Highlight" })
        second.reword(highlight, to: "After")

        let third = try XCTUnwrap(try again(second).page(at: 0))
        XCTAssertEqual(third.annotations.first { $0.type == "Highlight" }?.contents, "After")
        let stamp = try colour(third, at: CGPoint(x: 200, y: 150))
        XCTAssertGreaterThan(stamp.greenComponent, 0.7)
        XCTAssertLessThan(stamp.redComponent, 0.4)
        let mark = try XCTUnwrap(third.annotations.first { $0.type == "Highlight" })
        // Its corners are round and letters lie on it: somewhere along its middle it is yellow.
        let along = try stride(from: mark.bounds.minX + 1, to: mark.bounds.maxX, by: 1).map {
            try colour(third, at: CGPoint(x: $0, y: mark.bounds.midY))
        }
        XCTAssertTrue(along.contains { $0.redComponent > 0.7 && $0.blueComponent < 0.7 }, "\(mark.bounds) \(along.prefix(5))")
    }

    func testACropBoxThatDoesNotStartAtZero() throws {
        let marks = PDFMarks(try plain("/CropBox [30 50 370 390]"))
        let page = try XCTUnwrap(marks.document.page(at: 0))
        let stamp = marks.stamp(try block((1, 0, 0), width: 20, height: 20), size: CGSize(width: 40, height: 40),
                                centre: CGPoint(x: 0, y: 0), on: page)
        XCTAssertEqual(stamp.bounds, CGRect(x: 30, y: 50, width: 40, height: 40))
        marks.draw([CGPoint(x: 100, y: 200), CGPoint(x: 160, y: 200)], on: page, color: .systemBlue, width: 8)
        let read = try XCTUnwrap(try again(marks).page(at: 0))
        XCTAssertGreaterThan(try colour(read, at: CGPoint(x: 50, y: 70)).redComponent, 0.7)
        XCTAssertLessThan(try colour(read, at: CGPoint(x: 50, y: 70)).greenComponent, 0.4)
        XCTAssertGreaterThan(try colour(read, at: CGPoint(x: 130, y: 200)).blueComponent, 0.6)
        XCTAssertLessThan(try colour(read, at: CGPoint(x: 130, y: 200)).redComponent, 0.5)
    }

    func testADragThatEndsInTheMarginDoesNotStartOverAtTheFirstCharacter() throws {
        let document = try plain()
        let page = try XCTUnwrap(document.page(at: 0))
        let second = try XCTUnwrap(document.findString("Supply", withOptions: []).first).bounds(for: page)
        let selection = PDFTextDrag(in: document, from: page, CGPoint(x: second.minX + 1, y: second.midY))
            .selection(to: CGPoint(x: 390, y: second.midY), on: page)
        let words = try XCTUnwrap(selection?.string)
        XCTAssertEqual(words.trimmingCharacters(in: .whitespacesAndNewlines), "Supply stays flat")
    }

    /// PDFKit's own places of characters are off by one from the second line on.
    func testADragOnALaterLineTakesTheWordUnderIt() throws {
        let document = try plain()
        let page = try XCTUnwrap(document.page(at: 0))
        let word = try XCTUnwrap(document.findString("stays", withOptions: []).first).bounds(for: page)
        let selection = PDFTextDrag(in: document, from: page, CGPoint(x: word.minX + 1, y: word.midY))
            .selection(to: CGPoint(x: word.maxX - 1, y: word.midY), on: page)
        XCTAssertEqual(selection?.string, "stays")
    }

    func testADragOverBlankPaperTakesNothing() throws {
        let document = try plain()
        let page = try XCTUnwrap(document.page(at: 0))
        XCTAssertNil(PDFTextDrag(in: document, from: page, CGPoint(x: 50, y: 100)).selection(to: CGPoint(x: 90, y: 80), on: page))
        let through = PDFTextDrag(in: document, from: page, CGPoint(x: 40, y: 390)).selection(to: CGPoint(x: 390, y: 200), on: page)
        XCTAssertEqual(through?.string?.contains("Demand"), true)
        XCTAssertEqual(through?.string?.contains("flat"), true)
    }

    func testADragOntoAPageWithoutTextKeepsWhatCameBefore() throws {
        let document = try plain()
        document.insert(PDFPage(), at: 1)
        let page = try XCTUnwrap(document.page(at: 0)), empty = try XCTUnwrap(document.page(at: 1))
        let second = try XCTUnwrap(document.findString("Supply", withOptions: []).first).bounds(for: page)
        let selection = PDFTextDrag(in: document, from: page, CGPoint(x: second.minX + 1, y: second.midY))
            .selection(to: CGPoint(x: 50, y: 50), on: empty)
        XCTAssertEqual(selection?.string?.trimmingCharacters(in: .whitespacesAndNewlines), "Supply stays flat")
    }

    func testTakingAMarkOffTakesItsPopupAndUndoBringsBothBack() throws {
        let first = PDFMarks(try pdf([
            "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 400] /Annots [4 0 R 5 0 R] >>",
            "<< /Type /Annot /Subtype /Square /Rect [50 50 90 90] /Contents (Note) /Popup 5 0 R >>",
            "<< /Type /Annot /Subtype /Popup /Rect [100 100 200 160] /Parent 4 0 R >>"]))
        let page = try XCTUnwrap(first.document.page(at: 0))
        let square = try XCTUnwrap(page.annotations.first { $0.type == "Square" })
        first.remove(square)
        XCTAssertEqual(page.annotations.map { $0.type ?? "" }, [])
        first.undo()
        XCTAssertEqual(page.annotations.compactMap(\.type).sorted(), ["Popup", "Square"])
    }

    // MARK: A file written anew

    private func report(_ name: String, _ document: PDFDocument) throws -> (before: PDFCounts, after: PDFCounts, bytes: Data) {
        let marks = PDFMarks(document)
        let page = try XCTUnwrap(document.page(at: 0))
        marks.draw([CGPoint(x: 10, y: 10), CGPoint(x: 60, y: 60)], on: page, color: .black, width: 2)
        let bytes = try XCTUnwrap(marks.bytes())
        let before = PDFMarks.counts(document), after = PDFMarks.counts(try XCTUnwrap(PDFDocument(data: bytes)))
        let text = String(decoding: bytes, as: UTF8.self)
        print("[\(name)] before \(before) after \(after); structure tree \(text.contains("/StructTreeRoot")), "
              + "marked \(text.contains("/MarkInfo")), attachment \(text.contains("/EmbeddedFile")), "
              + "allowed \(marks.keeps(bytes))")
        return (before, after, bytes)
    }

    /// What survives is printed: tags and attachments are not what the save is refused for.
    func testWhatSurvivesOfATaggedFile() throws {
        let document = try pdf([
            "<< /Type /Catalog /Pages 2 0 R /MarkInfo << /Marked true >> /StructTreeRoot 6 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 400] /Contents 4 0 R /StructParents 0 "
                + "/Resources << /Font << /F1 5 0 R >> >> >>",
            stream("", "/P << /MCID 0 >> BDC BT /F1 14 Tf 40 340 Td (Tagged) Tj ET EMC"), font,
            "<< /Type /StructTreeRoot /K 7 0 R >>",
            "<< /Type /StructElem /S /P /P 6 0 R /Pg 3 0 R /K 0 >>"])
        let result = try report("tagged", document)
        XCTAssertEqual(result.after.pages, 1)
        XCTAssertTrue(try XCTUnwrap(PDFDocument(data: result.bytes)?.string).contains("Tagged"))
    }

    func testAFormKeepsItsFields() throws {
        let document = try pdf([
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [4 0 R 5 0 R] /DA (/Helv 0 Tf 0 g) >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 400] /Annots [4 0 R 5 0 R] >>",
            "<< /Type /Annot /Subtype /Widget /FT /Tx /T (name) /V (Ada) /Rect [40 280 240 304] /P 3 0 R >>",
            "<< /Type /Annot /Subtype /Widget /FT /Btn /T (agreed) /V /Off /AS /Off /Rect [40 240 60 260] /P 3 0 R >>"])
        XCTAssertFalse(PDFMarks.isPureXFA(document))
        let result = try report("form", document)
        XCTAssertEqual(result.before.fields, 2)
        XCTAssertTrue(result.before.hasForm)
        XCTAssertTrue(result.before.allKept(in: result.after))
    }

    func testWhatSurvivesOfAFileWithAnAttachment() throws {
        let document = try pdf([
            "<< /Type /Catalog /Pages 2 0 R /Names << /EmbeddedFiles << /Names [(data.csv) 4 0 R] >> >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 400] >>",
            "<< /Type /Filespec /F (data.csv) /EF << /F 5 0 R >> >>",
            stream("/Type /EmbeddedFile", "a,b\n1,2")])
        let result = try report("attachment", document)
        XCTAssertEqual(result.after.pages, 1)
    }

    func testAFormThatOnlyExistsAsXFAIsNotEdited() throws {
        let document = try pdf([
            "<< /Type /Catalog /Pages 2 0 R /NeedsRendering true /AcroForm << /Fields [] /XFA 4 0 R >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 400] >>",
            stream("", "<xdp:xdp xmlns:xdp=\"http://ns.adobe.com/xdp/\"/>")])
        XCTAssertTrue(PDFMarks.isPureXFA(document))
        XCTAssertFalse(PDFMarks.isPureXFA(try plain()))
    }
}
