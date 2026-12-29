import Foundation

/// A table of a Markdown document, to be edited as a grid. Writing it back keeps every line whose
/// cells did not change exactly as it was.
public struct MarkdownTable: Equatable, Sendable {
    /// Where it stands in the text, UTF-16, without its last line end.
    public var location: Int
    public var length: Int
    /// The header first, then the rows; the delimiter row is not among them.
    public var cells: [[String]]
    private var lines: [String]
    private var indent: String

    public var columns: Int { cells.first?.count ?? 0 }
    /// The table as it is written.
    public var source: String { lines.joined(separator: "\n") }

    /// The table the cursor stands in.
    public static func at(_ location: Int, in text: String) -> MarkdownTable? {
        let string = text as NSString
        guard location >= 0, location <= string.length else { return nil }
        // Each line with where it starts, and whether it is inside a block of code.
        var rows: [(start: Int, text: String, code: Bool)] = []
        var start = 0, fenced = false
        for line in string.components(separatedBy: "\n") {
            let fence = line.drop { $0 == " " }.hasPrefix("```")
            rows.append((start, line, fenced || fence))
            if fence { fenced.toggle() }
            start += (line as NSString).length + 1
        }
        guard let here = rows.lastIndex(where: { $0.start <= location }) else { return nil }
        func row(_ i: Int) -> Bool { rows.indices.contains(i) && !rows[i].code && rows[i].text.contains("|") }
        guard row(here) else { return nil }
        var first = here, last = here
        while row(first - 1) { first -= 1 }
        while row(last + 1) { last += 1 }
        // The header is the line before the delimiter row.
        guard let delimiter = (first...last).first(where: { $0 > first && isDelimiter(rows[$0].text) }),
              here >= delimiter - 1 else { return nil }
        first = delimiter - 1
        var lines = (first...last).map { rows[$0].text }
        let header = split(lines[0])
        guard !header.isEmpty, split(lines[1]).count == header.count else { return nil }
        var cells = [header]
        for line in lines.dropFirst(2) {
            var row = split(line)
            while row.count < header.count { row.append("") }
            cells.append(row)
        }
        // A last line's carriage return stays outside, with its line feed.
        var length = rows[last].start + (rows[last].text as NSString).length - rows[first].start
        if lines[lines.count - 1].hasSuffix("\r") {
            lines[lines.count - 1].removeLast()
            length -= 1
        }
        let indent = String(lines[0].prefix { $0 == " " })
        return MarkdownTable(location: rows[first].start, length: length, cells: cells, lines: lines, indent: indent)
    }

    private static func isDelimiter(_ line: String) -> Bool {
        let cells = split(line)
        return !cells.isEmpty && cells.allSatisfy { $0.range(of: #"^:?-+:?$"#, options: .regularExpression) != nil }
    }

    /// The cells of a line, unescaped. A pipe after a backslash is a letter of its cell.
    static func split(_ line: String) -> [String] {
        var text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("|") { text.removeFirst() }
        var cells: [String] = [], cell = "", escaped = false
        for character in text {
            if escaped {
                if character != "|" { cell.append("\\") }
                cell.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "|" {
                cells.append(cell)
                cell = ""
            } else {
                cell.append(character)
            }
        }
        if escaped { cell.append("\\") }
        // What follows the last pipe is a cell only when something is there.
        if !cell.trimmingCharacters(in: .whitespaces).isEmpty || cells.isEmpty { cells.append(cell) }
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private func line(_ cells: [String]) -> String {
        indent + "| " + cells.map { $0.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "|", with: "\\|") }
            .joined(separator: " | ") + " |"
    }

    /// The table with these cells, or nil when nothing changed. `from[i]`: which column of the old
    /// table column `i` was, nil for a new one.
    public func rewritten(_ new: [[String]], from: [Int?]? = nil) -> String? {
        let count = new.first?.count ?? 0
        guard count > 0, !new.isEmpty else { return nil }
        let origin = from ?? (0..<count).map { $0 < columns ? $0 : nil }
        let sameShape = count == columns && origin == (0..<columns).map { $0 }
        if sameShape && new == cells { return nil }
        let ending = lines.first?.hasSuffix("\r") == true ? "\r" : ""
        func kept(_ index: Int) -> String {
            let source = lines[index == 0 ? 0 : index + 1]
            return source.hasSuffix("\r") ? String(source.dropLast()) : source
        }
        var out: [String] = []
        for (index, row) in new.enumerated() {
            // A row that is as it was, wherever it now stands, keeps its line.
            if sameShape, let old = cells.indices.first(where: { cells[$0] == row && ($0 == 0) == (index == 0) }) {
                out.append(kept(old))
            } else {
                out.append(line(row))
            }
        }
        let old = Self.split(lines[1])
        let delimiter = sameShape ? (lines[1].hasSuffix("\r") ? String(lines[1].dropLast()) : lines[1])
            : line(origin.map { $0.flatMap { old.indices.contains($0) ? old[$0] : nil } ?? "---" })
        out.insert(delimiter, at: 1)
        return out.joined(separator: ending + "\n")
    }
}
