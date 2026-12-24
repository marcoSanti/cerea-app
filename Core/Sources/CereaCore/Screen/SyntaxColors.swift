import Foundation

/// Colouring for code blocks: comments, strings, numbers and keywords. A scanner, not a parser; it
/// only has to be calm and never wrong in a way that hides text.
public enum SyntaxColors {
    public enum Kind: Equatable, Sendable { case comment, string, number, keyword, name }
    /// UTF-16 offsets, as text views count.
    public struct Span: Equatable, Sendable {
        public let start: Int
        public let length: Int
        public let kind: Kind
        public init(start: Int, length: Int, kind: Kind) { self.start = start; self.length = length; self.kind = kind }
    }

    /// Longer blocks stay plain: colouring is not worth a stutter.
    public static let limit = 40_000

    private struct Language {
        var line: [String] = []
        var block: (open: String, close: String)? = nil
        var quotes: Set<Character> = ["\"", "'"]
        var keywords: Set<String> = []
        var ignoresCase = false
    }

    private static func words(_ s: String) -> Set<String> { Set(s.split(separator: " ").map(String.init)) }

    private static let cFamily = words("break case catch class const continue default do else enum extends false final finally for if implements import in interface let new null private protected public return static struct super switch this throw throws true try typeof var void while yield async await function export from of undefined instanceof package func defer guard nil self protocol extension mut pub fn impl trait use mod match type namespace using int long float double char bool boolean string unsigned go chan range map select init where as is actor some any")

    private static func language(_ name: String) -> Language? {
        switch name.lowercased() {
        case "swift", "js", "javascript", "jsx", "ts", "typescript", "tsx", "java", "kotlin", "c", "cpp", "c++", "h",
             "cs", "csharp", "go", "golang", "rust", "rs", "dart", "scala", "php":
            var l = Language(line: ["//"], block: ("/*", "*/"), keywords: cFamily)
            if ["js", "javascript", "jsx", "ts", "typescript", "tsx", "go", "golang"].contains(name.lowercased()) { l.quotes.insert("`") }
            // A Rust lifetime ('a) is not the start of a string.
            if ["rust", "rs", "swift"].contains(name.lowercased()) { l.quotes.remove("'") }
            return l
        case "python", "py":
            return Language(line: ["#"], keywords: words("and as assert async await break class continue def del elif else except False finally for from global if import in is lambda None nonlocal not or pass raise return True try while with yield self match case"))
        case "sh", "bash", "shell", "zsh":
            return Language(line: ["#"], keywords: words("if then else elif fi for in do done while case esac function return export local set echo cd source exit"))
        case "sql":
            return Language(line: ["--"], block: ("/*", "*/"), keywords: words("select from where and or not insert into values update set delete create table index drop alter join left right inner outer on group by order having limit offset as distinct union all null is in like between primary key foreign references begin commit case when then else end count sum avg min max with"), ignoresCase: true)
        case "json", "json5", "jsonc":
            return Language(line: ["//"], quotes: ["\""], keywords: words("true false null"))
        case "yaml", "yml", "toml", "ini", "dockerfile", "ruby", "rb", "makefile", "r":
            return Language(line: ["#"], keywords: words("true false null yes no def end class module if else elsif unless do return require FROM RUN COPY ENV WORKDIR CMD ENTRYPOINT EXPOSE ARG"))
        case "html", "xml", "svg":
            return Language(block: ("<!--", "-->"), quotes: ["\""])
        case "css", "scss":
            return Language(block: ("/*", "*/"), keywords: words("important media supports from to"))
        default:
            return nil
        }
    }

    public static func spans(_ code: String, language name: String) -> [Span] {
        guard let lang = language(name), code.utf16.count <= limit else { return [] }
        let chars = Array(code)
        var out: [Span] = []
        var i = 0, offset = 0

        func matches(_ s: String, at index: Int) -> Bool {
            var j = index
            for c in s {
                guard j < chars.count, chars[j] == c else { return false }
                j += 1
            }
            return true
        }
        // Moves to `end`, keeping the UTF-16 offset, and notes the span.
        func take(until end: Int, as kind: Kind?) {
            var length = 0
            for c in chars[i..<end] { length += c.utf16.count }
            if let kind { out.append(Span(start: offset, length: length, kind: kind)) }
            offset += length
            i = end
        }
        func isWord(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" }

        while i < chars.count {
            let c = chars[i]
            if lang.line.contains(where: { matches($0, at: i) }),
               // `#` and `--` start a comment only after a space or at the start, so `$#` and `i--x` do not.
               !(c == "#" || c == "-") || i == 0 || chars[i - 1].isWhitespace {
                var j = i
                while j < chars.count, !chars[j].isNewline { j += 1 }
                take(until: j, as: .comment)
            } else if let block = lang.block, matches(block.open, at: i) {
                var j = i + block.open.count
                while j < chars.count, !matches(block.close, at: j) { j += 1 }
                take(until: min(chars.count, j + block.close.count), as: .comment)
            } else if lang.quotes.contains(c) {
                let triple = (c == "\"" || c == "'") && matches(String(repeating: c, count: 3), at: i)
                let close = String(repeating: c, count: triple ? 3 : 1)
                var j = i + close.count
                while j < chars.count {
                    if chars[j] == "\\" { j += 2; continue }
                    if matches(close, at: j) { j += close.count; break }
                    if !triple && c != "`" && chars[j].isNewline { break }
                    j += 1
                }
                take(until: min(chars.count, j), as: .string)
            } else if c.isNumber, i == 0 || !isWord(chars[i - 1]) {
                var j = i
                while j < chars.count, isWord(chars[j]) || (chars[j] == "." && j + 1 < chars.count && chars[j + 1].isNumber) { j += 1 }
                take(until: j, as: .number)
            } else if isWord(c) {
                var j = i
                while j < chars.count, isWord(chars[j]) { j += 1 }
                let word = String(chars[i..<j])
                if lang.keywords.contains(lang.ignoresCase ? word.lowercased() : word) { take(until: j, as: .keyword) }
                else if j < chars.count, chars[j] == "(" { take(until: j, as: .name) }
                else { take(until: j, as: nil) }
            } else {
                take(until: i + 1, as: nil)
            }
        }
        return out
    }
}
