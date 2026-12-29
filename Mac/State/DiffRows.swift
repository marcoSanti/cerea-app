import CereaCore
import Foundation

/// The Changes panel as one flat list, so that only the lines in sight are built.
enum DiffRow: Identifiable, Equatable {
    case file(AgentFileChange, open: Bool)
    /// Why the texts of a file are not shown.
    case hidden(path: String, AgentFileChange.Hidden)
    /// Between two hunks, and before the first one when it does not start at line 1.
    case gap(path: String, hunk: Int)
    case line(path: String, hunk: Int, index: Int, AgentHunk.Line)

    var id: String {
        switch self {
        case .file(let file, _): "f/" + file.path
        case .hidden(let path, _): "h/" + path
        case .gap(let path, let hunk): "g/\(hunk)/" + path
        case .line(let path, let hunk, let index, _): "l/\(hunk)/\(index)/" + path
        }
    }

    /// Without its lines: a row is compared often, and a file holds thousands.
    static func == (a: DiffRow, b: DiffRow) -> Bool {
        switch (a, b) {
        case (.file(let x, let p), .file(let y, let q)):
            x.path == y.path && x.kind == y.kind && x.added == y.added && x.removed == y.removed && p == q
        case (.hidden(let x, let p), .hidden(let y, let q)): x == y && p == q
        case (.gap(let x, let p), .gap(let y, let q)): x == y && p == q
        case (.line(let x, let h, let i, let l), .line(let y, let k, let j, let m)):
            x == y && h == k && i == j && l == m
        default: false
        }
    }
}

enum DiffRows {
    /// Changes of no more lines than this open by themselves.
    static let openLines = 400
    /// What is drawn of one line: a minified file is one line of the whole file.
    static let lineLimit = 2000

    static func lines(_ file: AgentFileChange) -> Int { file.hunks.reduce(0) { $0 + $1.lines.count } }

    /// Small changes are read at once; of large ones, the files the user opens.
    static func startsOpen(_ files: [AgentFileChange]) -> Set<String> {
        var out: Set<String> = []
        var total = 0
        for file in files {
            total += lines(file)
            if total > openLines { break }
            out.insert(file.path)
        }
        return out
    }

    static func make(_ files: [AgentFileChange], isOpen: (String) -> Bool) -> [DiffRow] {
        var rows: [DiffRow] = []
        for file in files {
            let open = isOpen(file.path)
            rows.append(.file(file, open: open))
            guard open else { continue }
            if let why = file.hidden {
                rows.append(.hidden(path: file.path, why))
                continue
            }
            for (h, hunk) in file.hunks.enumerated() {
                let first = hunk.lines.first
                if h > 0 || (first?.new ?? first?.old ?? 1) > 1 { rows.append(.gap(path: file.path, hunk: h)) }
                for (i, line) in hunk.lines.enumerated() {
                    rows.append(.line(path: file.path, hunk: h, index: i, line))
                }
            }
        }
        return rows
    }

    static func shown(_ text: String) -> String {
        guard text.utf16.count > lineLimit else { return text }
        return String(text.prefix(lineLimit)) + "…"
    }

    /// The language a file is coloured as, from its name.
    static func language(_ path: String) -> String {
        let name = (path as NSString).lastPathComponent.lowercased()
        if name == "dockerfile" || name == "makefile" { return name }
        return (name as NSString).pathExtension
    }

    /// Digits of the largest line number, for the width of its column.
    static func digits(_ files: [AgentFileChange]) -> Int {
        var largest = 0
        for file in files {
            for hunk in file.hunks {
                if let line = hunk.lines.last { largest = max(largest, line.old ?? 0, line.new ?? 0) }
                // The last line of a hunk may be on one side only.
                for line in hunk.lines.suffix(8) { largest = max(largest, line.old ?? 0, line.new ?? 0) }
            }
        }
        return max(2, String(largest).count)
    }
}
