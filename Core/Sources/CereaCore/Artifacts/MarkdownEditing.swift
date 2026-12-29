import Foundation

/// The formatting commands of the document editor. Each is one replacement in the text, so what the
/// user did not touch stays byte for byte, and the text view can undo it. Offsets are UTF-16.
public enum MarkdownEditing {
    public enum Command: Hashable, Sendable {
        /// 0 makes a plain paragraph.
        case heading(Int)
        case bold, italic, strikethrough, code, link, inlineMath
        case bulletList, numberedList, taskList, quote
        case codeBlock, table, divider, mathBlock, diagram
        /// `![alt](reference)`, on a line of its own.
        case picture(alt: String, reference: String)
    }

    public struct Change: Equatable, Sendable {
        public var location: Int
        public var length: Int
        public var replacement: String
        /// Selected afterwards.
        public var selectionLocation: Int
        public var selectionLength: Int

        public func applied(to text: String) -> String {
            (text as NSString).replacingCharacters(in: NSRange(location: location, length: length), with: replacement)
        }
    }

    public static func change(_ command: Command, in text: String, location: Int, length: Int) -> Change {
        let string = text as NSString
        let at = max(0, min(location, string.length))
        let selection = NSRange(location: at, length: max(0, min(length, string.length - at)))
        switch command {
        case .bold: return wrap("**", "**", string, selection)
        case .italic: return wrap("*", "*", string, selection)
        case .strikethrough: return wrap("~~", "~~", string, selection)
        case .inlineMath: return wrap("$", "$", string, selection)
        case .code:
            return string.substring(with: selection).contains("\n") ? fence("```", "```", string, selection)
                : wrap("`", "`", string, selection)
        case .link: return link(string, selection)
        case .heading(let level):
            return lines(string, selection, marker: level > 0 ? { _ in String(repeating: "#", count: min(level, 6)) + " " } : nil)
        case .bulletList: return lines(string, selection) { _ in "- " }
        case .numberedList: return lines(string, selection) { "\($0 + 1). " }
        case .taskList: return lines(string, selection) { _ in "- [ ] " }
        case .quote: return lines(string, selection, keepingOthers: true) { _ in "> " }
        case .codeBlock: return fence("```", "```", string, selection)
        case .mathBlock: return fence("$$", "$$", string, selection)
        case .diagram:
            return block("```mermaid\nflowchart LR\n  A --> B\n```", select: "flowchart LR\n  A --> B", string, selection)
        case .table:
            return block("| Column 1 | Column 2 |\n| --- | --- |\n|  |  |", select: "Column 1", string, selection)
        case .divider: return block("---", select: nil, string, selection)
        case .picture(let alt, let reference):
            let safe = alt.filter { !"[]\n\r\\".contains($0) }
            return block("![\(safe)](\(reference))", select: nil, string, selection)
        }
    }

    // MARK: Around the selection

    private static func wrap(_ open: String, _ close: String, _ string: NSString, _ selection: NSRange) -> Change {
        var start = selection.location, end = NSMaxRange(selection)
        // Spaces stay outside the marks: `** a **` is not bold.
        func blank(_ i: Int) -> Bool { [32, 9, 10, 13].contains(string.character(at: i)) }
        while start < end, blank(start) { start += 1 }
        while end > start, blank(end - 1) { end -= 1 }
        let inner = string.substring(with: NSRange(location: start, length: end - start))
        let o = (open as NSString).length, c = (close as NSString).length
        func at(_ from: Int, _ text: String) -> Bool {
            let size = (text as NSString).length
            return from >= 0 && from + size <= string.length && string.substring(with: NSRange(location: from, length: size)) == text
        }
        // One star is italic, two are bold: a run of two is not italic's to take.
        func stars(_ from: Int, _ step: Int) -> Int {
            var n = 0, i = from
            while i >= 0 && i < string.length && string.character(at: i) == 42 { n += 1; i += step }
            return n
        }
        let marked = at(start - o, open) && at(end, close)
            && (open != "*" || (stars(start - 1, -1) % 2 == 1 && stars(end, 1) % 2 == 1))
        if marked {
            return Change(location: start - o, length: end - start + o + c, replacement: inner,
                          selectionLocation: start - o, selectionLength: end - start)
        }
        let within = end - start >= o + c && inner.hasPrefix(open) && inner.hasSuffix(close)
            && (open != "*" || !inner.hasPrefix("**") || inner.hasPrefix("***"))
        if within {
            let bare = (inner as NSString).substring(with: NSRange(location: o, length: (inner as NSString).length - o - c))
            return Change(location: start, length: end - start, replacement: bare,
                          selectionLocation: start, selectionLength: (bare as NSString).length)
        }
        return Change(location: start, length: end - start, replacement: open + inner + close,
                      selectionLocation: start + o, selectionLength: end - start)
    }

