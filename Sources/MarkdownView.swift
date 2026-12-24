import CereaCore
import SwiftUI

/// A Markdown renderer for chat answers: paragraphs, headings, lists, quotes, code blocks, tables and rules.
/// Inline styling (bold, italic, code, links) comes from the system's Markdown parser, then themed.
struct MarkdownView: View {
    let text: String

    private func inline(_ s: String) -> Text {
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard var a = try? AttributedString(markdown: s, options: opts) else { return Text(s) }
        var codeRanges: [Range<AttributedString.Index>] = [], linkRanges: [Range<AttributedString.Index>] = []
        for run in a.runs {
            if run.inlinePresentationIntent?.contains(.code) == true { codeRanges.append(run.range) }
            if run.link != nil { linkRanges.append(run.range) }
        }
        for r in codeRanges { a[r].font = .system(size: 15, design: .monospaced); a[r].backgroundColor = Color.hoverFill }
        for r in linkRanges { a[r].foregroundColor = Color.brand; a[r].underlineStyle = Text.LineStyle.single }
        return Text(a)
    }

    var body: some View {
        let list = MarkdownBlock.parse(text)
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(list.enumerated()), id: \.offset) { _, b in view(for: b) }
        }
        .foregroundStyle(Color.ink)
    }

    @ViewBuilder private func view(for b: MarkdownBlock) -> some View {
        switch b {
        case .paragraph(let s):
            inline(s).font(.system(size: 17)).lineSpacing(5).textSelection(.enabled)
        case .heading(let l, let s):
            inline(s).font(.system(size: l == 1 ? 24 : l == 2 ? 21 : 18, weight: .semibold)).padding(.top, 6).textSelection(.enabled)
        case .bullet(let m, let s, let depth):
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(m).font(.system(size: 17)).foregroundStyle(Color.inkFaint).frame(minWidth: 16, alignment: .trailing)
                inline(s).font(.system(size: 17)).lineSpacing(5).textSelection(.enabled)
            }.padding(.leading, CGFloat(depth) * 18 + 4)
        case .quote(let s):
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 2).fill(Color.lineStrong.opacity(0.6)).frame(width: 3)
                inline(s).font(.system(size: 17)).foregroundStyle(Color.inkMuted).lineSpacing(5).textSelection(.enabled)
            }.fixedSize(horizontal: false, vertical: true)
        case .code(let lang, let s): CodeBlock(language: lang, code: s)
        case .math(let s): CodeBlock(language: "math", code: s)
        case .table(let rows): TableBlock(rows: rows, inline: inline)
        case .rule: Divider().overlay(Color.line)
        }
    }
}

struct CodeBlock: View {
    let language: String
    let code: String
    @State private var copied = false
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.inkFaint)
                Spacer()
                Button { copyText(code); copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc").font(.system(size: 12)).foregroundStyle(Color.inkFaint)
                }.buttonStyle(.plain)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            Divider().overlay(Color.line)
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code).font(.system(size: 14, design: .monospaced)).foregroundStyle(Color.ink).textSelection(.enabled)
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Color.sunken, in: RoundedRectangle(cornerRadius: Radius.lg))
        .overlay(RoundedRectangle(cornerRadius: Radius.lg).stroke(Color.line, lineWidth: 1))
    }
}

struct TableBlock: View {
    let rows: [[String]]
    let inline: (String) -> Text
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                    GridRow {
                        ForEach(Array(r.enumerated()), id: \.offset) { _, c in
                            inline(c).font(.system(size: 15, weight: i == 0 ? .semibold : .regular))
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .frame(minWidth: 80, maxWidth: 320, alignment: .leading)
                                .background(i == 0 ? Color.sunken : Color.clear)
                        }
                    }
                    Divider().overlay(Color.line)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Radius.md))
            .overlay(RoundedRectangle(cornerRadius: Radius.md).stroke(Color.line, lineWidth: 1))
        }
    }
}
