import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// The marks on a picture of a page, as the web interface's `ScreenshotAnnotationModal`: drawings,
/// and numbered notes whose words travel as text beside the picture. All in the picture's pixels,
/// from its top left.
public struct ImageMarks: Equatable, Sendable {
    public enum Tool: String, CaseIterable, Sendable { case comment, arrow, pen, rect }

    public struct Shape: Equatable, Sendable {
        public var tool: Tool
        /// 0xRRGGBB.
        public var color: Int
        public var points: [CGPoint]
        public init(tool: Tool, color: Int, points: [CGPoint]) { self.tool = tool; self.color = color; self.points = points }
    }

    /// A note at a point (no size) or about a region.
    public struct Note: Equatable, Sendable, Identifiable {
        public var id: Int
        public var rect: CGRect
        public var text: String
    }

    public static let colors = [0xEF4444, 0xF59E0B, 0x3B82F6, 0x22C55E]
    /// Notes keep one colour of their own, so that they read as notes and not as drawings.
    public static let noteColor = 0x3B82F6

    public let size: CGSize
    public private(set) var shapes: [Shape] = []
    public private(set) var notes: [Note] = []
    private var numbers = 0

    public init(size: CGSize) { self.size = size }

    public var isEmpty: Bool { shapes.isEmpty && notes.isEmpty }
    public var canUndo: Bool { !shapes.isEmpty }

    /// Grows with the picture, so that marks can be read on a small one and on a large one.
    public var strokeWidth: CGFloat { max(3, (max(size.width, size.height) / 350).rounded()) }
    public var badgeRadius: CGFloat { max(11, strokeWidth * 2.8) }
    public var badgeHalo: CGFloat { max(2, strokeWidth * 0.6) }

    /// Where a note's number is drawn: its point, kept inside the picture.
    public func badgeCentre(_ rect: CGRect) -> CGPoint {
        let margin = badgeRadius + badgeHalo / 2
        return CGPoint(x: min(max(rect.minX, margin), max(size.width - margin, margin)),
                       y: min(max(rect.minY, margin), max(size.height - margin, margin)))
    }

    /// The topmost note whose number is at `point`. `scale`: screen points for one pixel, so that a
    /// small number can still be hit.
    public func note(at point: CGPoint, scale: CGFloat) -> Int? {
        let radius = max(badgeRadius * 1.4, scale > 0 ? 14 / scale : 0)
        return notes.last { hypot(point.x - badgeCentre($0.rect).x, point.y - badgeCentre($0.rect).y) <= radius }?.id
    }

    public func clamped(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(max(point.x, 0), size.width), y: min(max(point.y, 0), size.height))
    }

    public static func region(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    /// The end of a drag with a drawing tool. A pen's tap leaves a dot; an arrow or a rectangle of
    /// no size is nothing.
    public mutating func add(_ shape: Shape) {
        guard shape.tool != .comment, let first = shape.points.first, let last = shape.points.last else { return }
        let moved = shape.points.count > 1 && hypot(last.x - first.x, last.y - first.y) >= strokeWidth
        if shape.tool == .pen || moved { shapes.append(shape) }
    }

    /// The end of a drag with the comment tool: a click is a point, a drag a region. Returns the
    /// new note's id, for its words.
    public mutating func addNote(from: CGPoint, to: CGPoint) -> Int {
        var rect = Self.region(from, to)
        if hypot(rect.width, rect.height) < strokeWidth { rect = CGRect(origin: from, size: .zero) }
        numbers += 1
        notes.append(Note(id: numbers, rect: rect, text: ""))
        return numbers
    }

    public mutating func write(_ text: String, note id: Int) {
        if let at = notes.firstIndex(where: { $0.id == id }) { notes[at].text = text }
    }

    public mutating func delete(note id: Int) { notes.removeAll { $0.id == id } }
    /// A note left without words is no note.
    public mutating func leave(note id: Int) {
        if notes.first(where: { $0.id == id })?.text.allSatisfy(\.isWhitespace) == true { delete(note: id) }
    }
    public mutating func undo() { _ = shapes.popLast() }
    public mutating func clear() { shapes = []; notes = [] }

    /// Before the picture is made: notes without words go, and the numbers close up.
    public mutating func finish() {
        notes.removeAll { $0.text.allSatisfy(\.isWhitespace) }
    }

    /// The text that goes into the message box, numbered as the marks in the picture. `subject`
    /// names the picture, as `"Title" (v2)`. In English, as the web writes it.
    public func text(subject: String?) -> String? {
        let cleaned = notes.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return nil }
        let head = subject.map { "\($0) screenshot with numbered marks:" } ?? "Screenshot with numbered marks:"
        // Further lines of a note are indented, so that the numbers stay easy to find.
        let lines = cleaned.enumerated().map { number, note in
            let parts = note.split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return "\(number + 1). \(parts.joined(separator: "\n   "))"
        }
        return ([head] + lines).joined(separator: "\n")
    }

    /// The name of the picture's file.
    public static func fileName(identifier: String, version: Int) -> String {
        let allowed = identifier.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") ? $0 : "-" }
        var slug = ""
        for character in allowed where !(character == "-" && slug.last == "-") { slug.append(character) }
        return "\(slug.isEmpty ? "artifact" : slug)-v\(version)-screenshot.png"
    }

    /// The message box's words with the notes after them.
    public static func joined(draft: String, notes: String) -> String {
        draft.allSatisfy(\.isWhitespace) ? notes : draft + "\n\n" + notes
    }
}
