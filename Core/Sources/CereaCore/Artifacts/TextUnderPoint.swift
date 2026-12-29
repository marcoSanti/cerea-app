import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// The text of a PDF page that a point belongs to, also where none is under it: in a margin, past a
/// line's end or between two lines. Rectangles are in the page's own coordinates; empty ones (line
/// breaks) are passed over.
public enum TextUnderPoint {
    /// The line: the nearest in height, as seen, among those of the point's own column.
    public static func line(at point: CGPoint, in lines: [CGRect], turn: PageTurn) -> Int? {
        let places = lines.enumerated().filter { !$0.element.isEmpty }.map { index, rect in
            (index: index, along: span(rect, turn, along: true), across: away(point, rect, turn, along: false),
             beside: away(point, rect, turn, along: true))
        }
        // Over or under the point, else the nearest to its side: that is the column.
        guard let column = places.min(by: { ($0.beside, $0.across) < ($1.beside, $1.across) }) else { return nil }
        return places.filter { $0.along.lowerBound < column.along.upperBound && column.along.lowerBound < $0.along.upperBound }
            .min { ($0.across, $0.beside) < ($1.across, $1.beside) }?.index
    }

    /// The character of a line: only how far along it counts, whatever the letters' heights.
    public static func character(at point: CGPoint, in characters: [CGRect], turn: PageTurn) -> Int? {
        characters.indices.filter { !characters[$0].isEmpty }
            .min { away(point, characters[$0], turn, along: true) < away(point, characters[$1], turn, along: true) }
    }

    /// How far a point is above or below a line, as seen.
    public static func height(of point: CGPoint, from line: CGRect, turn: PageTurn) -> CGFloat {
        away(point, line, turn, along: false)
    }

    private static func span(_ rect: CGRect, _ turn: PageTurn, along: Bool) -> ClosedRange<CGFloat> {
        let upright = turn.degrees == 0 || turn.degrees == 180
        return upright == along ? rect.minX...rect.maxX : rect.minY...rect.maxY
    }

    private static func away(_ point: CGPoint, _ rect: CGRect, _ turn: PageTurn, along: Bool) -> CGFloat {
        let upright = turn.degrees == 0 || turn.degrees == 180
        let value = upright == along ? point.x : point.y, span = span(rect, turn, along: along)
        return max(span.lowerBound - value, value - span.upperBound, 0)
    }
}
