import AppKit
import SwiftUI
import XCTest

/// Each row of a table gets the height its highest cell needs, the last one too.
@MainActor
final class TableLayoutTests: XCTestCase {
    private final class CellView: NSView {}
    private struct Cell: NSViewRepresentable {
        let size: CGSize
        func makeNSView(context: Context) -> CellView { CellView() }
        func updateNSView(_ view: CellView, context: Context) {}
        func sizeThatFits(_ proposal: ProposedViewSize, nsView: CellView, context: Context) -> CGSize? { size }
    }

    func testRowsAreAsHighAsTheirHighestCell() {
        let heights: [CGFloat] = [16, 32, 48, 32, 48, 48]
        let host = NSHostingView(rootView: TableLayout(columns: 2) {
            ForEach(heights.indices, id: \.self) { row in
                ForEach(0..<2, id: \.self) { column in
                    Cell(size: CGSize(width: 60 + CGFloat(column) * 40, height: column == 1 ? heights[row] : 16))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
        })
        let size = host.fittingSize
        XCTAssertEqual(size.height, heights.reduce(0, +), accuracy: 1)
        XCTAssertEqual(size.width, 160, accuracy: 1)
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        var cells: [NSView] = []
        func collect(_ view: NSView) {
            if view is CellView { cells.append(view) }
            view.subviews.forEach(collect)
        }
        collect(host)
        XCTAssertEqual(cells.count, heights.count * 2)
        for cell in cells {
            let frame = cell.convert(cell.bounds, to: host)
            XCTAssertTrue(host.bounds.insetBy(dx: -1, dy: -1).contains(frame), "\(frame) is outside \(host.bounds)")
        }
    }

    func testAFillAndALineTakeTheirRowAndNoRoom() {
        let host = NSHostingView(rootView: TableLayout(columns: 2) {
            Cell(size: CGSize(width: 1, height: 1)).frame(maxWidth: .infinity, maxHeight: .infinity)
                .layoutValue(key: TableLayout.Part.self, value: .fill(row: 0))
            ForEach(0..<4, id: \.self) { index in Color.clear.frame(width: 50, height: index < 2 ? 20 : 30) }
            Divider().layoutValue(key: TableLayout.Part.self, value: .line(row: 1))
        })
        XCTAssertEqual(host.fittingSize.height, 50, accuracy: 1)
        XCTAssertEqual(host.fittingSize.width, 100, accuracy: 1)
    }
}
