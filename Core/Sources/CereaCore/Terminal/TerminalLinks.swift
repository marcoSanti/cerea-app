// Web addresses printed in a terminal. What a shell prints is untrusted: only http and https are
// found, and the screen shows the whole address before it is opened.
import Foundation

extension TerminalScreen {
    static let linkLimit = 4000

    /// The address at this cell, also one that goes on over wrapped lines.
    public func link(line: Int, column: Int) -> URL? {
        guard line >= 0, line < lineCount, column >= 0, column < columns else { return nil }
        var first = line, last = line
        while first > 0, line - first < 20, self.line(first - 1).wrapped { first -= 1 }
        while last + 1 < lineCount, last - line < 20, self.line(last).wrapped { last += 1 }
        var text: [Character] = [], at: Int? = nil
        for index in first...last {
            let cells = self.line(index).cells
            for position in 0..<columns {
                let cell = position < cells.count ? cells[position] : Cell.blank
                if index == line, position == column { at = cell.width == 0 ? text.count - 1 : text.count }
                if cell.width > 0 { text.append(contentsOf: cell.text.isEmpty ? " " : cell.text) }
            }
        }
        guard let at, at >= 0, at < text.count else { return nil }
        // What ends an address: space, quotes, angle brackets and anything unprintable.
        func part(_ c: Character) -> Bool {
            !c.isWhitespace && !"\"'<>`|".contains(c)
                && c.unicodeScalars.allSatisfy { $0.value > 32 && $0.properties.generalCategory != .format }
        }
        guard part(text[at]) else { return nil }
        var from = at, to = at
        while from > 0, part(text[from - 1]), at - from < Self.linkLimit { from -= 1 }
        while to + 1 < text.count, part(text[to + 1]), to - at < Self.linkLimit { to += 1 }
        var word = String(text[from...to])
        guard let start = word.range(of: "https?://", options: [.regularExpression, .caseInsensitive]),
              word.distance(from: word.startIndex, to: start.lowerBound) <= at - from else { return nil }
        word = String(word[start.lowerBound...])
        // Punctuation after an address is the sentence's, and so is a bracket it did not open.
        while let end = word.last {
            let pairs: [Character: Character] = [")": "(", "]": "[", "}": "{"]
            if ".,;:!?".contains(end) { word.removeLast() }
            else if let open = pairs[end], word.filter({ $0 == end }).count > word.filter({ $0 == open }).count {
                word.removeLast()
            } else { break }
        }
        // The rules of every link the app asks about: no other scheme, no name or password in it.
        return ExternalLink(word)?.url
    }
}
