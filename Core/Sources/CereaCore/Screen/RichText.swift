import Foundation

/// An answer's Markdown as HTML for the pasteboard, so that lists, tables and links arrive as such
/// elsewhere. The text is a model's: every character of it is escaped, and only http, https and
/// mailto links become links.
public enum RichText {
    public static func html(_ markdown: String) -> String {
        var out: [String] = []
        // Open lists, one for each depth.
        var lists: [String] = []
        func close(to depth: Int) { while lists.count > depth { out.append("</li></\(lists.removeLast())>") } }
        for block in MarkdownBlock.parse(markdown) {
            if case .bullet(let marker, let text, let depth) = block {
                let kind = marker.first?.isNumber == true ? "ol" : "ul"
                let level = min(max(depth, 0), lists.count) + 1
                if lists.count >= level {
                    close(to: level)
                    out.append("</li>")
                } else {
                    out.append("<\(kind)>")
                    lists.append(kind)
                }
                out.append("<li>" + inline(text))
                continue
            }
            close(to: 0)
            switch block {
            case .paragraph(let text): out.append("<p>" + inline(text).replacingOccurrences(of: "\n", with: "<br>") + "</p>")
            case .heading(let level, let text):
                let level = min(max(level, 1), 6)
                out.append("<h\(level)>\(inline(text))</h\(level)>")
            case .quote(let text): out.append("<blockquote>" + inline(text).replacingOccurrences(of: "\n", with: "<br>") + "</blockquote>")
            case .code(_, let text): out.append("<pre><code>" + escape(text) + "</code></pre>")
            case .math(let source): out.append("<p><code>$$" + escape(source) + "$$</code></p>")
            case .table(let rows):
                var table = "<table border=\"1\">"
                for (index, row) in rows.enumerated() {
                    let cell = index == 0 ? "th" : "td"
                    table += "<tr>" + row.map { "<\(cell)>\(inline($0))</\(cell)>" }.joined() + "</tr>"
                }
                out.append(table + "</table>")
            case .rule: out.append("<hr>")
            case .bullet: break
            }
        }
        close(to: 0)
        return "<meta charset=\"utf-8\">" + out.joined(separator: "\n")
    }

    public static func escape(_ text: String) -> String {
        var out = ""
        for character in text {
            switch character {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(character)
            }
        }
        return out
    }

    /// Code spans, links, bold and italic. Anything else stays as written.
    static func inline(_ text: String) -> String {
        let parts = text.components(separatedBy: "`")
        var out = ""
        for (index, part) in parts.enumerated() {
            if index % 2 == 1, index < parts.count - 1 {
                out += "<code>" + escape(part) + "</code>"
            } else {
                out += styled((index % 2 == 1 ? "`" : "") + part)
            }
        }
        return out
    }

    private static let links = try? NSRegularExpression(pattern: #"\[([^\[\]]*)\]\(<?([^()<>\s]+)>?\)"#)

    /// Matched over the whole text once: searching the rest of it after each link takes the square of
    /// its length.
    private static func styled(_ text: String) -> String {
        let all = text as NSString
        var out = "", at = 0
        for found in links?.matches(in: text, range: NSRange(location: 0, length: all.length)) ?? [] {
            out += emphasis(all.substring(with: NSRange(location: at, length: found.range.location - at)))
            let label = all.substring(with: found.range(at: 1)), address = all.substring(with: found.range(at: 2))
            if let scheme = URL(string: address)?.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) {
                out += "<a href=\"\(escape(address))\">\(emphasis(label))</a>"
            } else {
                out += escape(all.substring(with: found.range))
            }
            at = found.range.location + found.range.length
        }
        return out + emphasis(all.substring(from: at))
    }

    private static func emphasis(_ text: String) -> String {
        var out = escape(text)
        for (pattern, tag) in [(#"\*\*([^*\n]+)\*\*"#, "strong"), (#"(?<![*\w])\*([^*\n\s][^*\n]*)\*(?![*\w])"#, "em")] {
            out = out.replacingOccurrences(of: pattern, with: "<\(tag)>$1</\(tag)>", options: .regularExpression)
        }
        return out
    }
}
