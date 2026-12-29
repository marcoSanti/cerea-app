import Foundation

/// A slides artifact read as the web's `utils/slides/{deck,columns,themes}.ts` read it: optional
/// front matter, then Markdown split by `---`, or HTML `<section>` slides.
public struct Deck: Equatable, Sendable {
    public var title: String? = nil
    public var theme: String? = nil
    public var accent: String? = nil
    public var font: String? = nil
    /// A `data:` address, or the name of a file of the chat.
    public var logo: String? = nil
    public var isHTML: Bool
    /// The slides after the front matter, tidied.
    public var body: String
    public var slideCount: Int

    static let themes = ["cerea", "cerea-dark", "white", "black", "simple", "moon", "solarized", "dracula"]
    static let fonts = [
        "sans": "Inter, system-ui, -apple-system, \"Segoe UI\", \"Helvetica Neue\", Arial, sans-serif",
        "serif": "Charter, \"Bitstream Charter\", \"Sitka Text\", Cambria, Georgia, \"Times New Roman\", serif",
        "humanist": "Seravek, \"Gill Sans Nova\", Ubuntu, Calibri, \"DejaVu Sans\", Verdana, sans-serif",
        "mono": "ui-monospace, \"SF Mono\", \"Cascadia Mono\", \"DejaVu Sans Mono\", Consolas, monospace",
    ]

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func replace(_ text: String, _ pattern: String, with: String = "") -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
        return regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: with)
    }

    static func color(_ value: String) -> String? {
        var hex = value.trimmingCharacters(in: .whitespaces).lowercased()
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard (hex.count == 3 || hex.count == 6), hex.allSatisfy(\.isHexDigit), hex.allSatisfy(\.isASCII) else { return nil }
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        return "#" + hex
    }

    static func themeName(_ value: String) -> String? {
        let id = replace(value.trimmingCharacters(in: .whitespaces).lowercased(), #"[\s_]+"#, with: "-")
        return themes.contains(id) ? id : nil
    }

    static func logoName(_ value: String) -> String? {
        let v = value.trimmingCharacters(in: .whitespaces)
        guard v.utf8.count <= 400_000 else { return nil }
        if matches(v, #"^data:image/(png|jpeg|webp|gif|svg\+xml);base64,[a-z0-9+/=]+$"#) { return v }
        return matches(v, #"^[\p{L}\p{N}][\p{L}\p{N} ._()-]{0,98}\.(png|jpe?g|svg|webp|gif)$"#) ? v : nil
    }

    /// The deck's own scripts, handlers, frames and remote loads are taken out, as in the web. This
    /// tidies only: the sealed view is what keeps a page in.
    static func tidy(_ html: String) -> String {
        var out = html
        for (pattern, with) in [
            (#"<!doctype[^>]*>"#, ""), (#"</?(?:html|head|body)\b[^>]*>"#, ""), (#"<title\b[\s\S]*?</title\s*>"#, ""),
            (#"<script\b[\s\S]*?</script\s*>"#, ""), (#"</?script\b[^>]*>"#, ""), (#"<(?:link|base|meta)\b[^>]*>"#, ""),
            (#"<(iframe|object|embed|frame|frameset|applet)\b[\s\S]*?</\1\s*>"#, ""),
            (#"</?(?:iframe|object|embed|frame|frameset|applet)\b[^>]*>"#, ""),
            (#"(?<=[\s/"'])on[a-z]+\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+)"#, ""),
            (#"(?<=[\s/"'])(?:href|xlink:href|action|formaction)\s*=\s*(?:"\s*javascript:[^"]*"|'\s*javascript:[^']*')"#, ""),
            (#"(?<=[\s/"'])(?:src|poster|srcset)\s*=\s*(?:"\s*(?:https?:)?//[^"]*"|'\s*(?:https?:)?//[^']*')"#, ""),
            (#"@import\b[^;{}]*;?"#, ""), (#"url\(\s*(["']?)\s*(?:https?:)?//[^)]*\)"#, "none"),
        ] { out = replace(out, pattern, with: with) }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The same for HTML inside Markdown; code stays as written.
    static func tidyMarkdown(_ text: String) -> String {
        guard let code = try? NSRegularExpression(pattern: #"```[\s\S]*?```|~~~[\s\S]*?~~~|`[^`\n]*`"#) else { return text }
        let ns = text as NSString
        var out = "", last = 0
        func plain(_ part: String) -> String {
            guard part.contains("<") else { return part }
            let lead = part.prefix { $0.isWhitespace || $0.isNewline }
            let trail = String(part.reversed().prefix { $0.isWhitespace || $0.isNewline }.reversed())
            return lead + tidy(part) + trail
        }
        for match in code.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += plain(ns.substring(with: NSRange(location: last, length: match.range.location - last)))
            out += ns.substring(with: match.range)
            last = match.range.location + match.range.length
        }
        return out + plain(ns.substring(from: last))
    }

    public static func parse(_ source: String) -> Deck {
        var text = source.hasPrefix("\u{FEFF}") ? String(source.dropFirst()) : source
        text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var deck = Deck(isHTML: false, body: text, slideCount: 1)
        let lines = text.components(separatedBy: "\n")
        let trimmed = { (s: String) in s.trimmingCharacters(in: .whitespaces) }
        let first = lines.firstIndex { !trimmed($0).isEmpty } ?? 0
        if first < lines.count, trimmed(lines[first]) == "---",
           let close = lines.indices.first(where: { $0 > first && trimmed(lines[$0]) == "---" }) {
            let block = lines[(first + 1)..<close].filter { !trimmed($0).isEmpty }
            // Only a block made of `key: value` lines is front matter; anything else is slides.
            if !block.isEmpty, block.allSatisfy({ matches($0, #"^[A-Za-z][\w-]*\s*:"#) }) {
                for line in block {
                    guard let colon = line.firstIndex(of: ":") else { continue }
                    let key = trimmed(String(line[..<colon])).lowercased()
                    var value = trimmed(String(line[line.index(after: colon)...]))
                    if value.count >= 2, let q = value.first, q == "\"" || q == "'", value.last == q {
                        value = String(value.dropFirst().dropLast())
                    }
                    switch key {
                    case "title": if !value.isEmpty { deck.title = String(value.prefix(120)) }
                    case "theme": deck.theme = themeName(value) ?? deck.theme
                    case "accent": deck.accent = color(value) ?? deck.accent
                    case "font": let f = value.lowercased(); if fonts[f] != nil { deck.font = f }
                    case "logo": deck.logo = logoName(value) ?? deck.logo
                    default: break
                    }
                }
                deck.body = lines[(close + 1)...].joined(separator: "\n")
            }
        }
        deck.body = replace(replace(deck.body, #"^\s*---[ \t]*\n"#), #"^\n+"#)
        if isHTMLDeck(deck.body) {
            if deck.theme == nil, let regex = try? NSRegularExpression(pattern: #"\sdata-theme\s*=\s*["']([\w -]+)["']"#, options: [.caseInsensitive]),
               let found = regex.firstMatch(in: deck.body, range: NSRange(location: 0, length: (deck.body as NSString).length)) {
                deck.theme = themeName((deck.body as NSString).substring(with: found.range(at: 1)))
            }
            deck.isHTML = true
            deck.body = tidy(deck.body)
            deck.slideCount = max(1, deck.body.lowercased().components(separatedBy: "<section").count - 1)
        } else {
            deck.body = tidyMarkdown(deck.body)
            let parts = replace(deck.body, #"\r?\n---[ \t]*\r?\n"#, with: "\u{0}").components(separatedBy: "\u{0}")
            deck.slideCount = max(1, parts.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count)
        }
        return deck
    }

    /// A Markdown body with each `|||` slide written as two `div`s.
    public static func expandColumns(_ body: String) -> String {
        guard body.contains("|||") else { return body }
        var out: [String] = [], slide: [String] = []
        var fence: String? = nil
        func opening(_ line: String) -> String? {
            let start = line.drop { $0 == " " || $0 == "\t" }
            return start.hasPrefix("```") ? "```" : start.hasPrefix("~~~") ? "~~~" : nil
        }
        func step(_ line: String, _ fence: inout String?) {
            guard let mark = opening(line) else { return }
            if fence == nil { fence = mark } else if fence == mark { fence = nil }
        }
        func flush() {
            defer { slide = [] }
            let note = slide.firstIndex { $0.lowercased().hasPrefix("note:") }
            let main = Array(slide[..<(note ?? slide.count)])
            var inside: String? = nil
            var at: Int? = nil
            for (i, line) in main.enumerated() {
                step(line, &inside)
                if inside == nil, matches(line, #"^\|\|\|[ \t]*$"#) { at = i; break }
            }
            guard let at else { out += slide; return }
            let before = Array(main[..<at])
            let first = before.firstIndex { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !matches($0, #"^\s*<!--.*-->\s*$"#) }
            let headEnd = first.map { matches(before[$0], #"^#{1,2}[ \t]+\S"#) ? $0 + 1 : 0 } ?? 0
            func block(_ lines: ArraySlice<String>) -> String {
                lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            }
            out += [before[..<headEnd].joined(separator: "\n"), "<div class=\"cerea-cols\"><div class=\"cerea-col\">", "",
                    block(before[headEnd...]), "", "</div><div class=\"cerea-col\">", "", block(main[(at + 1)...]), "", "</div></div>"]
            if let note { out.append(""); out += slide[note...] }
        }
        for line in body.components(separatedBy: "\n") {
            step(line, &fence)
            if fence == nil, matches(line, #"^---[ \t]*$"#) { flush(); out.append(line) } else { slide.append(line) }
        }
        flush()
        return out.joined(separator: "\n")
    }
}
