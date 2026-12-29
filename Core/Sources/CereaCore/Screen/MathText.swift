/// A formula that stands among words, as runs of styled text.
public struct MathRun: Equatable, Sendable {
    public var text: String
    public var italic: Bool
    public var bold: Bool
    /// Raised (1) and lowered (-1), outermost first: empty on the line, two for a script on a script.
    public var levels: [Int]
    /// The colour written for it, if any.
    public var color: String? = nil
    /// The innermost of them, 0 on the line.
    public var level: Int { levels.last ?? 0 }
}

public enum MathText {
    /// Nil when it cannot stand on a line of text, as a matrix cannot.
    public static func runs(_ node: MathNode) -> [MathRun]? {
        var out: [MathRun] = []
        return add(node, [], &out) ? out : nil
    }

    private static func put(_ text: String, _ levels: [Int], _ out: inout [MathRun], italic: Bool = false, bold: Bool = false) {
        guard !text.isEmpty else { return }
        if let last = out.last, last.levels == levels, last.italic == italic, last.bold == bold, last.color == nil {
            // In place: a copy of the run for each atom of a long formula is quadratic.
            out[out.count - 1].text += text
        } else {
            out.append(MathRun(text: text, italic: italic, bold: bold, levels: levels))
        }
    }

    /// Whether it needs parentheses next to a slash or under a root.
    private static func compound(_ node: MathNode) -> Bool {
        switch node {
        case .row(let items): items.count > 1
        case .fraction: true
        default: false
        }
    }

    private static func needsFence(_ node: MathNode) -> Bool {
        switch node {
        case .row(let items): items.count > 1
        case .fraction, .root, .scripts: true
        default: false
        }
    }

    private static func fenced(_ node: MathNode, _ level: [Int], _ out: inout [MathRun]) -> Bool {
        put("(", level, &out)
        guard add(node, level, &out) else { return false }
        put(")", level, &out)
        return true
    }

    private static func wrapped(_ node: MathNode, _ level: [Int], _ out: inout [MathRun]) -> Bool {
        compound(node) ? fenced(node, level, &out) : add(node, level, &out)
    }

    private static func add(_ node: MathNode, _ level: [Int], _ out: inout [MathRun]) -> Bool {
        switch node {
        case .atom(let text, let style):
            switch style {
            case .variable: put(text, level, &out, italic: true)
            case .bold: put(text, level, &out, bold: true)
            case .spaced: put(level.isEmpty ? "\u{2009}" + text + "\u{2009}" : text, level, &out)
            default: put(text, level, &out)
            }
        case .row(let items):
            for (index, item) in items.enumerated() {
                // A function's name keeps off its argument.
                if index > 0, isName(items[index - 1]), isWord(item) { put("\u{2009}", level, &out) }
                guard add(item, level, &out) else { return false }
            }
        case .fraction(let top, let bottom, let line):
            guard line, wrapped(top, level, &out) else { return false }
            put("/", level, &out)
            return wrapped(bottom, level, &out)
        case .root(let index, let body):
            if let index { guard add(index, level + [1], &out) else { return false } }
            put("√", level, &out)
            return wrapped(body, level, &out)
        case .scripts(let base, let sub, let sup, _):
            // What stands whole under the scripts keeps its parentheses: (√x)² is not √(x²).
            guard needsFence(base) ? fenced(base, level, &out) : add(base, level, &out) else { return false }
            if let sub { guard add(sub, level + [-1], &out) else { return false } }
            if let sup { guard add(sup, level + [1], &out) else { return false } }
        case .fenced(let open, let body, let close):
            put(open, level, &out)
            guard add(body, level, &out) else { return false }
            put(close, level, &out)
        case .color(let name, let body):
            var inner: [MathRun] = []
            guard add(body, level, &inner) else { return false }
            out += inner.map { run in
                var run = run
                if run.color == nil { run.color = name }
                return run
            }
        case .rule:
            return false
        case .accent(let mark, let body, _):
            // Braces, boxes and unseen parts need lines of their own.
            if mark == MathMark.box { return fencedBox(body, level, &out) }
            if mark == MathMark.underbrace || mark == MathMark.overbrace || mark == MathMark.phantom { return false }
            var inner: [MathRun] = []
            guard add(body, level, &inner), !inner.isEmpty else { return false }
            // The mark follows each character it covers: a line spans them all, another mark one.
            let spans = mark == "\u{0305}" || mark == "\u{0332}" || mark == MathMark.cancel
            if !spans && inner.map(\.text.count).reduce(0, +) > 1 { return false }
            let combining = mark == MathMark.cancel ? "\u{0338}" : mark
            for run in inner {
                let marked = run.text.map { String($0) + combining }.joined()
                put(marked, run.levels, &out, italic: run.italic, bold: run.bold)
                if run.color != nil { out[out.count - 1].color = run.color }
            }
        case .space(let ems):
            if ems >= 1 { put("\u{2003}", level, &out) } else if ems > 0 { put("\u{2009}", level, &out) }
        case .grid:
            return false
        }
        return true
    }

