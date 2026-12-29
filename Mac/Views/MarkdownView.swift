import CereaCore
import SwiftUI

struct MarkdownText: View {
    let text: String
    var size: CGFloat = 14
    var color: Color = .ink
    /// Still being written.
    var streaming = false
    @Environment(\.textScale) private var scale
    @Environment(\.selectsWhenPointed) private var pointed

    var body: some View {
        let read = MarkdownCache.groups(text, growing: streaming)
        let groups = read.groups
        // A code block is coloured when it closes.
        let open = read.openCode
        VStack(alignment: .leading, spacing: 10) {
            if pointed {
                ForEach(PointedSelection<Int>.parts(of: groups.map { ($0.weight, $0.isMany) }), id: \.lowerBound) { range in
                    VStack(alignment: .leading, spacing: 10) { views(for: groups, in: range, open: open) }
                        .selectablePart(enabled: !groups[range.lowerBound].isMany)
                }
            } else {
                views(for: groups, in: groups.indices, open: open)
            }
        }
        .foregroundStyle(color)
    }

    private func views(for groups: [MarkdownGroup], in range: Range<Int>, open: Bool) -> some View {
        ForEach(Array(zip(range, groups[range])), id: \.0) { index, group in
            view(for: group, at: index, open: open && index == groups.count - 1,
                 growing: streaming && index == groups.count - 1)
        }
    }

    /// `keep`: false for words still being written, which are different the next moment.
    private func inline(_ s: String, keep: Bool = true) -> AttributedString {
        InlineMarkdown.attributed(s, codeSize: ((size - 1) * scale).rounded(), keep: keep)
    }

    private static let itemsInPart = 8

    /// A list item's words, and the box of a task in place of its marker.
    static func listText(_ item: MarkdownGroup.Item) -> (text: String, box: String?) {
        var text = item.text
        guard item.marker == "•" else { return (text, nil) }
        if text.hasPrefix("[ ] ") { text.removeFirst(4); return (text, "square") }
        if text.lowercased().hasPrefix("[x] ") { text.removeFirst(4); return (text, "checkmark.square") }
        return (text, nil)
    }

    private func paragraph(_ s: String, at place: String, growing: Bool = false) -> some View {
        let text = inline(s, keep: !growing)
        return FindableText(text: text, place: place).textFont(size).lineSpacing(4)
            .selectableWhenPointed()
            .fixedSize(horizontal: false, vertical: true)
            .linkHelp(text)
    }

    @ViewBuilder private func view(for group: MarkdownGroup, at index: Int, open: Bool, growing: Bool) -> some View {
        switch group {
        case .list(let items):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(stride(from: 0, to: items.count, by: Self.itemsInPart)), id: \.self) { start in
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(start..<min(start + Self.itemsInPart, items.count), id: \.self) { i in
                            row(items[i], at: "\(index)/\(i)", growing: growing && i == items.count - 1)
                        }
                    }
                    .selectablePart()
                }
            }
        case .quote(let s):
            paragraph(s, at: "\(index)", growing: growing)
                .foregroundStyle(Color.inkMuted)
                .padding(.leading, 14)
                .overlay(alignment: .leading) { Capsule().fill(Color.lineStrong).frame(width: 3) }
                .directed(by: s)
        case .block(let block):
            switch block {
            case .paragraph(let s):
                paragraph(s, at: "\(index)", growing: growing).directed(by: s)
            case .heading(let level, let s):
                FindableText(text: inline(s, keep: !growing), place: "\(index)")
                    .textFont(level == 1 ? 20 : level == 2 ? 17 : 15, .semibold)
                    .accessibilityAddTraits(.isHeader)
                    .selectableWhenPointed()
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, index == 0 ? 0 : 8)
                    .directed(by: s)
            case .code(let language, let code): CodeBlockView(language: language, code: code, plain: open).findPlace("\(index)")
            case .math(let source): MathBlockView(source: source, size: size)
            case .table(let rows): TableView(rows: rows, size: size).findPlace("\(index)")
            case .rule: Divider().padding(.vertical, 4)
            case .bullet, .quote: EmptyView()   // grouped above
            }
        }
    }

    private func row(_ item: MarkdownGroup.Item, at place: String, growing: Bool) -> some View {
        let (text, box) = Self.listText(item)
        var marker = item.marker
        if marker == "•" { marker = ["•", "◦", "▪"][min(item.depth, 2)] }
        return HStack(alignment: .firstTextBaseline, spacing: 7) {
            Group {
                if let box {
                    Image(systemName: box).textFont(12)
                        .accessibilityLabel(box == "square" ? L("Not done") : L("Done"))
                } else {
                    Text(verbatim: marker).textFont(size).monospacedDigit()
                }
            }
            .foregroundStyle(Color.inkFaint)
            .frame(minWidth: 16 * scale, alignment: .trailing)
            paragraph(text, at: place, growing: growing)
        }
        .padding(.leading, CGFloat(item.depth) * 22)
        .directed(by: item.text)
    }
}

