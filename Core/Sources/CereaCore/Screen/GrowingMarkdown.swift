import Foundation

/// The blocks of a text that is being written. What lies before the last empty line outside code and
/// formulas no longer changes: it is read once, and only what follows is read again.
public struct GrowingMarkdown: Sendable {
    /// The text that is read for good, and its blocks.
    public private(set) var settled = ""
    private var blocks: [MarkdownBlock] = []
    /// A formula was in doubt: no later place is taken as settled.
    private var stuck = false

    public init() {}

    /// Whether `text` goes on from what was read.
    public func continues(in text: String) -> Bool { text.utf8.starts(with: settled.utf8) }

    /// The blocks of `text`, as `MarkdownBlock.parse` reads them, and whether it ends inside code.
    public mutating func read(_ text: String) -> (blocks: [MarkdownBlock], openCode: Bool) {
        if !continues(in: text) { self = GrowingMarkdown() }
        var rest = String(decoding: text.utf8.dropFirst(settled.utf8.count), as: UTF8.self)
        if !stuck, let cut = cut(rest) {
            let done = String(decoding: rest.utf8.prefix(cut), as: UTF8.self)
            blocks += MarkdownBlock.parse(done)
            settled += done
            rest = String(decoding: rest.utf8.dropFirst(cut), as: UTF8.self)
        }
        let tail = MarkdownBlock.scan(rest)
        return (blocks + tail.blocks, tail.openCode)
    }

    /// How many bytes of `rest`, which starts outside code and formulas, are settled.
    private mutating func cut(_ rest: String) -> Int? {
        var lines = rest.utf8.split(separator: 0x0A, omittingEmptySubsequences: false)
        // The last line may still grow.
        lines.removeLast()
        var offset = 0, found: Int? = nil
        var code = false
        var close: String? = nil
        for bytes in lines {
            offset += bytes.count + 1
            let line = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            if let mark = close {
                // Where a formula is in doubt (an empty line or a code fence in it, words after its
                // end), nothing later is taken as settled.
                if line.isEmpty || line.hasPrefix("```") { stuck = true; break }
                guard let at = MarkdownBlock.mark(mark, in: line) else { continue }
                let opening = mark == "$$" ? "$$" : "\\["
                if at.upperBound != line.endIndex || (line.hasPrefix(opening) && line != mark) { stuck = true; break }
                close = nil
            } else if line.hasPrefix("```") {
                code.toggle()
            } else if code {
                continue
            } else if let opened = MarkdownBlock.mathOpens(line) {
                if opened.whole == nil { close = opened.close }
            } else if line.isEmpty {
                found = offset
            }
        }
        return found
    }
}
