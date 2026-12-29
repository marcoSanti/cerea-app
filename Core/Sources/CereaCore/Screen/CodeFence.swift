import Foundation

/// The line that opens a code block ("markdown title=report.md") and what the block's text may be
/// shown as, by the web interface's rules.
public struct CodeFence: Equatable, Sendable {
    /// The language alone; empty when there is none.
    public let language: String
    /// Set when the block is a whole file the assistant hands over.
    public let fileName: String?

    public init(_ info: String) {
        let all = info.trimmingCharacters(in: .whitespacesAndNewlines)
        // Its own word, so "subtitle=" names nothing; the value may be quoted.
        let pattern = #"(?:^|\s)(?:title|file|filename)\s*=\s*(?:"([^"]*)"|'([^']*)'|(\S*))"#
        let whole = NSRange(all.startIndex..., in: all)
        if let found = (try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]))?.firstMatch(in: all, range: whole),
           let match = Range(found.range, in: all),
           let value = (1...3).lazy.compactMap({ Range(found.range(at: $0), in: all) }).first {
            let name = all[value].trimmingCharacters(in: .whitespaces)
            if !name.isEmpty {
                language = all[..<match.lowerBound].trimmingCharacters(in: .whitespaces)
                fileName = name
                return
            }
        }
        language = all
        fileName = nil
    }

    /// The name a download is offered under: the block's own, made safe to use.
    public var downloadName: String? { fileName.map { safeFileName($0) } }

    public enum Preview: Equatable, Sendable { case html, svg, mermaid }

    /// A whole page or drawing can be previewed, and a diagram is drawn.
    public func preview(of code: String) -> Preview? {
        if language.lowercased() == "mermaid" { return .mermaid }
        let start = String(code.drop { $0.isWhitespace || $0 == "\u{FEFF}" }.prefix(600))
        func begins(_ pattern: String) -> Bool {
            start.range(of: pattern, options: [.regularExpression, .caseInsensitive, .anchored]) != nil
        }
        if begins(#"<!doctype\s+html\s*>"#) { return .html }
        if begins(#"(<\?xml[^>]*>\s*)?(<!doctype\s+svg[^>]*>\s*)?<svg[\s>]"#) { return .svg }
        return nil
    }

    /// The size the file will have, as the web interface writes it.
    public static func size(_ code: String) -> String {
        let bytes = code.utf8.count
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.1f KB", Double(bytes) / 1024) }
        return String(format: "%.1f MB", Double(bytes) / (1024 * 1024))
    }
}
