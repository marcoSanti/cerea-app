import Foundation

/// A mark at the edge of a long chat: one message the user wrote.
public struct RailTick: Identifiable, Equatable, Sendable {
    public var id: String
    /// What was typed, or else the names of its files.
    public var question: String
    public init(id: String, question: String) { self.id = id; self.question = question }
}

/// What the rail of a long chat shows, as the web interface has it (`chatRail.ts`).
public enum MessageRail {
    /// Fewer marks than this and there is nothing to jump around.
    public static let minimum = 3
    /// How much of a message a preview looks at: far more than three lines.
    static let excerptLength = 1000
    static let labelLength = 80

    public static func ticked(_ message: Message) -> Bool {
        message.role.known == .user && message.origin != "wake"
    }

    public static func question(_ message: Message) -> String {
        var text = ""
        for part in message.parts where part.type.known == .text {
            text += (text.isEmpty ? "" : "\n\n") + part.text.prefix(excerptLength - min(text.count, excerptLength))
            if text.count >= excerptLength { break }
        }
        let typed = collapse(text)
        return typed.isEmpty ? message.files.map(\.name).joined(separator: ", ") : typed
    }

    /// The question cut to the length of a button's label.
    public static func label(_ question: String) -> String {
        guard question.count > labelLength else { return question }
        return String(question.prefix(labelLength)).trimmingCharacters(in: .whitespaces) + "…"
    }

    public static func collapse(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The start of the answer to the message `id` on `path`: the first answer of its turn that has
    /// words. Empty while there are none.
    public static func answer(_ path: [Message], to id: String) -> String {
        guard let at = path.firstIndex(where: { $0.id == id }) else { return "" }
        for message in path[(at + 1)...] {
            if message.role.known == .user { break }
            guard message.role.known == .assistant else { continue }
            var content = ""
            for part in message.parts where part.type.known == .text {
                content += (content.isEmpty ? "" : "\n\n") + part.text
                if content.count > excerptLength * 4 { break }
            }
            let text = preview(content)
            if !text.isEmpty { return text }
        }
        return ""
    }

    /// The start of the text without its thinking, reading no further than needed.
    private static func excerpt(_ content: String) -> String {
        var out = ""
        var rest = Substring(content)
        var cut = false
        while !rest.isEmpty, out.count < excerptLength {
            let open = rest.range(of: "<think>")
            let before = rest[..<(open?.lowerBound ?? rest.endIndex)]
            let taken = before.prefix(excerptLength - out.count)
            cut = taken.endIndex < before.endIndex
            out += taken
            guard let open, let close = rest[open.upperBound...].range(of: "</think>") else { break }
            rest = rest[close.upperBound...]
        }
        // A link or picture cut short would show its address, or a picture's data.
        return cut ? replace(out, #"!?\[([^\]\n]*)\]\([^)\n]*$"#, "$1") : out
    }

    /// One line of prose without its Markdown marks.
    private static func inline(_ line: String) -> String {
        // What is in backticks is code: set aside, so that no mark in it is touched.
        var code: [Substring] = []
        var pieces = line.replacingOccurrences(of: "\u{1}", with: "").split(separator: "`", omittingEmptySubsequences: false)
        var out = ""
        // An odd last backtick has no partner: it and what follows are prose.
        if pieces.count % 2 == 0 {
            let last = pieces.removeLast()
            pieces[pieces.count - 1] += "`" + last
        }
        for (index, piece) in pieces.enumerated() {
            if index % 2 == 0 {
                out += piece
            } else {
                out += "\u{1}\(code.count)\u{1}"
                code.append(piece)
            }
        }
        out = replace(out, #"!\[([^\]]*)\]\([^)]*\)"#, "$1")
        out = replace(out, #"\[([^\]]*)\]\([^)]*\)"#, "$1")
        // Emphasis marks go only in pairs that hug words, so that `2 * 3`, `x ** 2` and `__init__` stay.
        out = replace(out, #"(?<![\w*])\*(?=[^\s*])([^*\n]*[^\s*])\*(?![\w*])"#, "$1")
        out = replace(out, #"(?<![\w*])\*\*(?=[^\s*])([^*\n]*[^\s*])\*\*(?![\w*])"#, "$1")
        // Underscores only around several words: one word is a name in code.
        out = replace(out, #"(?<![\w/])__(?=[^\s_])([^_\n]*\s[^_\n]*[^\s_])__(?![\w.])"#, "$1")
        out = replace(out, #"(?<![\w~])~~(?=[^\s~])([^~\n]*[^\s~])~~(?![\w~])"#, "$1")
        for (index, piece) in code.enumerated() {
            out = out.replacingOccurrences(of: "\u{1}\(index)\u{1}", with: piece)
        }
        return out
    }

    private static func replace(_ text: String, _ pattern: String, _ template: String) -> String {
        text.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
    }

    /// The rule under a table's header, or across the page.
    private static func isRule(_ line: Substring) -> Bool {
        line.contains("---") && line.allSatisfy { " \t\r:|-".contains($0) }
    }

    /// A message as one run of plain words, line by line.
    public static func preview(_ content: String) -> String {
        let lines = excerpt(content).split(separator: "\n", omittingEmptySubsequences: false)
        var words: [String] = []
        var inCode = false, inTable = false
        for (i, line) in lines.enumerated() {
            let start = line.drop { $0 == " " || $0 == "\t" }
            if start.hasPrefix("```") || start.hasPrefix("~~~") {
                inCode.toggle()
            } else if inCode {
                words.append(String(line))
            } else if !isRule(line) {
                // A table's rows start with a pipe, or follow the header's rule.
                let next = i + 1 < lines.count ? lines[i + 1] : ""
                inTable = line.contains("|")
                    && (inTable || start.hasPrefix("|") || (isRule(next) && next.contains("|")))
                let text = replace(String(line), #"^[ \t]{0,3}(?:(?:#{1,6}|>|[-*+]|\d{1,9}[.)])[ \t]+)+"#, "")
                words.append(inline(inTable ? text.replacingOccurrences(of: "|", with: " ") : text))
            }
        }
        return collapse(words.joined(separator: " "))
    }

    /// The mark of the turn being read, as an index into `ticks`. `drawn` are the user's messages
    /// that are laid out, with their tops. The last one at or above `line` is being read; with
    /// none there, it is the one before the first that is drawn.
    public static func current(ticks: [String], drawn: [(id: String, top: Double)], line: Double) -> Int? {
        guard !ticks.isEmpty else { return nil }
        let index = Dictionary(ticks.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        var above: (top: Double, tick: Int)?
        var below: (top: Double, tick: Int)?
        for message in drawn {
            guard let tick = index[message.id] else { continue }
            if message.top <= line {
                if above == nil || message.top > above!.top { above = (message.top, tick) }
            } else if below == nil || message.top < below!.top {
                below = (message.top, tick)
            }
        }
        if let above { return above.tick }
        if let below { return max(0, below.tick - 1) }
        return ticks.count - 1
    }

    /// How tall each mark is in `available` points: they shrink, and then the rail scrolls.
    public static func fit(count: Int, available: Double) -> (height: Double, scrolls: Bool) {
        guard count > 0 else { return (12, false) }
        let height = available / Double(count)
        return height >= 3 ? (min(12, height), false) : (3, true)
    }
}
