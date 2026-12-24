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

    public static func group(_ blocks: [MarkdownBlock]) -> [MarkdownGroup] {
        var out: [MarkdownGroup] = []
        for block in blocks {
            switch block {
            case let .bullet(marker, text, depth):
                let item = Item(marker: marker, text: text, depth: depth)
                if case .list(let items) = out.last { out[out.count - 1] = .list(items + [item]) }
                else { out.append(.list([item])) }
            case .quote(let text):
                if case .quote(let before) = out.last { out[out.count - 1] = .quote(before + "\n" + text) }
                else { out.append(.quote(text)) }
            default:
                out.append(.block(block))
            }
        }
        return out
    }
}