    private static func fencedBox(_ body: MathNode, _ level: [Int], _ out: inout [MathRun]) -> Bool {
        put("[", level, &out)
        guard add(body, level, &out) else { return false }
        put("]", level, &out)
        return true
    }

    public static func isName(_ node: MathNode) -> Bool {
        if case .scripts(let base, _, _, _) = node { return isName(base) }
        if case .atom(_, .limitName) = node { return true }
        guard case .atom(let text, .upright) = node else { return false }
        return MathParser.functions.contains(text) || MathParser.limitFunctions.contains(text)
    }

    private static func isWord(_ node: MathNode) -> Bool {
        if case .atom(let text, _) = node { return text != "(" && text != "[" }
        if case .fenced = node { return false }
        return true
    }
}

/// The formulas inside a line of Markdown: `$…$`, `$$…$$`, `\(…\)` and `\[…\]`, outside code.
public enum MathSpans {
    public struct Found: Equatable, Sendable {
        /// The formula without its delimiters.
        public var source: String
        /// As written, for when it cannot be drawn.
        public var raw: String
    }

    /// Stands for the formula number `n` in the text given back.
    public static func mark(_ n: Int) -> String { "\u{E010}\(n)\u{E011}" }

    public static func extract(_ text: String) -> (text: String, found: [Found]) {
        guard text.contains("$") || text.contains("\\(") || text.contains("\\[") else { return (text, []) }
        let chars = Array(text)
        var out = "", found: [Found] = []
        var at = 0
        // Where each closing mark stands, and the runs of backticks, read once: looking for the end
        // of every opening mark from where it stands would be quadratic.
        var dollars: [Int] = [], doubles: [Int] = [], parens: [Int] = [], brackets: [Int] = []
        var ticks: [(start: Int, length: Int)] = []
        // Addresses, of links and written out, are not maths: where each starts and stops.
        var addresses: [Int: Int] = [:], opened: [Int] = []
        for (i, c) in chars.enumerated() {
            if c == "(" { opened.append(i) }
            else if c == ")", let open = opened.popLast(), open > 0, chars[open - 1] == "]" { addresses[open - 1] = i + 1 }
            else if c.isNewline { opened = [] }
            else if c == "h", ["http://", "https://"].contains(where: { scheme in
                i + scheme.count <= chars.count && zip(scheme, chars[i..<i + scheme.count]).allSatisfy(==)
            }) {
                var stop = i
                while stop < chars.count, !chars[stop].isWhitespace, !"<>`)]{}\\\"".contains(chars[stop]) { stop += 1 }
                addresses[i] = stop
            }
        }
        var escapes = 0, hidden = 0
        for (i, c) in chars.enumerated() {
            if c == "`" {
                if let last = ticks.last, last.start + last.length == i { ticks[ticks.count - 1].length += 1 }
                else { ticks.append((i, 1)) }
            }
            if let stop = addresses[i] { hidden = max(hidden, stop) }
            if escapes % 2 == 0, i >= hidden {
                let next: Character? = i + 1 < chars.count ? chars[i + 1] : nil
                if c == "$" {
                    dollars.append(i)
                    if next == "$" { doubles.append(i) }
                } else if c == "\\" {
                    if next == ")" { parens.append(i) } else if next == "]" { brackets.append(i) }
                }
            }
            escapes = c == "\\" ? escapes + 1 : 0
        }
        /// The longest run of backticks from each on.
        var longestFrom = [Int](repeating: 0, count: ticks.count + 1)
        for i in ticks.indices.reversed() { longestFrom[i] = max(longestFrom[i + 1], ticks[i].length) }
        /// The first of `places`, which rise, that is not before `from`.
        func first<T>(_ places: [T], from: Int, _ value: (T) -> Int) -> Int {
            var low = 0, high = places.count
            while low < high {
                let mid = (low + high) / 2
                if value(places[mid]) < from { low = mid + 1 } else { high = mid }
            }
            return low
        }
        /// The next closing mark from `from`, not escaped and not too far.
        func end(_ places: [Int], from: Int) -> Int? {
            let i = first(places, from: from) { $0 }
            guard i < places.count, places[i] - from <= MathParser.longest else { return nil }
            return places[i]
        }
        func follows(_ i: Int, _ c: Character) -> Bool { i < chars.count && chars[i] == c }
        func take(_ open: Int, _ close: Int, _ closeAt: Int) {
            let source = String(chars[(at + open)..<closeAt]).trimmingCharacters(in: .whitespacesAndNewlines)
            let raw = String(chars[at..<(closeAt + close)])
            out += mark(found.count)
            found.append(Found(source: source, raw: raw))
            at = closeAt + close
        }
        func copy(to stop: Int) {
            out += String(chars[at..<stop])
            at = stop
        }
        while at < chars.count, found.count < 200 {
            let c = chars[at]
            if c == "`" {
                var run = 0
                while follows(at + run, "`") { run += 1 }
                var next = first(ticks, from: at + run) { $0.start }
                var stop = at + run
                if longestFrom[next] >= run {
                    while ticks[next].length < run { next += 1 }
                    stop = ticks[next].start + ticks[next].length
                }
                copy(to: stop)
                continue
            }
            // The address of a link, and one written out, are not maths.
            if let stop = addresses[at] { copy(to: stop); continue }
            if c == "\\" {
                if follows(at + 1, "("), let close = end(parens, from: at + 2), close > at + 2 { take(2, 2, close); continue }
                if follows(at + 1, "["), let close = end(brackets, from: at + 2), close > at + 2 { take(2, 2, close); continue }
                out.append(c)
                if at + 1 < chars.count { out.append(chars[at + 1]) }
                at += 2
                continue
            }
            if c == "$" {
                let twice = follows(at + 1, "$")
                if twice, let close = end(doubles, from: at + 2), close > at + 2 { take(2, 2, close); continue }
                if let close = end(dollars, from: at + 1), close > at + 1 {
                    // Tight on both sides or padded on both, and no digit after: "$5 and $10" stays money.
                    let inner = chars[at + 1], last = chars[close - 1]
                    let digit = close + 1 < chars.count && chars[close + 1].isNumber
                    if inner.isWhitespace == last.isWhitespace, !digit { take(1, 1, close); continue }
                }
                if twice { out += "$$"; at += 2; continue }
            }
            out.append(c)
            at += 1
        }
        if at < chars.count { out += String(chars[at...]) }
        return (out, found)
    }

    /// `text` with each mark replaced by what `value` gives for its number.
    static func restore(_ text: String, _ value: (Int) -> String?) -> String {
        guard text.contains("\u{E010}") else { return text }
        var out = ""
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "\u{E010}") {
            out += rest[..<open]
            let after = rest[rest.index(after: open)...]
            guard let close = after.firstIndex(of: "\u{E011}"), let number = Int(after[..<close]), let found = value(number) else {
                out.append("\u{E010}")
                rest = after
                continue
            }
            out += found
            rest = after[after.index(after: close)...]
        }
        return out + String(rest)
    }
}
