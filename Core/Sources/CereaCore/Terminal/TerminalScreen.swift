import Foundation

/// What a terminal shows, built from the bytes a shell prints: the common part of VT100 and xterm.
///
/// Those bytes are not trusted. Nothing in them reaches the clipboard, the window's title or the
/// disk, and the only answers that go back are where the cursor is and what kind of terminal this
/// is. Sequences that carry text (titles, clipboard, device strings) are read over and dropped, and
/// nothing in them is kept.
public struct TerminalScreen: Sendable {
    public enum Color: Equatable, Sendable {
        case standard
        /// 0–15 the named colours, 16–231 a cube, 232–255 greys.
        case indexed(UInt8)
        case rgb(UInt8, UInt8, UInt8)
    }

    public struct Attributes: OptionSet, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let bold = Attributes(rawValue: 1)
        public static let dim = Attributes(rawValue: 2)
        public static let italic = Attributes(rawValue: 4)
        public static let underline = Attributes(rawValue: 8)
        public static let inverse = Attributes(rawValue: 16)
        public static let hidden = Attributes(rawValue: 32)
        public static let struck = Attributes(rawValue: 64)
    }

    public struct Style: Equatable, Sendable {
        public var foreground = Color.standard
        public var background = Color.standard
        public var attributes: Attributes = []
        public init() {}
    }

    public struct Cell: Equatable, Sendable {
        /// A character with what combines with it. Empty for the second half of a wide one.
        public var text: String
        /// 1, 2, or 0 for the second half of a wide one.
        public var width: Int
        public var style: Style
        public static let blank = Cell(text: " ", width: 1, style: Style())
        public init(text: String, width: Int, style: Style) {
            self.text = text; self.width = width; self.style = style
        }
    }

    public struct Line: Equatable, Sendable {
        public var cells: [Cell]
        /// The text goes on in the next line without a line break.
        public var wrapped = false
    }

    public static let historyLimit = 5000
    public static let columnLimit = 1000
    public static let rowLimit = 500

    public private(set) var columns: Int
    public private(set) var rows: Int
    public private(set) var lines: [Line]
    /// Lines that have left the top, the oldest first.
    private var past: [Line] = []
    private var pastStart = 0
    public private(set) var column = 0
    public private(set) var row = 0
    public private(set) var cursorShown = true
    public private(set) var alternate = false
    public private(set) var bracketedPaste = false
    public private(set) var applicationCursor = false
    public private(set) var applicationKeypad = false
    /// Lines that have left the history, so that a place counted before still finds its line.
    public private(set) var droppedLines = 0
    /// Another number after a reset: what was on screen is gone.
    public private(set) var resets = 0
    /// The most cells one `feed` may rewrite for commands that rewrite many, on top of its share
    /// for each byte. Ordinary output stays far below; a flood of such commands stops there.
    static let workBase = 4_000_000, workPerByte = 16
    private var budget = 0

    private var style = Style()
    private var top = 0
    private var bottom: Int
    private var autowrap = true
    private var origin = false
    private var insert = false
    private var newline = false
    /// The last column was written: the next character starts a new line first.
    private var pending = false
    private var tabs: Set<Int> = []
    private struct Saved: Sendable { var column = 0, row = 0; var style = Style(); var origin = false; var drawing = false }
    private var saved = Saved()
    private var primary: (lines: [Line], saved: Saved)?
    private var graphics = [false, false]
    private var charset = 0
    private var last: Unicode.Scalar?
    private var replies: [UInt8] = []

    // The reader.
    private enum State: Sendable { case ground, escape, escapeIntermediate, csi, csiIgnore, string(endsAtBell: Bool), stringEscape(endsAtBell: Bool) }
    private var state = State.ground
    private var parameters: [Int] = []
    private var subparameter: [Bool] = []
    private var digits: Int?
    private var prefix: UInt8 = 0
    private var intermediate: UInt8 = 0
    private var utf8: [UInt8] = []
    private var utf8Needed = 0

    public init(columns: Int = 80, rows: Int = 24) {
        self.columns = min(max(columns, 2), Self.columnLimit)
        self.rows = min(max(rows, 1), Self.rowLimit)
        bottom = self.rows - 1
        lines = []
        lines = (0..<self.rows).map { _ in blankLine() }
        tabs = Set(stride(from: 8, to: Self.columnLimit, by: 8))
    }

    // MARK: Reading

    public var historyCount: Int { past.count - pastStart }

    /// A line counted from the oldest one kept; the screen follows the history.
    public func line(_ index: Int) -> Line {
        if index < historyCount { return past[pastStart + index] }
        let screen = index - historyCount
        return screen >= 0 && screen < lines.count ? lines[screen] : Line(cells: [])
    }

    public var lineCount: Int { historyCount + rows }

    /// The text from one cell to another, both included, with breaks where lines ended.
    public func text(from start: (line: Int, column: Int), to end: (line: Int, column: Int)) -> String {
        var a = start, b = end
        if (b.line, b.column) < (a.line, a.column) { swap(&a, &b) }
        var out = ""
        // A place may be past the end: the screen got smaller, or its history was cleared.
        let firstLine = max(a.line, 0), lastLine = min(b.line, lineCount - 1)
        guard firstLine <= lastLine else { return "" }
        for index in firstLine...lastLine {
            let line = line(index)
            let first = index == a.line ? max(a.column, 0) : 0
            let limit = index == b.line ? min(b.column + 1, line.cells.count) : line.cells.count
            var part = first < limit ? line.cells[first..<limit].map(\.text).joined() : ""
            let goesOn = line.wrapped && index < b.line
            if !goesOn {
                while part.hasSuffix(" ") { part.removeLast() }
            }
            out += part
            if index < lastLine && !goesOn { out += "\n" }
        }
        return out
    }

    /// What to send the shell in answer to what it asked, once.
    public mutating func takeReplies() -> [UInt8] {
        defer { replies = [] }
        return replies
    }

    // MARK: Input from the user

    /// Pasted text as the shell expects it. Control characters are left out, so that nothing pasted
    /// can end the bracket or press keys.
    public func paste(_ text: String) -> [UInt8] {
        var out = String.UnicodeScalarView()
        var previous: Unicode.Scalar?
        for scalar in text.unicodeScalars {
            defer { previous = scalar }
            switch scalar.value {
            case 10: if previous?.value != 13 { out.append("\r") }
            case 9, 13: out.append(scalar)
            case 0..<32, 127..<160: continue
            default: out.append(scalar)
            }
        }
        let body = Array(String(out).utf8)
        return bracketedPaste ? Array("\u{1b}[200~".utf8) + body + Array("\u{1b}[201~".utf8) : body
    }

    // MARK: Size

    public mutating func resize(columns: Int, rows: Int) {
        let columns = min(max(columns, 2), Self.columnLimit), rows = min(max(rows, 1), Self.rowLimit)
        guard columns != self.columns || rows != self.rows else { return }
        let oldRows = self.rows
        self.columns = columns
        self.rows = rows
        func fit(_ line: inout Line) {
            if line.cells.count > columns {
                line.cells.removeLast(line.cells.count - columns)
                // Half of a wide character is none.
                if line.cells[columns - 1].width == 2 { line.cells[columns - 1] = .blank }
            } else if line.cells.count < columns {
                line.cells += Array(repeating: .blank, count: columns - line.cells.count)
            }
        }
        if rows < oldRows {
            var spare = oldRows - rows
            // The empty lines under the cursor go first, then lines leave at the top.
            while spare > 0, lines.count - 1 > row { lines.removeLast(); spare -= 1 }
            while spare > 0 {
                let gone = lines.removeFirst()
                if !alternate { remember(gone) }
                row = max(row - 1, 0)
                spare -= 1
            }
        } else {
            var more = rows - oldRows
            while more > 0, !alternate, historyCount > 0 {
                lines.insert(past.removeLast(), at: 0)
                row += 1
                more -= 1
            }
            lines += (0..<more).map { _ in blankLine() }
        }
        for i in lines.indices { fit(&lines[i]) }
        if var kept = primary {
            // As above, for the shell under a full-screen program: empty lines under its cursor
            // go first, then lines leave at the top, into the history.
            var spare = kept.lines.count - rows
            while spare > 0, kept.lines.count - 1 > kept.saved.row,
                  kept.lines[kept.lines.count - 1].cells.allSatisfy({ $0.text == " " }) {
                kept.lines.removeLast(); spare -= 1
            }
            while spare > 0 {
                remember(kept.lines.removeFirst())
                kept.saved.row = max(kept.saved.row - 1, 0)
                spare -= 1
            }
            while kept.lines.count < rows { kept.lines.append(blankLine()) }
            for i in kept.lines.indices { fit(&kept.lines[i]) }
            primary = kept
        }
        row = min(row, rows - 1)
        column = min(column, columns - 1)
        top = 0
        bottom = rows - 1
        pending = false
    }

    /// Everything as at the start; the history goes too.
    public mutating func reset() {
        let count = resets &+ 1, left = budget
        self = TerminalScreen(columns: columns, rows: rows)
        resets = count
        budget = left
    }

    // MARK: Writing

    public mutating func feed<Bytes: Sequence>(_ bytes: Bytes) where Bytes.Element == UInt8 {
        budget = Self.workBase + Self.workPerByte * bytes.underestimatedCount
        for byte in bytes { read(byte) }
    }

    private mutating func read(_ byte: UInt8) {
        // Inside a string only its end counts.
        if case .string(let bell) = state {
            if byte == 0x1b { state = .stringEscape(endsAtBell: bell) }
            else if byte == 0x18 || byte == 0x1a || (bell && byte == 0x07) { state = .ground }
            return
        }
        if case .stringEscape = state {
            state = .escape
            if byte == 0x5c { state = .ground; return }
            // Any other sequence ends the string and counts.
        }
        if utf8Needed > 0 {
            if byte & 0xc0 == 0x80 {
                utf8.append(byte)
                if utf8.count == utf8Needed {
                    let decoded = String(decoding: utf8, as: UTF8.self)
                    utf8Needed = 0
                    utf8 = []
                    for scalar in decoded.unicodeScalars { print(scalar) }
                }
                return
            }
            utf8Needed = 0
            utf8 = []
            print("\u{fffd}")
        }
        switch byte {
        case 0x1b: state = .escape; intermediate = 0; return
        case 0x18, 0x1a: state = .ground; return
        case 0x00..<0x20: control(byte); return
        case 0x7f: return
        default: break
        }
        switch state {
        case .ground:
            if byte < 0x80 { print(Unicode.Scalar(byte)) }
            else if byte & 0xe0 == 0xc0 { utf8 = [byte]; utf8Needed = 2 }
            else if byte & 0xf0 == 0xe0 { utf8 = [byte]; utf8Needed = 3 }
            else if byte & 0xf8 == 0xf0 { utf8 = [byte]; utf8Needed = 4 }
            else { print("\u{fffd}") }
        case .escape: escape(byte)
        case .escapeIntermediate:
            if byte < 0x30 { intermediate = byte; return }
            designate(byte)
            state = .ground
        case .csi: sequence(byte)
        case .csiIgnore: if byte >= 0x40 && byte < 0x7f { state = .ground }
        case .string, .stringEscape: break
        }
    }

    private mutating func control(_ byte: UInt8) {
        switch byte {
        case 0x08: if column > 0 { column -= 1 }; pending = false
        case 0x09: column = min(tabs.filter { $0 > column }.min() ?? columns - 1, columns - 1); pending = false
        case 0x0a, 0x0b, 0x0c: feedLine(); if newline { column = 0 }
        case 0x0d: column = 0; pending = false
        case 0x0e: charset = 1
        case 0x0f: charset = 0
        default: break
        }
    }

    private mutating func escape(_ byte: UInt8) {
        state = .ground
        switch byte {
        case 0x5b: // [
            state = .csi
            parameters = []; subparameter = []; digits = nil; prefix = 0; intermediate = 0
        case 0x5d: state = .string(endsAtBell: true) // ] title, clipboard and the like
        case 0x50, 0x58, 0x5e, 0x5f: state = .string(endsAtBell: false) // P X ^ _
        case 0x20..<0x30: intermediate = byte; state = .escapeIntermediate
        case 0x37: save() // 7
        case 0x38: restore() // 8
        case 0x44: feedLine() // D
        case 0x45: column = 0; feedLine() // E
        case 0x48: tabs.insert(column) // H
        case 0x4d: reverseLine() // M
        case 0x63: if afford(rows * columns) { reset() } // c
        case 0x3d: applicationKeypad = true
        case 0x3e: applicationKeypad = false
        default: break
        }
    }

    private mutating func designate(_ byte: UInt8) {
        if intermediate == 0x28 { graphics[0] = byte == 0x30 }
        else if intermediate == 0x29 { graphics[1] = byte == 0x30 }
        else if intermediate == 0x23 && byte == 0x38 && afford(rows * columns) {
            let cell = Cell(text: "E", width: 1, style: Style())
            lines = lines.map { _ in Line(cells: Array(repeating: cell, count: columns)) }
            column = 0; row = 0
        }
    }

    private mutating func sequence(_ byte: UInt8) {
        switch byte {
        case 0x30...0x39:
            digits = min((digits ?? 0) * 10 + Int(byte - 0x30), 65535)
        case 0x3a, 0x3b:
            if parameters.count < 32 { parameters.append(digits ?? 0); subparameter.append(byte == 0x3a) }
            digits = nil
        case 0x3c...0x3f:
            if parameters.isEmpty && digits == nil { prefix = byte } else { state = .csiIgnore }
        case 0x20..<0x30: intermediate = byte
        case 0x40..<0x7f:
            if parameters.count < 32 { parameters.append(digits ?? 0); subparameter.append(false) }
            state = .ground
            command(byte)
        default: state = .ground
        }
    }

    private func value(_ index: Int, _ otherwise: Int) -> Int {
        index < parameters.count && parameters[index] > 0 ? parameters[index] : otherwise
    }

    private mutating func command(_ final: UInt8) {
        if intermediate != 0 {
            if intermediate == 0x21 && final == 0x70 { softReset() }
            return
        }
        if prefix != 0 {
            if prefix == 0x3f {
                if final == 0x68 || final == 0x6c { for mode in parameters { privateMode(mode, final == 0x68) } }
                else if final == 0x6e && value(0, 0) == 6 { report("\u{1b}[?\(reportedRow);\(column + 1)R") }
                else if final == 0x4a { erase(screen: value(0, 0)) }
                else if final == 0x4b { erase(line: value(0, 0)) }
            }
            return
        }
        let n = value(0, 1)
        switch final {
        case 0x41: move(row: -n, stopAtMargin: true) // A
        case 0x42, 0x65: move(row: n, stopAtMargin: true) // B e
        case 0x43, 0x61: column = min(column + n, columns - 1); pending = false // C a
        case 0x44: column = max(column - n, 0); pending = false // D
        case 0x45: move(row: n, stopAtMargin: true); column = 0 // E
        case 0x46: move(row: -n, stopAtMargin: true); column = 0 // F
        case 0x47, 0x60: column = min(n, columns) - 1; pending = false // G `
        case 0x48, 0x66: place(row: n - 1, column: value(1, 1) - 1) // H f
        case 0x64: place(row: n - 1, column: column) // d
        case 0x49: // I
            for _ in 0..<min(n, columns) {
                let before = column
                control(0x09)
                if column == before { break }
            }
        case 0x5a: // Z
            for _ in 0..<min(n, columns) {
                let before = column
                column = tabs.filter { $0 < column }.max() ?? 0
                if column == before { break }
            }
        case 0x4a: erase(screen: value(0, 0)) // J
        case 0x4b: erase(line: value(0, 0)) // K
        case 0x4c: if row >= top && row <= bottom { scrollDown(from: row, n); column = 0 } // L
        case 0x4d: if row >= top && row <= bottom { scrollUp(from: row, n, keep: false); column = 0 } // M
        case 0x50: // P
            let count = min(n, columns - column)
            breakWide(row, column); breakWide(row, column + count)
            lines[row].cells.removeSubrange(column..<column + count)
            lines[row].cells += Array(repeating: erased, count: count)
            pending = false
        case 0x40: // @
            open(min(n, columns - column))
        case 0x58: // X
            let count = min(n, columns - column)
            breakWide(row, column); breakWide(row, column + count)
            for i in column..<column + count { lines[row].cells[i] = erased }
            pending = false
        case 0x53: scrollUp(from: top, n, keep: true) // S
        case 0x54: scrollDown(from: top, n) // T
        case 0x62: // b
            // A line's worth at most: no program needs a screenful from one command.
            if let last { let count = min(n, columns); if afford(count) { for _ in 0..<count { print(last) } } }
        case 0x63: if value(0, 0) == 0 { report("\u{1b}[?1;2c") } // c
        case 0x67: // g
            if value(0, 0) == 0 { tabs.remove(column) } else if value(0, 0) == 3 { tabs = [] }
        case 0x68, 0x6c: // h l
            for mode in parameters {
                if mode == 4 { insert = final == 0x68 } else if mode == 20 { newline = final == 0x68 }
            }
        case 0x6d: pen() // m
        case 0x6e: // n
            if value(0, 0) == 5 { report("\u{1b}[0n") }
            else if value(0, 0) == 6 { report("\u{1b}[\(reportedRow);\(column + 1)R") }
        case 0x72: // r
            let first = value(0, 1) - 1, end = min(value(1, rows), rows) - 1
            if first < end { top = first; bottom = end; place(row: 0, column: 0) }
        case 0x73: save() // s
        case 0x75: restore() // u
        default: break // window operations among them: nothing about the window is told or changed
        }
    }

    private var reportedRow: Int { (origin ? row - top : row) + 1 }

    private mutating func report(_ answer: String) {
        // A flood of questions gets no flood of answers.
        if replies.count < 256 { replies += Array(answer.utf8) }
    }

    private mutating func privateMode(_ mode: Int, _ on: Bool) {
        switch mode {
        case 1: applicationCursor = on
        case 6: origin = on; place(row: 0, column: 0)
        case 7: autowrap = on; pending = false
        case 25: cursorShown = on
        case 47, 1047: switchScreen(on)
        case 1048: if on { save() } else { restore() }
        case 1049:
            if on && !alternate { save(); switchScreen(true) }
            else if !on && alternate { switchScreen(false); restore() }
        case 2004: bracketedPaste = on
        default: break
        }
    }

    private mutating func switchScreen(_ on: Bool) {
        guard on != alternate, afford(rows * columns) else { return }
        alternate = on
        if on {
            primary = (lines, saved)
            lines = (0..<rows).map { _ in blankLine() }
        } else if let kept = primary {
            lines = kept.lines
            saved = kept.saved
            primary = nil
        }
        top = 0
        bottom = rows - 1
        pending = false
    }

    private mutating func softReset() {
        style = Style(); top = 0; bottom = rows - 1; origin = false; insert = false; autowrap = true
        cursorShown = true; applicationCursor = false; applicationKeypad = false; saved = Saved()
        graphics = [false, false]; charset = 0; pending = false
    }

    private mutating func save() {
        saved = Saved(column: column, row: row, style: style, origin: origin, drawing: graphics[charset])
    }

    private mutating func restore() {
        column = min(saved.column, columns - 1)
        row = min(saved.row, rows - 1)
        style = saved.style
        origin = saved.origin
        graphics[charset] = saved.drawing
        pending = false
    }

    private mutating func pen() {
        var i = 0
        while i < parameters.count {
            let p = parameters[i]
            switch p {
            case 0: style = Style()
            case 1: style.attributes.insert(.bold)
            case 2: style.attributes.insert(.dim)
            case 3: style.attributes.insert(.italic)
            case 4:
                // `4:0` turns it off; other kinds of line are one line here.
                if i < subparameter.count, subparameter[i], i + 1 < parameters.count {
                    if parameters[i + 1] == 0 { style.attributes.remove(.underline) } else { style.attributes.insert(.underline) }
                    i += 1
                } else { style.attributes.insert(.underline) }
            case 7: style.attributes.insert(.inverse)
            case 8: style.attributes.insert(.hidden)
            case 9: style.attributes.insert(.struck)
            case 21: style.attributes.insert(.underline)
            case 22: style.attributes.subtract([.bold, .dim])
            case 23: style.attributes.remove(.italic)
            case 24: style.attributes.remove(.underline)
            case 27: style.attributes.remove(.inverse)
            case 28: style.attributes.remove(.hidden)
            case 29: style.attributes.remove(.struck)
            case 30...37: style.foreground = .indexed(UInt8(p - 30))
            case 39: style.foreground = .standard
            case 40...47: style.background = .indexed(UInt8(p - 40))
            case 49: style.background = .standard
            case 90...97: style.foreground = .indexed(UInt8(p - 90 + 8))
            case 100...107: style.background = .indexed(UInt8(p - 100 + 8))
            case 38, 48, 58:
                // `38;5;n`, `38;2;r;g;b`, and with colons, where a colour space may sit before r.
                var colour: Color?
                let colons = i < subparameter.count && subparameter[i]
                if i + 2 < parameters.count, parameters[i + 1] == 5 {
                    colour = .indexed(UInt8(min(parameters[i + 2], 255)))
                    i += 2
                } else if i + 4 < parameters.count, parameters[i + 1] == 2 {
                    var first = i + 2
                    if colons, i + 5 < parameters.count, subparameter[i + 4] { first += 1 }
                    colour = .rgb(UInt8(min(parameters[first], 255)), UInt8(min(parameters[first + 1], 255)),
                                  UInt8(min(parameters[first + 2], 255)))
                    i = first + 2
                } else { i = parameters.count }
                if let colour, p == 38 { style.foreground = colour }
                if let colour, p == 48 { style.background = colour }
            default: break
            }
            i += 1
        }
    }

    // MARK: Cells

    /// What erasing leaves: blank in the current background.
    private var erased: Cell {
        var style = Style()
        style.background = self.style.background
        return Cell(text: " ", width: 1, style: style)
    }

    private func blankLine() -> Line { Line(cells: Array(repeating: erased, count: columns)) }

    private mutating func remember(_ line: Line) {
        past.append(line)
        if historyCount > Self.historyLimit { pastStart += 1; droppedLines += 1 }
        // Dropped in batches: one at a time would move the whole history at every line.
        if pastStart > 1000 { past.removeFirst(pastStart); pastStart = 0 }
    }

    /// Takes `cells` from the work left in this `feed`; false when there is not enough.
    private mutating func afford(_ cells: Int) -> Bool {
        guard budget >= cells else { return false }
        budget -= cells
        return true
    }

    private mutating func scrollUp(from first: Int, _ count: Int, keep: Bool) {
        // One line is what ordinary output asks for, and is never refused.
        if count > 1, !afford(min(count, bottom - first + 1) * columns) { return }
        for _ in 0..<min(count, bottom - first + 1) {
            let gone = lines.remove(at: first)
            if keep && first == 0 && !alternate { remember(gone) }
            lines.insert(blankLine(), at: bottom)
        }
        pending = false
    }

    private mutating func scrollDown(from first: Int, _ count: Int) {
        if count > 1, !afford(min(count, bottom - first + 1) * columns) { return }
        for _ in 0..<min(count, bottom - first + 1) {
            lines.remove(at: bottom)
            lines.insert(blankLine(), at: first)
        }
        pending = false
    }

    private mutating func feedLine() {
        pending = false
        if row == bottom { scrollUp(from: top, 1, keep: true) }
        else if row < rows - 1 { row += 1 }
    }

    private mutating func reverseLine() {
        pending = false
        if row == top { scrollDown(from: top, 1) }
        else if row > 0 { row -= 1 }
    }

    private mutating func move(row by: Int, stopAtMargin: Bool) {
        let lower = stopAtMargin && row >= top ? top : 0
        let upper = stopAtMargin && row <= bottom ? bottom : rows - 1
        row = min(max(row + by, lower), upper)
        pending = false
    }

    private mutating func place(row: Int, column: Int) {
        self.row = origin ? min(max(row + top, top), bottom) : min(max(row, 0), rows - 1)
        self.column = min(max(column, 0), columns - 1)
        pending = false
    }

    /// Before cells of a line are changed at `column`: a wide character cut in two goes.
    private mutating func breakWide(_ line: Int, _ column: Int) {
        guard column > 0, column < columns, lines[line].cells[column].width == 0 else { return }
        lines[line].cells[column - 1] = Cell(text: " ", width: 1, style: lines[line].cells[column - 1].style)
        lines[line].cells[column] = Cell(text: " ", width: 1, style: lines[line].cells[column].style)
    }

    private mutating func open(_ count: Int) {
        guard count > 0 else { return }
        breakWide(row, column)
        lines[row].cells.insert(contentsOf: Array(repeating: erased, count: count), at: column)
        lines[row].cells.removeLast(count)
        if lines[row].cells[columns - 1].width == 2 { lines[row].cells[columns - 1] = erased }
        pending = false
    }

    private mutating func erase(line mode: Int) {
        let range: Range<Int>
        switch mode {
        case 0: range = column..<columns; lines[row].wrapped = false
        case 1: range = 0..<column + 1
        case 2: range = 0..<columns; lines[row].wrapped = false
        default: return
        }
        breakWide(row, range.lowerBound); breakWide(row, range.upperBound)
        for i in range { lines[row].cells[i] = erased }
        pending = false
    }

    private mutating func erase(screen mode: Int) {
        if mode < 3, !afford(rows * columns) { return }
        switch mode {
        case 0:
            erase(line: 0)
            for i in (row + 1)..<max(rows, row + 1) { lines[i] = blankLine() }
        case 1:
            erase(line: 1)
            for i in 0..<row { lines[i] = blankLine() }
        case 2:
            for i in 0..<rows { lines[i] = blankLine() }
        case 3:
            droppedLines += historyCount
            past = []; pastStart = 0
        default: return
        }
        pending = false
    }

    private static let drawing: [Unicode.Scalar: Unicode.Scalar] = [
        "`": "◆", "a": "▒", "f": "°", "g": "±", "j": "┘", "k": "┐", "l": "┌", "m": "└", "n": "┼", "o": "⎺",
        "p": "⎻", "q": "─", "r": "⎼", "s": "⎽", "t": "├", "u": "┤", "v": "┴", "w": "┬", "x": "│", "y": "≤",
        "z": "≥", "{": "π", "|": "≠", "}": "£", "~": "·",
    ]

    private mutating func print(_ raw: Unicode.Scalar) {
        // Controls of the upper range are not text and not commands here.
        if raw.value >= 0x80 && raw.value < 0xa0 { return }
        let scalar = graphics[charset] ? Self.drawing[raw] ?? raw : raw
        let width = Self.width(scalar)
        if width == 0 { combine(scalar); return }
        last = raw
        if pending && autowrap {
            lines[row].wrapped = true
            column = 0
            feedLine()
        }
        pending = false
        if column + width > columns {
            // A wide character does not fit in the last column.
            if autowrap {
                lines[row].wrapped = true
                column = 0
                feedLine()
            } else {
                column = columns - width
            }
        }
        if insert { open(width) }
        breakWide(row, column); breakWide(row, column + width)
        lines[row].cells[column] = Cell(text: String(Character(scalar)), width: width, style: style)
        if width == 2 { lines[row].cells[column + 1] = Cell(text: "", width: 0, style: style) }
        if column + width >= columns {
            column = columns - 1
            pending = true
        } else {
            column += width
        }
    }

    private mutating func combine(_ scalar: Unicode.Scalar) {
        var at = pending ? column : column - 1
        guard at >= 0 else { return }
        if lines[row].cells[at].width == 0 && at > 0 { at -= 1 }
        // A cell does not grow without end.
        if lines[row].cells[at].text.unicodeScalars.count < 16 {
            lines[row].cells[at].text.unicodeScalars.append(scalar)
        }
    }

    // MARK: Widths

    private static let wide: [ClosedRange<UInt32>] = [
        0x1100...0x115f, 0x2329...0x232a, 0x2e80...0x303e, 0x3041...0x33ff, 0x3400...0x4dbf, 0x4e00...0x9fff,
        0xa000...0xa4cf, 0xa960...0xa97f, 0xac00...0xd7a3, 0xf900...0xfaff, 0xfe10...0xfe19, 0xfe30...0xfe6f,
        0xff00...0xff60, 0xffe0...0xffe6, 0x1f300...0x1f64f, 0x1f900...0x1f9ff, 0x20000...0x2fffd, 0x30000...0x3fffd,
    ]

    /// The columns a character takes: none for what combines with the one before.
    static func width(_ scalar: Unicode.Scalar) -> Int {
        let value = scalar.value
        if value < 0x300 { return 1 }
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .format: return 0
        default: break
        }
        if (0x1160...0x11ff).contains(value) { return 0 }
        if scalar.properties.isEmojiPresentation { return 2 }
        return wide.contains { $0.contains(value) } ? 2 : 1
    }
}
