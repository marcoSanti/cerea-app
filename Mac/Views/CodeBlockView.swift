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
///
/// Content that fits has no scroll view: each one is a handful of AppKit views, which every turn of a
/// scroll goes through, and most code blocks and tables fit. The content is there once, and its own
/// width is compared with the room there is. `ViewThatFits` would do it without a state, but the
/// content it shows does not follow when its texts become selectable.
struct SidewaysScroll<Content: View>: View {
    let behind: Color
    var fades = true
    @ViewBuilder let content: Content
    @State private var more = false
    @State private var wide = false
    @State private var widths = Widths()

    /// Not observed: only which of the two is wider matters.
    private final class Widths {
        var content: CGFloat = 0
        var room: CGFloat = .infinity
        var wide: Bool { content > room + 0.5 }
    }

    var body: some View {
        Group {
            if wide { scrolling } else { measured }
        }
        // With a least width, it is as wide as the room whatever the content wants.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { widths.room = $0; settle() }
    }

    /// Not with the animation of a fold that opens, which would show both for a moment.
    private func settle() {
        guard wide != widths.wide else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { wide = widths.wide }
    }

    /// As wide as it wants to be, in a scroll view or not.
    private var measured: some View {
        content
            .fixedSize(horizontal: true, vertical: false)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { widths.content = $0; settle() }
    }

    private var scrolling: some View {
        ScrollView(.horizontal) {
            measured.onGeometryChange(for: Bool.self) { proxy in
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
    @Environment(MacStore.self) private var store: MacStore?
    @Environment(\.showArtifact) private var show

    private var fence: CodeFence { CodeFence(language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                // A block that is a file says its name once it is whole.
                if let name = fence.fileName, !plain {
                    Image(systemName: "doc.text").textFont(11).foregroundStyle(Color.inkFaint).accessibilityHidden(true)
                    Text(verbatim: name).textFont(11, .medium, design: .monospaced).lineLimit(1).truncationMode(.middle)
                        .help(name)
                    Text(verbatim: [fence.language, CodeFence.size(code)].filter { !$0.isEmpty }.joined(separator: " · "))
                        .textFont(11).foregroundStyle(Color.inkFaint).fixedSize()
                } else {
                    Text(verbatim: title ?? (fence.language.isEmpty ? "text" : fence.language))
                        .textFont(11, .medium).foregroundStyle(Color.inkFaint).lineLimit(1)
                }
                Spacer(minLength: 4)
                if !plain, let preview = fence.preview(of: code) {
                    Button { open(preview) } label: {
                        Label(L("Preview"), systemImage: "play").textFont(11, .medium)
                            .padding(.horizontal, 6).frame(minHeight: 22)
                    }
                    .buttonStyle(QuietButtonStyle())
                    .help(preview == .mermaid ? L("Show the diagram beside the chat") : L("Show the page beside the chat"))
                }
                if let name = fence.downloadName, !plain, let store {
                    Button { store.actions.saveData(name, Data(code.utf8)) } label: {
                        Label(L("Download"), systemImage: "arrow.down.to.line").textFont(11, .medium)
                            .padding(.horizontal, 6).frame(minHeight: 22)
                    }
                    .buttonStyle(QuietButtonStyle())
                    .accessibilityLabel(L("Download \(name)"))
                }
                CopyButton(text: code, label: L("Copy code"), showsTitle: true)
            }
            .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 4)
            Divider()
            SidewaysScroll(behind: .sunken) {
                FindableText(text: plain ? AttributedString(code) : highlighted).textFont(12, design: .monospaced).lineSpacing(3)
                    .selectableWhenPointed()
                    .fixedSize()
                    .padding(12)
            }
        }
        .card(radius: Radius.md, fill: .sunken)
        // Code reads left to right whatever the text around it does.
        .environment(\.layoutDirection, .leftToRight)
    }

    private var highlighted: AttributedString { highlightedCode(code, language: fence.language) }

    /// The page, drawing or diagram in the side panel's sealed view, as an artifact is shown.
    private func open(_ preview: CodeFence.Preview) {
        let kind = switch preview {
        case .html: "html"
        case .svg: "svg"
        case .mermaid: "mermaid"
        }
        show(ArtifactState(id: "code/\(kind)/\(code.hashValue)", title: fence.fileName ?? L("Preview"),
                           kind: kind, language: kind, content: code))
    }
}

/// Coloured code, by language and text: a block is drawn again far more often than it changes.
private final class ColouredCode {
    let text: AttributedString
    init(_ text: AttributedString) { self.text = text }
    /// Safe from any thread by itself.
    nonisolated(unsafe) static let kept: NSCache<NSString, ColouredCode> = {
        let cache = NSCache<NSString, ColouredCode>()
        cache.totalCostLimit = 4_000_000
        return cache
    }()
}

/// Code with its comments, strings, numbers and keywords coloured.
func highlightedCode(_ code: String, language: String) -> AttributedString {
    let key = (language + "\n" + code) as NSString
    if let kept = ColouredCode.kept.object(forKey: key) { return kept.text }
    let made = colouredCode(code, language: language)
    ColouredCode.kept.setObject(ColouredCode(made), forKey: key, cost: key.length)
    return made
}

private func colouredCode(_ code: String, language: String) -> AttributedString {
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

struct TableView: View {
    let rows: [[String]]
    let size: CGFloat
    @Environment(\.textScale) private var scale

    var body: some View {
        let columns = rows.map(\.count).max() ?? 0
        // Hundreds of cells turned at once would be felt: then each is a part.
        let large = rows.count * columns > 40
        let rightToLeft = TextDirection.isRightToLeft(rows.first?.joined() ?? "")
        SidewaysScroll(behind: .page, fades: !rightToLeft) {
            TableLayout(columns: columns) {
                Rectangle().fill(Color.bubble).layoutValue(key: TableLayout.Part.self, value: .fill(row: 0))
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    ForEach(0..<columns, id: \.self) { column in
                        cell(column < row.count ? row[column] : "", head: index == 0, at: "\(index).\(column)")
                            .selectablePart(enabled: large)
                    }
                }
                ForEach(rows.indices.dropFirst(), id: \.self) { row in
                    Divider().layoutValue(key: TableLayout.Part.self, value: .line(row: row))
                }
            }
            .card(radius: Radius.md)
            .clipShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        }
        .environment(\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight)
        .selectablePart(enabled: !large)
    }

    private func cell(_ text: String, head: Bool, at place: String) -> some View {
        Capped(cap: 280 * scale) {
            FindableText(text: InlineMarkdown.attributed(text, codeSize: ((size - 2) * scale).rounded()), place: place)
                .textFont(size - 1, head ? .semibold : .regular)
                .selectableWhenPointed()
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
