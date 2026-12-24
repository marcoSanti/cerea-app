import AppKit
import CereaCore
import SwiftUI

@MainActor
func copyToPasteboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

/// A copy button that says it worked.
struct CopyButton: View {
    let text: String
    var label: String = L("Copy")
    var showsTitle = false
    @State private var copied = false

    var body: some View {
        Button {
            copyToPasteboard(text)
            copied = true
            Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                if showsTitle { Text(copied ? L("Copied") : L("Copy")) }
            }
            .textFont(11, .medium)
            .padding(.horizontal, 6).frame(minWidth: 26, minHeight: 22)
        }
        .buttonStyle(QuietButtonStyle())
        .help(label)
        .accessibilityLabel(copied ? L("Copied") : label)
    }
}

/// Scrolls sideways, and fades the far edge while there is more that way: the Mac hides the
/// scrollbar, and without a sign a wide table just looks cut off.
struct SidewaysScroll<Content: View>: View {
    let behind: Color
    var fades = true
    @ViewBuilder let content: Content
    @State private var more = false

    var body: some View {
        ScrollView(.horizontal) {
            content.onGeometryChange(for: Bool.self) { proxy in
                (proxy.bounds(of: .scrollView)?.maxX ?? .infinity) < proxy.size.width - 1
            } action: { more = $0 }
        }
        .overlay(alignment: .trailing) {
            if more && fades {
                LinearGradient(colors: [behind.opacity(0), behind], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 36)
                    .allowsHitTesting(false)
            }
        }
    }
}

struct CodeBlockView: View {
    let language: String
    var title: String? = nil
    let code: String
    /// Still being written: not coloured yet.
    var plain = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(verbatim: title ?? (language.isEmpty ? "text" : language))
                    .textFont(11, .medium).foregroundStyle(Color.inkFaint)
                Spacer()
                CopyButton(text: code, label: L("Copy code"), showsTitle: true)
            }
            .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 4)
            Divider()
            SidewaysScroll(behind: .sunken) {
                Text(plain ? AttributedString(code) : highlighted).textFont(12, design: .monospaced).lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize()
                    .padding(12)
            }
        }
        .card(radius: Radius.md, fill: .sunken)
        // Code reads left to right whatever the text around it does.
        .environment(\.layoutDirection, .leftToRight)
    }

    private var highlighted: AttributedString {
        var out = AttributedString(code)
        let spans = SyntaxColors.spans(code, language: language)
        guard !spans.isEmpty else { return out }
        for span in spans {
            guard let range = Range(NSRange(location: span.start, length: span.length), in: code),
                  let lower = AttributedString.Index(range.lowerBound, within: out),
                  let upper = AttributedString.Index(range.upperBound, within: out) else { continue }
            let color: NSColor
            switch span.kind {
            case .comment: color = Palette.codeComment
            case .string: color = Palette.codeString
            case .number: color = Palette.codeNumber
            case .keyword: color = Palette.codeKeyword
            case .name: color = Palette.codeName
            }
            out[lower..<upper].foregroundColor = Color(nsColor: color)
        }
        return out
    }
}

struct TableView: View {
    let rows: [[String]]
    let size: CGFloat
    @Environment(\.textScale) private var scale

    var body: some View {
        let columns = rows.map(\.count).max() ?? 0
        let rightToLeft = TextDirection.isRightToLeft(rows.first?.joined() ?? "")
        SidewaysScroll(behind: .page, fades: !rightToLeft) {
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    if index > 0 { Divider().gridCellUnsizedAxes(.horizontal) }
                    GridRow {
                        ForEach(0..<columns, id: \.self) { column in
                            cell(column < row.count ? row[column] : "", head: index == 0)
                        }
                    }
                }
            }
            .card(radius: Radius.md)
            .clipShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        }
        .environment(\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight)
    }

    private func cell(_ text: String, head: Bool) -> some View {
        Capped(cap: 280 * scale) {
            Text(InlineMarkdown.attributed(text, codeSize: ((size - 2) * scale).rounded()))
                .textFont(size - 1, head ? .semibold : .regular)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { Rectangle().fill(head ? Color.bubble : Color.clear) }
    }
}