extension View {
    /// Lays a block out from the right when its text reads that way.
    func directed(by text: String) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .environment(\.layoutDirection, TextDirection.isRightToLeft(text) ? .rightToLeft : .leftToRight)
    }
}

/// Parsed once: finished text is not read again when the reply below it grows.
@MainActor
enum MarkdownCache {
    private final class Box<T>: NSObject { let value: T; init(_ value: T) { self.value = value } }
    private static let blocks = NSCache<NSString, Box<[MarkdownGroup]>>()

    /// The texts being written, whose finished parts are read once: a chat's and a session's.
    private static var written: [GrowingMarkdown] = []

    static func groups(_ text: String, growing: Bool) -> (groups: [MarkdownGroup], openCode: Bool) {
        if growing {
            // The one that has read most of this text.
            let index = written.indices.filter { written[$0].continues(in: text) }
                .max { written[$0].settled.utf8.count < written[$1].settled.utf8.count }
            var reading = index.map { written.remove(at: $0) } ?? GrowingMarkdown()
            let read = reading.read(text)
            // One with nothing settled holds nothing to go on from, and would push the others out.
            if !reading.settled.isEmpty { written.append(reading) }
            if written.count > 4 { written.removeFirst() }
            return (MarkdownGroup.group(read.blocks), read.openCode)
        }
        if let found = blocks.object(forKey: text as NSString) { return (found.value, false) }
        let parsed = MarkdownGroup.group(MarkdownBlock.parse(text))
        blocks.countLimit = 500
        blocks.setObject(Box(parsed), forKey: text as NSString)
        return (parsed, false)
    }
}

extension View {
    /// The addresses behind a paragraph's links, on hover.
    @ViewBuilder func linkHelp(_ text: AttributedString) -> some View {
        let links = text.runs.compactMap { $0.link?.absoluteString }
        if links.isEmpty { self }
        else { help(links.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: "\n")) }
    }
}

enum InlineMarkdown {
    @MainActor private static var made: [String: AttributedString] = [:]

    @MainActor static func attributed(_ s: String, codeSize: CGFloat, keep: Bool = true) -> AttributedString {
        let key = "\(codeSize) " + s
        if let found = made[key] { return found }
        let out = parse(s, codeSize: codeSize)
        if !keep { return out }
        // A long chat with tables has thousands of them: fewer and each redraw parses them again.
        if made.count > 6000 { made = [:] }
        made[key] = out
        return out
    }

    /// The words as shown, without keeping them: a search over a long chat would push out what
    /// the screen needs.
    @MainActor static func characters(_ s: String) -> String { String(parse(s, codeSize: 13).characters) }

    /// A title in plain words, with only what stands in backticks shown as code.
    static func codeOnly(_ s: String, codeSize: CGFloat) -> AttributedString {
        let parts = s.components(separatedBy: "`")
        // Backticks without a partner, or a fence: as written.
        guard parts.count > 1, parts.count % 2 == 1, !s.contains("``") else { return AttributedString(s) }
        return parts.enumerated().reduce(into: AttributedString()) { out, part in
            var words = AttributedString(part.element)
            if part.offset % 2 == 1 {
                words.font = .system(size: codeSize, design: .monospaced)
                words.backgroundColor = Color.selectedFill
            }
            out += words
        }
    }

    private static func parse(_ s: String, codeSize: CGFloat) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                              failurePolicy: .returnPartiallyParsedIfPossible)
        // Formulas are kept from the Markdown reader, which would take their marks for its own.
        let math = MathSpans.extract(s)
        guard var out = try? AttributedString(markdown: math.text, options: options) else { return AttributedString(s) }
        var code: [Range<AttributedString.Index>] = [], links: [Range<AttributedString.Index>] = []
        for run in out.runs {
            if run.inlinePresentationIntent?.contains(.code) == true { code.append(run.range) }
            if run.link != nil { links.append(run.range) }
        }
        for range in code {
            out[range].font = .system(size: codeSize, design: .monospaced)
            out[range].backgroundColor = Color.selectedFill
        }
        for range in links {
            out[range].foregroundColor = Color.brand
            out[range].underlineStyle = Text.LineStyle.single
        }
        for (number, formula) in math.found.enumerated() {
            guard let range = out.range(of: MathSpans.mark(number)) else { continue }
            out.replaceSubrange(range, with: MathInline.attributed(formula, size: codeSize + 1))
        }
        return out
    }
}
