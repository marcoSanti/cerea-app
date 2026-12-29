/// What is selected on a terminal, both ends included. Lines are counted as `TerminalScreen.line`
/// counts them, so the selection is moved when the history drops lines.
public struct TerminalSelection: Sendable {
    public struct Place: Equatable, Sendable {
        public var line: Int
        public var column: Int
        public init(line: Int, column: Int) { self.line = line; self.column = column }
    }

    public private(set) var start: Place
    public var end: Place
    private var dropped: Int
    private var lineCount: Int
    private let resets: Int

    public init(from start: Place, to end: Place, on screen: TerminalScreen) {
        self.start = start
        self.end = end
        dropped = screen.droppedLines
        lineCount = screen.lineCount
        resets = screen.resets
    }

    /// Follows what happened to the screen since. False: what was selected is gone, or the screen
    /// got shorter, and the selection is to be cleared.
    public mutating func follow(_ screen: TerminalScreen) -> Bool {
        guard screen.resets == resets, screen.lineCount >= lineCount else { return false }
        let shift = screen.droppedLines - dropped
        dropped = screen.droppedLines
        lineCount = screen.lineCount
        guard shift > 0 else { return true }
        start.line -= shift
        end.line -= shift
        if start.line < 0 && end.line < 0 { return false }
        if start.line < 0 { start = Place(line: 0, column: 0) }
        if end.line < 0 { end = Place(line: 0, column: 0) }
        return true
    }

    /// The two ends, the earlier one first.
    public var ordered: (from: Place, to: Place) {
        (end.line, end.column) < (start.line, start.column) ? (end, start) : (start, end)
    }

    /// The cells of a line that are selected, on a screen `columns` wide.
    public func columns(of line: Int, width: Int) -> Range<Int>? {
        let (a, b) = ordered
        guard line >= a.line, line <= b.line else { return nil }
        let from = line == a.line ? a.column : 0, to = line == b.line ? b.column + 1 : width
        return from < to ? from..<to : nil
    }

    public func text(on screen: TerminalScreen) -> String {
        let (a, b) = ordered
        return screen.text(from: (a.line, a.column), to: (b.line, b.column))
    }
}
