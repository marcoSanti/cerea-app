import Foundation

/// The hunks of a before and after pair as the web interface's change review cuts them
/// (`diffHunks.ts`), so that the marks of Keep and Revert are the same on both.
public enum DiffHunks {
    static let context = 3
    /// Beyond this many cells a changed stretch is shown as all removed, then all added.
    static let maxCells = 1_000_000

    public struct Line: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case same, added, removed }
        public var kind: Kind
        public var text: String
        public var old: Int?
        public var new: Int?
        public init(kind: Kind, text: String, old: Int? = nil, new: Int? = nil) {
            self.kind = kind; self.text = text; self.old = old; self.new = new
        }
    }

    public struct Hunk: Equatable, Sendable, Identifiable {
        public var index: Int
        /// Names the hunk across reloads: a hash of its place and changed lines.
        public var key: String
        public var added: Int
        public var removed: Int
        /// The changed lines with up to three unchanged ones either side. No line is in two hunks.
        public var lines: [Line]
        public var id: Int { index }
    }

    /// Lines split at line feeds only (a carriage return stays with its line); a last newline does
    /// not make an empty line.
    static func split(_ text: String) -> [String] {
        var parts = text.utf8.split(separator: 10, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        if parts.count > 1, parts.last == "" { parts.removeLast() }
        return parts
    }

    static func align(_ old: String, _ new: String) -> [Line] {
        if old.isEmpty { return new.isEmpty ? [] : split(new).map { Line(kind: .added, text: $0) } }
        if new.isEmpty { return split(old).map { Line(kind: .removed, text: $0) } }
        let a = split(old), b = split(new)
        var start = 0
        while start < a.count, start < b.count, same(a[start], b[start]) { start += 1 }
        var endA = a.count, endB = b.count
        while endA > start, endB > start, same(a[endA - 1], b[endB - 1]) { endA -= 1; endB -= 1 }
        var out: [Line] = a[..<start].map { Line(kind: .same, text: $0) }
        let n = endA - start, m = endB - start
        if n > 0, m > 0, (n + 1) * (m + 1) <= maxCells {
            let width = m + 1
            var dp = [UInt32](repeating: 0, count: (n + 1) * width)
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    dp[i * width + j] = same(a[start + i], b[start + j])
                        ? dp[(i + 1) * width + j + 1] + 1 : max(dp[(i + 1) * width + j], dp[i * width + j + 1])
                }
            }
            var i = 0, j = 0
            while i < n, j < m {
                if same(a[start + i], b[start + j]) {
                    out.append(Line(kind: .same, text: a[start + i])); i += 1; j += 1
                } else if dp[(i + 1) * width + j] >= dp[i * width + j + 1] {
                    out.append(Line(kind: .removed, text: a[start + i])); i += 1
                } else {
                    out.append(Line(kind: .added, text: b[start + j])); j += 1
                }
            }
            while i < n { out.append(Line(kind: .removed, text: a[start + i])); i += 1 }
            while j < m { out.append(Line(kind: .added, text: b[start + j])); j += 1 }
        } else {
            out += a[start..<endA].map { Line(kind: .removed, text: $0) }
            out += b[start..<endB].map { Line(kind: .added, text: $0) }
        }
        out += a[endA...].map { Line(kind: .same, text: $0) }
        return out
    }

    /// By their bytes, as the web compares code units: two strings Swift calls equal may differ.
    private static func same(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }

    private static func blocks(_ lines: [Line]) -> [Range<Int>] {
        var out: [Range<Int>] = [], i = 0
        while i < lines.count {
            if lines[i].kind == .same { i += 1; continue }
            var j = i
            while j < lines.count, lines[j].kind != .same { j += 1 }
            out.append(i..<j)
            i = j
        }
        return out
    }

    public static func hunks(old: String, new: String) -> [Hunk] {
        var lines = align(old, new)
        var o = 0, n = 0
        for i in lines.indices {
            switch lines[i].kind {
            case .same: o += 1; n += 1; lines[i].old = o; lines[i].new = n
            case .added: n += 1; lines[i].new = n
            case .removed: o += 1; lines[i].old = o
            }
        }
        // Where the previous hunk's lines end.
        var shown = 0
        return blocks(lines).enumerated().map { index, block in
            let slice = lines[block]
            let adds = slice.filter { $0.kind == .added }, dels = slice.filter { $0.kind == .removed }
            let before = lines[max(0, block.lowerBound - context)..<block.lowerBound]
            // What is shown stops at another change, which its own hunk shows and reverts, and does not
            // repeat what the hunk above showed. The key is made as the web makes it, from `before`.
            var from = block.lowerBound, to = block.upperBound
            while from > max(shown, block.lowerBound - context), lines[from - 1].kind == .same { from -= 1 }
            while to < min(lines.count, block.upperBound + context), lines[to].kind == .same { to += 1 }
            shown = to
            let newFirst = adds.first?.new ?? before.last?.new ?? 0
            let oldFirst = dels.first?.old ?? before.last?.old ?? 0
            let changed = slice.map { ($0.kind == .added ? "+" : "-") + $0.text }.joined(separator: "\n")
            return Hunk(index: index, key: hash("\(oldFirst):\(newFirst)\u{0}\(changed)"),
                        added: adds.count, removed: dels.count, lines: Array(lines[from..<to]))
        }
    }

    /// The file with the hunks in `reverted` back to their old text.
    public static func applying(reverted: Set<Int>, old: String, new: String) -> String {
        if reverted.isEmpty { return new }
        let lines = align(old, new)
        let blocks = blocks(lines)
        if blocks.indices.allSatisfy(reverted.contains) { return old }
        var out: [String] = [], block = 0, i = 0
        while i < lines.count {
            if lines[i].kind == .same { out.append(lines[i].text); i += 1; continue }
            let end = blocks[block].upperBound, undo = reverted.contains(block)
            while i < end {
                if lines[i].kind == (undo ? .removed : .added) { out.append(lines[i].text) }
                i += 1
            }
            block += 1
        }
        if out.isEmpty { return "" }
        return out.joined(separator: "\n") + (new.utf8.last == 10 ? "\n" : "")
    }

    /// FNV-1a over code points, in base 36, as the web has it.
    static func hash(_ text: String) -> String {
        var h: UInt32 = 0x811c9dc5
        for scalar in text.unicodeScalars { h = (h ^ scalar.value) &* 0x01000193 }
        return String(h, radix: 36)
    }

    /// Of a before and after pair, to tell whether stored marks still describe the same change.
    public static func pairKey(old: String, new: String) -> String { hash("\(old)\u{0}\(new)") }

    /// The text "Ask about this" puts in the message box.
    public static func quote(path: String, from: Int, to: Int, text: String, note: String? = nil) -> String {
        let range = from == to ? "\(from)" : "\(from)-\(to)"
        var longest = 2, run = 0
        for c in text.unicodeScalars {
            run = c == "`" ? run + 1 : 0
            longest = max(longest, run)
        }
        let fence = String(repeating: "`", count: longest + 1)
        let head = "`\(path):\(range)`" + (note.map { " (\($0))" } ?? "")
        var body = text
        if body.unicodeScalars.last == "\n" { body.unicodeScalars.removeLast() }
        return "\(head)\n\(fence)\n\(body)\n\(fence)\n\n"
    }
}
