import Foundation

/// The blocks of a chat answer: `$$` and `\[` maths on lines of their own are blocks. Inline styling
/// and maths are left in the text for the view.
public enum MarkdownBlock: Equatable, Sendable {
    case paragraph(String)
    case heading(Int, String)
    case bullet(marker: String, text: String, depth: Int)
    case quote(String)
    case code(language: String, text: String)
    case math(String)
    case table([[String]])
    case rule

    /// Whether the text ends inside a code block that is not closed yet.
    public static func endsInCode(_ text: String) -> Bool { scan(text).openCode }

    /// A line that starts a formula of its own: the whole of it when it closes there, else what
    /// comes after the opening mark and what closes it.
    static func mathOpens(_ line: String) -> (first: String, close: String, whole: String?)? {
        for (open, close) in [("$$", "$$"), ("\\[", "\\]")] where line.hasPrefix(open) {
            let rest = String(line.dropFirst(2))
            guard let found = rest.range(of: close) else { return (rest, close, nil) }
            // Words after it: the line is text with a formula in it.
            guard found.upperBound == rest.endIndex else { return nil }
            return (rest, close, String(rest[..<found.lowerBound]))
        }
        return nil
    }

    public static func parse(_ text: String) -> [MarkdownBlock] { scan(text).blocks }

    /// Where the next line is that ends a formula, and what stands between: read once from the end,
    /// so that many openings without an end stay linear.
    private struct Ahead {
        private var dollar: [Int], bracket: [Int], fence: [Int], blank: [Int]
        private let lastWritten: Int

        init(_ lines: [String]) {
            let none = lines.count
            dollar = Array(repeating: none, count: none + 1)
            (bracket, fence, blank) = (dollar, dollar, dollar)
            var last = -1
            for i in stride(from: none - 1, through: 0, by: -1) {
                let line = lines[i]
                dollar[i] = MarkdownBlock.mark("$$", in: line) != nil ? i : dollar[i + 1]
                bracket[i] = MarkdownBlock.mark("\\]", in: line) != nil ? i : bracket[i + 1]
                fence[i] = line.hasPrefix("```") ? i : fence[i + 1]
                blank[i] = line.isEmpty ? i : blank[i + 1]
                if last < 0, !line.isEmpty { last = i }
            }
            lastWritten = last
        }

        /// The line that ends the formula opened on line `i`. Words that follow the opening, or a
        /// formula of its own, show that it has none.
        func end(of i: Int, close: String, bare: Bool, lines: [String]) -> Int? {
            let from = i + 1
            let found = close == "$$" ? dollar[from] : bracket[from]
            guard found < lines.count else { return nil }
            let line = lines[found], open = close == "$$" ? "$$" : "\\["
            // A code fence between the two ends the search, but for a block with both marks on their own.
            if fence[from] < found, !bare || line != close { return nil }
            if line.hasPrefix(open), line.dropFirst(2).range(of: close) != nil { return nil }
            // Across an empty line only a mark that plainly closes a block counts.
            if blank[from] < found, !bare || !line.hasSuffix(close) { return nil }
            return found
        }

        /// A formula without an end may still be written; one followed by other blocks is not one.
        func mayStillEnd(_ i: Int) -> Bool { fence[i + 1] == dollar.count - 1 && blank[i + 1] >= lastWritten }
    }

    /// Where `close` stands in a line, not escaped.
    static func mark(_ close: String, in line: String) -> Range<String.Index>? {
        var from = line.startIndex
        while let found = line.range(of: close, options: .literal, range: from..<line.endIndex) {
            var slashes = 0, i = found.lowerBound
            while i > line.startIndex, line[line.index(before: i)] == "\\" { slashes += 1; i = line.index(before: i) }
            if slashes % 2 == 0 { return found }
            from = line.index(after: found.lowerBound)
        }
        return nil
    }

