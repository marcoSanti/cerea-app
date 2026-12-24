import Foundation

/// A reply is text with `<think>…</think>` blocks inside it (the last may still be open while it streams).
public struct ReplyPart: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case think(open: Bool), answer }
    public let id: Int
    public let kind: Kind
    public let text: String
}

public enum ReplyParts {
    public static func split(_ s: String) -> [ReplyPart] {
        var parts: [ReplyPart] = []
        var rest = Substring(s)
        func add(_ k: ReplyPart.Kind, _ t: Substring) {
            let text = t.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty || k != .answer { parts.append(ReplyPart(id: parts.count, kind: k, text: text)) }
        }
        while let o = rest.range(of: "<think>") {
            add(.answer, rest[..<o.lowerBound])
            let after = rest[o.upperBound...]
            if let c = after.range(of: "</think>") {
                add(.think(open: false), after[..<c.lowerBound]); rest = after[c.upperBound...]
            } else { add(.think(open: true), after); rest = ""; break }
        }
        add(.answer, rest)
        return parts
    }
}
