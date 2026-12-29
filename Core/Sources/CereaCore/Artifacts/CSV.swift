import Foundation

/// CSV as the web's `src/lib/utils/csv.ts` reads and writes it, for `table` artifacts and files.
public struct CSVTable: Equatable, Sendable {
    public var header: [String]
    /// Each as wide as the header.
    public var rows: [[String]]
    public init(header: [String], rows: [[String]]) { self.header = header; self.rows = rows }

    /// Rows shown before the rest is left to the file.
    public static let shownLimit = 5000

    /// Every record. Never fails: a quote that is not closed keeps what is there.
    /// `separator` a tab: tab-separated values, where a quote is text.
    public static func records(_ text: String, separator: Unicode.Scalar = ",") -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = String.UnicodeScalarView()
        var inQuotes = false, content = false
        let scalars = Array(text.unicodeScalars)
        var i = scalars.first == "\u{FEFF}" ? 1 : 0
        func endField() { row.append(String(field)); field = String.UnicodeScalarView() }
        func endRow() {
            endField()
            // A line with nothing at all is skipped; `,,` is data.
            if content { rows.append(row) }
            row = []; content = false
        }
        while i < scalars.count {
            let c = scalars[i]
            if inQuotes {
                if c != "\"" { field.append(c); i += 1 }
                else if i + 1 < scalars.count, scalars[i + 1] == "\"" { field.append("\""); i += 2 }
                else { inQuotes = false; i += 1 }
                continue
            }
            if c == separator { content = true; endField(); i += 1; continue }
            switch c {
            case "\"" where separator == ",":
                // Only at the start of a field; elsewhere it is text.
                if field.isEmpty { inQuotes = true; content = true } else { field.append(c) }
                i += 1
            case "\r", "\n":
                endRow()
                i += c == "\r" && i + 1 < scalars.count && scalars[i + 1] == "\n" ? 2 : 1
            default:
                if !c.properties.isWhitespace { content = true }
                field.append(c); i += 1
            }
        }
        endRow()
        return rows
    }

    /// Nil when there is nothing for a grid; the text is then shown as it is.
    public static func parse(_ text: String, separator: Unicode.Scalar = ",") -> CSVTable? {
        let rows = records(text, separator: separator)
        guard let header = rows.first, !header.isEmpty else { return nil }
        let width = header.count
        return CSVTable(header: header, rows: rows.dropFirst().map { row in
            row.count == width ? row
                : row.count < width ? row + Array(repeating: "", count: width - row.count) : Array(row.prefix(width))
        })
    }

    /// Quotes only where needed, lines ending in LF.
    public func text() -> String {
        func field(_ value: String) -> String {
            let needs = value.unicodeScalars.contains { $0 == "," || $0 == "\"" || $0 == "\r" || $0 == "\n" }
                || value != value.trimmingCharacters(in: .whitespacesAndNewlines)
            return needs ? "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : value
        }
        return ([header] + rows).map { $0.map(field).joined(separator: ",") }.joined(separator: "\n") + "\n"
    }

    /// By number when both are numbers, else by the user's language with numbers in order; empty last.
    public static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let x = a.trimmingCharacters(in: .whitespacesAndNewlines), y = b.trimmingCharacters(in: .whitespacesAndNewlines)
        if x.isEmpty || y.isEmpty { return x.isEmpty == y.isEmpty ? .orderedSame : x.isEmpty ? .orderedDescending : .orderedAscending }
        if let m = Double(x), let n = Double(y), m.isFinite, n.isFinite {
            return m == n ? .orderedSame : m < n ? .orderedAscending : .orderedDescending
        }
        return a.compare(b, options: [.numeric, .caseInsensitive, .diacriticInsensitive], range: nil, locale: .current)
    }

    /// The places of the rows to show, in order: those with the filter's text in a cell, sorted by
    /// `column` (nil: as they are).
    public func shown(filter: String, column: Int?, ascending: Bool) -> [Int] {
        let wanted = filter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var places = rows.indices.filter { i in wanted.isEmpty || rows[i].contains { $0.lowercased().contains(wanted) } }
        guard let column, column >= 0, column < header.count else { return places }
        places.sort { a, b in
            let result = Self.compare(rows[a][column], rows[b][column])
            if result == .orderedSame { return a < b }
            return (result == .orderedAscending) == ascending
        }
        return places
    }
}