    static func scan(_ text: String) -> (blocks: [MarkdownBlock], openCode: Bool) {
        var out: [MarkdownBlock] = []
        var para: [String] = []
        var code: [String]? = nil
        var lang = ""
        var table: [String] = []
        func flush() { if !para.isEmpty { out.append(.paragraph(para.joined(separator: "\n"))); para = [] } }
        func flushTable() {
            guard !table.isEmpty else { return }
            let rows = table.filter { $0.range(of: #"^\|?[\s:|-]+\|?$"#, options: .regularExpression) == nil }
                .map { r -> [String] in
                    // A bar inside a formula does not end a cell.
                    let spans = MathSpans.extract(r)
                    var cells = spans.text.split(separator: "|", omittingEmptySubsequences: false).map { part in
                        MathSpans.restore(part.trimmingCharacters(in: .whitespaces)) {
                            spans.found.indices.contains($0) ? spans.found[$0].raw : nil
                        }
                    }
                    if cells.first == "" { cells.removeFirst() }
                    if cells.last == "" { cells.removeLast() }
                    return cells
                }
            out.append(.table(rows)); table = []
        }
        var lines = text.components(separatedBy: "\n")
        var trimmed = lines.map { $0.trimmingCharacters(in: .whitespaces) }
        var ahead: Ahead?
        var i = 0
        while i < lines.count {
            let raw = lines[i], line = trimmed[i]
            if line.hasPrefix("```") {
                if let c = code { out.append(.code(language: lang, text: c.joined(separator: "\n"))); code = nil }
                else { flush(); flushTable(); code = []; lang = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces) }
                i += 1
                continue
            }
            if code != nil { code!.append(raw); i += 1; continue }
            if let opened = mathOpens(line) {
                if let whole = opened.whole {
                    flush(); flushTable()
                    out.append(.math(whole.trimmingCharacters(in: .whitespaces)))
                    i += 1
                    continue
                }
                let read = ahead ?? Ahead(trimmed)
                ahead = read
                var formula = opened.first.isEmpty ? [] : [opened.first]
                func add() {
                    flush(); flushTable()
                    out.append(.math(formula.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)))
                }
                if let end = read.end(of: i, close: opened.close, bare: opened.first.isEmpty, lines: trimmed),
                   let found = mark(opened.close, in: trimmed[end]) {
                    formula += lines[(i + 1)..<end]
                    let last = String(trimmed[end][..<found.lowerBound])
                    if !last.isEmpty { formula.append(last) }
                    add()
                    // Words after the closing mark are text.
                    let rest = trimmed[end][found.upperBound...].trimmingCharacters(in: .whitespaces)
                    i = rest.isEmpty ? end + 1 : end
                    if !rest.isEmpty { (lines[end], trimmed[end]) = (rest, rest) }
                    continue
                }
                if read.mayStillEnd(i) {
                    formula += lines[(i + 1)...]
                    add()
                    break
                }
                // It was not a formula: the line is text like any other.
            }
            i += 1
            if line.hasPrefix("|") && line.dropFirst().contains("|") { flush(); table.append(line); continue }
            flushTable()
            if line.isEmpty { flush(); continue }
            if let m = line.range(of: #"^#{1,6} "#, options: .regularExpression) {
                flush()
                out.append(.heading(line[m].count - 1, String(line[m.upperBound...])))
                continue
            }
            if line.range(of: #"^(-{3,}|\*{3,}|_{3,})$"#, options: .regularExpression) != nil { flush(); out.append(.rule); continue }
            if let m = raw.range(of: #"^\s*([-*•]|\d+[.)]) "#, options: .regularExpression) {
                flush()
                let lead = raw[m]
                let depth = lead.prefix { $0 == " " || $0 == "\t" }.count / 2
                let marker = lead.trimmingCharacters(in: .whitespaces)
                out.append(.bullet(marker: marker.first!.isNumber ? marker : "•", text: String(raw[m.upperBound...]), depth: depth))
                continue
            }
            if line.hasPrefix(">") { flush(); out.append(.quote(String(line.dropFirst(1)).trimmingCharacters(in: .whitespaces))); continue }
            para.append(raw)
        }
        // Unfinished blocks while streaming.
        if let c = code { out.append(.code(language: lang, text: c.joined(separator: "\n"))) }
        flushTable(); flush()
        return (out, code != nil)
    }
}