    private static func link(_ string: NSString, _ selection: NSRange) -> Change {
        let inner = string.substring(with: selection)
        let address = inner.hasPrefix("http://") || inner.hasPrefix("https://")
        if address && !inner.contains(where: \.isWhitespace) {
            return Change(location: selection.location, length: selection.length, replacement: "[](\(inner))",
                          selectionLocation: selection.location + 1, selectionLength: 0)
        }
        let replacement = "[\(inner)](https://)"
        return Change(location: selection.location, length: selection.length, replacement: replacement,
                      selectionLocation: selection.location + (replacement as NSString).length - 9, selectionLength: 8)
    }

    // MARK: Whole lines

    /// A heading, list or quote mark at the start of a line, after its indentation.
    private static let prefixes = [#"^#{1,6}[ \t]+"#, #"^[-*+][ \t]+\[[ xX]\][ \t]+"#, #"^[-*+][ \t]+"#, #"^\d{1,9}[.)][ \t]+"#, #"^>[ \t]?"#]

    private static func split(_ line: String) -> (indent: String, mark: String, rest: String) {
        let indent = String(line.prefix { $0 == " " || $0 == "\t" })
        let after = String(line.dropFirst(indent.count))
        for pattern in prefixes {
            if let found = after.range(of: pattern, options: .regularExpression) {
                return (indent, String(after[found]), String(after[found.upperBound...]))
            }
        }
        return (indent, "", after)
    }

    private static func kind(_ mark: String) -> String {
        if mark.hasPrefix("#") { return "#\(mark.filter { $0 == "#" }.count)" }
        if mark.contains("[") { return "task" }
        if mark.hasPrefix(">") { return ">" }
        if mark.first?.isNumber == true { return "1" }
        return mark.isEmpty ? "" : "-"
    }

    /// Gives every selected line the mark, or takes it from all when all have it. `marker` nil only
    /// takes marks away. `keepingOthers`: the mark goes before what is there (a quoted list).
    private static func lines(_ string: NSString, _ selection: NSRange, keepingOthers: Bool = false,
                              marker: ((Int) -> String)?) -> Change {
        var whole = string.lineRange(for: selection)
        // The line end stays where it is.
        while whole.length > 0, [10, 13].contains(string.character(at: NSMaxRange(whole) - 1)) { whole.length -= 1 }
        let old = string.substring(with: whole).components(separatedBy: "\n")
        let written = old.indices.filter { !old[$0].trimmingCharacters(in: .whitespaces).isEmpty }
        let wanted = marker.map { kind($0(0)) }
        let removing = wanted == nil || (!written.isEmpty && written.allSatisfy { kind(split(old[$0]).mark) == wanted })
        var number = 0
        let new = old.enumerated().map { index, line -> String in
            let ending = line.hasSuffix("\r") ? "\r" : ""
            let body = ending.isEmpty ? line : String(line.dropLast())
            // Empty lines between are left alone; a single empty line gets the mark to write after.
            if body.trimmingCharacters(in: .whitespaces).isEmpty && old.count > 1 { return line }
            let parts = split(body)
            if removing { return parts.indent + parts.rest + ending }
            let mark = marker!(number)
            number += 1
            return keepingOthers ? parts.indent + mark + parts.mark + parts.rest + ending
                : parts.indent + mark + parts.rest + ending
        }.joined(separator: "\n")
        let size = (new as NSString).length
        // One line: the cursor stays in its words. Several: they stay selected.
        if old.count == 1 {
            let moved = max(0, min(size, selection.location - whole.location + size - whole.length))
            return Change(location: whole.location, length: whole.length, replacement: new,
                          selectionLocation: whole.location + moved, selectionLength: min(selection.length, size - moved))
        }
        return Change(location: whole.location, length: whole.length, replacement: new,
                      selectionLocation: whole.location, selectionLength: size)
    }

    // MARK: Blocks

    /// What has to stand before and after a block so that it is one.
    private static func around(_ string: NSString, _ start: Int, _ end: Int) -> (before: String, after: String) {
        var before = "", after = ""
        if start > 0 {
            let head = string.substring(to: start)
            if !head.hasSuffix("\n") { before = "\n\n" }
            else if !head.hasSuffix("\n\n") && !head.hasSuffix("\n\r\n") { before = "\n" }
        }
        if end < string.length {
            let tail = string.substring(from: end)
            if !tail.hasPrefix("\n") && !tail.hasPrefix("\r\n") { after = "\n\n" }
            else if !tail.hasPrefix("\n\n") && !tail.hasPrefix("\r\n\r\n") && tail != "\n" && tail != "\r\n" { after = "\n" }
        }
        return (before, after)
    }

    private static func block(_ text: String, select: String?, _ string: NSString, _ selection: NSRange) -> Change {
        // At the end of what is selected, which stays.
        let at = NSMaxRange(selection)
        var place = at
        // In the middle of a line: after it.
        if place > 0 && string.character(at: place - 1) != 10 {
            while place < string.length && ![10, 13].contains(string.character(at: place)) { place += 1 }
        }
        let gap = around(string, place, place)
        let replacement = gap.before + text + gap.after
        var selected = NSRange(location: place + ((gap.before + text) as NSString).length, length: 0)
        if let select {
            let inside = (text as NSString).range(of: select)
            selected = NSRange(location: place + (gap.before as NSString).length + inside.location, length: inside.length)
        }
        return Change(location: place, length: 0, replacement: replacement,
                      selectionLocation: selected.location, selectionLength: selected.length)
    }

    private static func fence(_ open: String, _ close: String, _ string: NSString, _ selection: NSRange) -> Change {
        var whole = selection.length > 0 ? string.lineRange(for: selection) : selection
        while whole.length > 0, [10, 13].contains(string.character(at: NSMaxRange(whole) - 1)) { whole.length -= 1 }
        if selection.length == 0 {
            let line = string.lineRange(for: selection)
            let content = string.substring(with: line).trimmingCharacters(in: .newlines)
            // An empty line becomes the block; a written one is followed by it.
            if !content.isEmpty { return block(open + "\n\n" + close, select: nil, string, selection).cursor(after: open + "\n") }
            whole = NSRange(location: line.location, length: 0)
        }
        let inner = string.substring(with: whole)
        let gap = around(string, whole.location, NSMaxRange(whole))
        let replacement = gap.before + open + "\n" + inner + "\n" + close + gap.after
        return Change(location: whole.location, length: whole.length, replacement: replacement,
                      selectionLocation: whole.location + ((gap.before + open + "\n") as NSString).length,
                      selectionLength: (inner as NSString).length)
    }

    // MARK: The slash menu

    /// What is typed after a `/` that starts a line, up to the cursor: the words of the `/` menu.
    public static func slashQuery(in text: String, location: Int) -> (query: String, start: Int)? {
        let string = text as NSString
        guard location > 0, location <= string.length else { return nil }
        let line = string.lineRange(for: NSRange(location: location, length: 0))
        guard location > line.location else { return nil }
        let typed = string.substring(with: NSRange(location: line.location, length: location - line.location))
        let indent = typed.prefix { $0 == " " || $0 == "\t" }
        let rest = typed.dropFirst(indent.count)
        guard rest.first == "/", rest.count <= 24, rest.dropFirst().allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        // Not inside a block of code.
        var fenced = false
        for earlier in string.substring(to: line.location).unicodeScalars.split(separator: "\n")
        where earlier.drop(while: { $0 == " " }).starts(with: "```".unicodeScalars) {
            fenced.toggle()
        }
        if fenced { return nil }
        return (String(rest.dropFirst()), line.location + (String(indent) as NSString).length)
    }

    /// Takes the `/words` away and runs the command where they were.
    public static func slash(_ command: Command, in text: String, start: Int, location: Int) -> Change {
        let string = text as NSString
        let without = string.replacingCharacters(in: NSRange(location: start, length: location - start), with: "")
        var change = change(command, in: without, location: start, length: 0)
        // Back to one replacement of the original text.
        let result = change.applied(to: without) as NSString
        let from = min(start, change.location)
        let untouched = (without as NSString).length - (change.location + change.length)
        let tail = max(0, min(untouched, (without as NSString).length - start))
        change.length = string.length - tail - from
        change.location = from
        change.replacement = result.substring(with: NSRange(location: from, length: result.length - tail - from))
        return change
    }
}

private extension MarkdownEditing.Change {
    /// The cursor after the first `text` of what was put in.
    func cursor(after text: String) -> Self {
        var out = self
        let found = (replacement as NSString).range(of: text)
        out.selectionLocation = location + NSMaxRange(found)
        out.selectionLength = 0
        return out
    }
}
