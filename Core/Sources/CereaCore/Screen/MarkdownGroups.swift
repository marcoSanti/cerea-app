import Foundation

/// The blocks of an answer, with lines that belong together kept together: list items make one list
/// and quoted lines one quote, so they can be spaced as such.
public enum MarkdownGroup: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public let marker: String
        public let text: String
        public let depth: Int
        public init(marker: String, text: String, depth: Int) { self.marker = marker; self.text = text; self.depth = depth }
    }
    case list([Item])
    case quote(String)
    case block(MarkdownBlock)

    /// About how much text there is, in bytes.
    public var weight: Int {
        switch self {
        case .list(let items): items.reduce(0) { $0 + $1.text.utf8.count }
        case .quote(let text): text.utf8.count
        case .block(let block):
            switch block {
            case .paragraph(let text), .heading(_, let text), .bullet(_, let text, _), .quote(let text),
                 .code(_, let text), .math(let text): text.utf8.count
            case .table(let rows): rows.reduce(0) { $0 + $1.reduce(0) { $0 + $1.utf8.count } }
            case .rule: 0
            }
        }
    }

    /// Made of many texts.
    public var isMany: Bool {
        switch self {
        case .list, .block(.table): true
        default: false
        }
    }

    public static func group(_ blocks: [MarkdownBlock]) -> [MarkdownGroup] {
        var out: [MarkdownGroup] = []
        // Gathered and added whole: adding to what `out` holds would copy it each time.
        var items: [Item] = [], lines: [String] = []
        func close() {
            if !items.isEmpty { out.append(.list(items)); items = [] }
            if !lines.isEmpty { out.append(.quote(lines.joined(separator: "\n"))); lines = [] }
        }
        for block in blocks {
            switch block {
            case .bullet: if !lines.isEmpty { close() }
            case .quote: if !items.isEmpty { close() }
            default: close()
            }
            switch block {
            case let .bullet(marker, text, depth):
                let item = Item(marker: marker, text: text, depth: depth)
                items.append(item)
            case .quote(let text):
                lines.append(text)
            default:
                out.append(.block(block))
            }
        }
        close()
        return out
    }
}
