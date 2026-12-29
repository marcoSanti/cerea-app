import Foundation

/// A document as its preview draws it: the text, with the pictures it keeps as files of the chat and
/// its diagrams set apart.
public enum DocumentPart: Equatable, Sendable {
    case text(String)
    /// `![alt](cerea-file:<sha256>)` on a line of its own.
    case picture(alt: String, sha256: String)
    case diagram(String)

    public static func split(_ markdown: String) -> [DocumentPart] {
        var parts: [DocumentPart] = [], text: [String] = []
        func flush() {
            let joined = text.joined(separator: "\n")
            if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append(.text(joined)) }
            text = []
        }
        let picture = try? NSRegularExpression(
            pattern: #"^ {0,3}!\[((?:[^\[\]]|\[[^\[\]]*\])*)\]\(\s*cerea-file:([0-9a-f]{64})(?:\s+(?:"[^"]*"|'[^']*'))?\s*\)\s*$"#)
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var i = 0
        while i < lines.count {
            let line = lines[i], bare = line.drop { $0 == " " }
            if bare.hasPrefix("```") || bare.hasPrefix("~~~") {
                let mark = bare.prefix { $0 == bare.first }
                var end = i + 1
                while end < lines.count {
                    let close = lines[end].trimmingCharacters(in: .whitespaces)
                    if close.hasPrefix(mark) && close.allSatisfy({ $0 == mark.first }) { break }
                    end += 1
                }
                if bare.dropFirst(mark.count).trimmingCharacters(in: .whitespaces).lowercased() == "mermaid", end < lines.count {
                    flush()
                    parts.append(.diagram(lines[(i + 1)..<end].joined(separator: "\n")))
                } else {
                    text += lines[i...min(end, lines.count - 1)]
                }
                i = end + 1
                continue
            }
            if let picture, let match = picture.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
               let alt = Range(match.range(at: 1), in: line), let hash = Range(match.range(at: 2), in: line) {
                flush()
                parts.append(.picture(alt: String(line[alt]), sha256: String(line[hash])))
            } else {
                text.append(line)
            }
            i += 1
        }
        flush()
        return parts
    }
}
