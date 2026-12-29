import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// How a page of a PDF is turned on screen (`/Rotate`), for putting things on it upright. Points
/// and rectangles are the page's own, not turned, with y upwards; "right" and "down" are what the
/// user sees.
public struct PageTurn: Equatable, Sendable {
    /// Clockwise: 0, 90, 180 or 270.
    public let degrees: Int

    public init(_ rotation: Int) {
        let turned = ((rotation % 360) + 360) % 360
        degrees = turned - turned % 90
    }

    /// One step to the right on screen, in the page's own coordinates.
    public var right: CGPoint {
        switch degrees {
        case 90: CGPoint(x: 0, y: 1)
        case 180: CGPoint(x: -1, y: 0)
        case 270: CGPoint(x: 0, y: -1)
        default: CGPoint(x: 1, y: 0)
        }
    }

    /// One step down on screen.
    public var down: CGPoint {
        switch degrees {
        case 90: CGPoint(x: 1, y: 0)
        case 180: CGPoint(x: 0, y: 1)
        case 270: CGPoint(x: -1, y: 0)
        default: CGPoint(x: 0, y: -1)
        }
    }

    /// The size on the page of what looks `visual` large on screen, and the reverse.
    public func turned(_ size: CGSize) -> CGSize {
        degrees == 90 || degrees == 270 ? CGSize(width: size.height, height: size.width) : size
    }

    /// The page delta of a move by `dx` to the right and `dy` down, as seen.
    public func offset(right dx: CGFloat, down dy: CGFloat) -> CGPoint {
        CGPoint(x: right.x * dx + down.x * dy, y: right.y * dx + down.y * dy)
    }

    /// The page rectangle of a box of this visual size whose top left, as seen, is at `point`.
    public func rect(topLeft point: CGPoint, visual: CGSize) -> CGRect {
        let across = offset(right: visual.width, down: visual.height)
        return CGRect(x: min(point.x, point.x + across.x), y: min(point.y, point.y + across.y),
                      width: abs(across.x), height: abs(across.y))
    }

    private func corner(_ rect: CGRect, right atRight: Bool, bottom atBottom: Bool) -> CGPoint {
        let x = (atRight ? right.x : -right.x) + (atBottom ? down.x : -down.x)
        let y = (atRight ? right.y : -right.y) + (atBottom ? down.y : -down.y)
        return CGPoint(x: x > 0 ? rect.maxX : rect.minX, y: y > 0 ? rect.maxY : rect.minY)
    }

    public func topLeft(of rect: CGRect) -> CGPoint { corner(rect, right: false, bottom: false) }
    public func bottomRight(of rect: CGRect) -> CGPoint { corner(rect, right: true, bottom: true) }

    /// A box dragged by its bottom right corner: the top left stays and the shape is kept.
    public func resized(_ rect: CGRect, by delta: CGPoint, smallest: CGFloat = 24) -> CGRect {
        let old = turned(rect.size)
        let width = max(smallest, old.width + delta.x * right.x + delta.y * right.y)
        let height = width * old.height / max(old.width, 1)
        return self.rect(topLeft: topLeft(of: rect), visual: CGSize(width: width, height: height))
    }
}

/// The order in which marks are gone through with the keyboard: by page, then as they are read.
public enum MarkOrder {
    public struct Place: Equatable, Sendable {
        public var page: Int
        public var rect: CGRect
        public var turn: PageTurn
        public init(page: Int, rect: CGRect, turn: PageTurn) {
            self.page = page; self.rect = rect; self.turn = turn
        }
    }

    /// The indices of `places`, sorted.
    public static func sorted(_ places: [Place]) -> [Int] {
        func key(_ place: Place) -> (Int, CGFloat, CGFloat) {
            let corner = place.turn.topLeft(of: place.rect), down = place.turn.down, right = place.turn.right
            return (place.page, corner.x * down.x + corner.y * down.y, corner.x * right.x + corner.y * right.y)
        }
        return places.indices.sorted { key(places[$0]) < key(places[$1]) }
    }

    /// The next of `count` after `current`, by one step forward or back. Without `wrapping`, nil
    /// past an end, so that the keyboard can go on to what follows.
    public static func step(_ count: Int, from current: Int?, by: Int, wrapping: Bool) -> Int? {
        guard count > 0 else { return nil }
        guard let current else { return by < 0 ? count - 1 : 0 }
        let next = current + by
        if wrapping { return ((next % count) + count) % count }
        return (0..<count).contains(next) ? next : nil
    }
}

/// What a PDF holds, counted before a changed copy of it is sent.
public struct PDFCounts: Equatable, Sendable {
    public var pages: Int
    /// The boxes of form fields.
    public var fields: Int
    /// Everything on the pages but the pop-up windows of comments.
    public var annotations: Int
    /// The document declares a form.
    public var hasForm: Bool
    public init(pages: Int, fields: Int, annotations: Int, hasForm: Bool) {
        self.pages = pages; self.fields = fields; self.annotations = annotations; self.hasForm = hasForm
    }

    /// Whether `written`, the file read again, lost nothing of this. A form without fields holds
    /// nothing, and need not be there again.
    public func allKept(in written: PDFCounts) -> Bool {
        written.pages >= pages && written.fields >= fields && written.annotations >= annotations
            && (!hasForm || fields == 0 || written.hasForm)
    }
}

public enum PDFForm {
    /// A form that only exists as XFA, which is not drawn from the pages: the web interface's rule
    /// (pdf.js `isPureXfa`). Such a file is only read.
    public static func isPureXFA(hasXFA: Bool, needsRendering: Bool, fields: Int) -> Bool {
        hasXFA && needsRendering && fields == 0
    }
}

/// The page a sealed view holds, asked before and after a picture of it is taken.
public struct PageOnScreen: Equatable, Sendable {
    public var view: ObjectIdentifier
    public var content: String
    public init(view: ObjectIdentifier, content: String) { self.view = view; self.content = content }

    /// The picture shows `wanted` only if the same view held it all the while.
    public static func pictureShows(_ wanted: String, before: PageOnScreen?, after: PageOnScreen?) -> Bool {
        before != nil && before == after && before?.content == wanted
    }
}
