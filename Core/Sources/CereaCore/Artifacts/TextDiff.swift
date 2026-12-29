import Foundation

/// What changed between two versions of a text: by line for code, as the web's `artifactDiff.ts`, and
/// by word inside the changed lines for a document. Bounded: beyond the limits a changed stretch is
/// given as all removed and all added.
public struct TextDiff: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case same, added, removed }
    public struct Piece: Equatable, Sendable {
        public var kind: Kind
        public var text: String
        public init(_ kind: Kind, _ text: String) { self.kind = kind; self.text = text }
    }

    /// By line: each piece is one line. By word: runs that join into the two texts.
    public var pieces: [Piece]
    /// Lines, or words.
    public var added = 0
    public var removed = 0

    /// Longer texts are not compared.
    public static let limit = 1_000_000
    private static let cells = 1_000_000

    public static func lines(_ old: String, _ new: String) -> TextDiff {
        var out = TextDiff(pieces: align(split(old), split(new)))
        for piece in out.pieces {
            if piece.kind == .added { out.added += 1 }
            if piece.kind == .removed { out.removed += 1 }
        }
        return out
    }

    public static func words(_ old: String, _ new: String) -> TextDiff {
        var out = TextDiff(pieces: [])
        var gone: [String] = [], come: [String] = []
        func push(_ kind: Kind, _ text: String) {
            if kind == .added { out.added += text.split(whereSeparator: \.isWhitespace).count }
            if kind == .removed { out.removed += text.split(whereSeparator: \.isWhitespace).count }
            if let last = out.pieces.indices.last, out.pieces[last].kind == kind { out.pieces[last].text += text }
            else if !text.isEmpty { out.pieces.append(Piece(kind, text)) }
        }
        func flush() {
            if gone.isEmpty || come.isEmpty {
                if !gone.isEmpty { push(.removed, gone.joined()) }
                if !come.isEmpty { push(.added, come.joined()) }
            } else {
                for piece in align(tokens(gone.joined()), tokens(come.joined())) { push(piece.kind, piece.text) }
            }
            gone = []
            come = []
        }
        // The line ends stay with their lines, so that the pieces join into the texts again.
        for piece in align(terminated(old), terminated(new)) {
            switch piece.kind {
            case .removed: gone.append(piece.text)
            case .added: come.append(piece.text)
            case .same: flush(); push(.same, piece.text)
            }
        }
        flush()
        return out
    }

    private static func split(_ text: String) -> [String] {
        // A trailing newline is presentation, not content.
        // By scalar: "\r\n" is one character, and its "\r" is presentation too.
        var lines = text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false)
            .map { String(Substring($0.last == "\r" ? $0.dropLast() : $0)) }
        if lines.count > 1 && lines.last == "" { lines.removeLast() }
        return lines
    }

    private static func terminated(_ text: String) -> [String] {
        var out: [String] = [], line = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            line.append(scalar)
            if scalar == "\n" {
                out.append(String(line))
                line = String.UnicodeScalarView()
            }
        }
        if !line.isEmpty { out.append(String(line)) }
        return out
    }

    /// Words, stretches of white space, and every other character by itself.
    static func tokens(_ text: String) -> [String] {
        var out: [String] = [], current = "", spaces = false
        func end() {
            if !current.isEmpty { out.append(current) }
            current = ""
        }
        for character in text {
            if character.isLetter || character.isNumber {
                if spaces { end() }
                spaces = false
                current.append(character)
            } else if character.isWhitespace {
                if !spaces { end() }
                spaces = true
                current.append(character)
            } else {
                end()
                spaces = false
                out.append(String(character))
            }
        }
        end()
        return out
    }

    /// Longest common subsequence, after the common start and end. Removed before added.
    private static func align(_ a: [String], _ b: [String]) -> [Piece] {
        var start = 0
        while start < a.count && start < b.count && a[start] == b[start] { start += 1 }
        var endA = a.count, endB = b.count
        while endA > start && endB > start && a[endA - 1] == b[endB - 1] { endA -= 1; endB -= 1 }
        var out = a[..<start].map { Piece(.same, $0) }
        let n = endA - start, m = endB - start
        if n > 0 && m > 0 && (n + 1) <= cells / (m + 1) {
            let width = m + 1
            var table = [Int32](repeating: 0, count: (n + 1) * width)
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    table[i * width + j] = a[start + i] == b[start + j] ? table[(i + 1) * width + j + 1] + 1
                        : max(table[(i + 1) * width + j], table[i * width + j + 1])
                }
            }
            var i = 0, j = 0
            while i < n && j < m {
                if a[start + i] == b[start + j] {
                    out.append(Piece(.same, a[start + i])); i += 1; j += 1
                } else if table[(i + 1) * width + j] >= table[i * width + j + 1] {
                    out.append(Piece(.removed, a[start + i])); i += 1
                } else {
                    out.append(Piece(.added, b[start + j])); j += 1
                }
            }
            out += a[(start + i)..<endA].map { Piece(.removed, $0) }
            out += b[(start + j)..<endB].map { Piece(.added, $0) }
        } else {
            out += a[start..<endA].map { Piece(.removed, $0) }
            out += b[start..<endB].map { Piece(.added, $0) }
        }
        out += a[endA...].map { Piece(.same, $0) }
        return out
    }
}
