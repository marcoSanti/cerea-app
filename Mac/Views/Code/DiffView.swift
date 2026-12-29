import CereaCore
import SwiftUI

/// Picked lines of a diff, to ask about.
struct DiffPick: Equatable {
    var hunk: Int
    var from: Int
    var to: Int
}

/// A row of a hunk. In a lazy stack a row's identity has to differ from those of the other hunks:
/// numbered from 0 in each, later hunks came out with blank rows.
private struct RowID: Hashable {
    var hunk: Int
    var row: Int
}

/// The hunks of one file, in one column or side by side. A click on a line's number picks it, with
/// Shift it extends the pick. Code reads left to right whatever the text around it does.
struct DiffView<Actions: View>: View {
    let path: String
    let hunks: [DiffHunks.Hunk]
    var sideBySide = false
    /// Nil where there is no message box to ask in.
    var ask: ((String) -> Void)? = nil
    @ViewBuilder var actions: (DiffHunks.Hunk) -> Actions
    @State private var pick: DiffPick?
    @Environment(\.textScale) private var scale

    var body: some View {
        let number = (CGFloat(digits) * 7 * scale + 8).rounded()
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(hunks) { hunk in
                hunkHeader(hunk)
                if sideBySide {
                    let rows = Self.paired(hunk.lines)
                    ForEach(rows.indices.map { RowID(hunk: hunk.index, row: $0) }, id: \.self) { id in
                        let row = rows[id.row]
                        HStack(alignment: .top, spacing: 0) {
                            half(hunk, row.old, old: true, number: number)
                            Divider()
                            half(hunk, row.new, old: false, number: number)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    ForEach(hunk.lines.indices.map { RowID(hunk: hunk.index, row: $0) }, id: \.self) { id in
                        lineRow(hunk, id.row, hunk.lines[id.row], number: number)
                    }
                }
            }
        }
        .environment(\.layoutDirection, .leftToRight)
    }

    private var digits: Int {
        let most = hunks.flatMap(\.lines).reduce(1) { max($0, $1.old ?? 0, $1.new ?? 0) }
        return String(most).count
    }

    private func hunkHeader(_ hunk: DiffHunks.Hunk) -> some View {
        HStack(spacing: 8) {
            let line = String(hunk.lines.lazy.compactMap(\.new).first ?? hunk.lines.first?.old ?? 1)
            Text(L("Line \(line)")).textFont(11).foregroundStyle(Color.inkFaint)
            Spacer(minLength: 4)
            if let pick, pick.hunk == hunk.index, ask != nil {
                Button(L("Ask About This")) { quote(hunk, pick) }.buttonStyle(AppButtonStyle())
            }
            actions(hunk)
        }
        .padding(.horizontal, 10).padding(.vertical, 3)
        .background(Color.sunken)
    }

    private func picked(_ hunk: DiffHunks.Hunk, _ index: Int) -> Bool {
        guard let pick, pick.hunk == hunk.index else { return false }
        return index >= pick.from && index <= pick.to
    }

    private func choose(_ hunk: DiffHunks.Hunk, _ index: Int) {
        let extend = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
        if extend, let now = pick, now.hunk == hunk.index {
            pick = DiffPick(hunk: hunk.index, from: min(now.from, index), to: max(now.to, index))
        } else if pick == DiffPick(hunk: hunk.index, from: index, to: index) {
            pick = nil
        } else {
            pick = DiffPick(hunk: hunk.index, from: index, to: index)
        }
    }

    private func quote(_ hunk: DiffHunks.Hunk, _ pick: DiffPick) {
        let lines = Array(hunk.lines[pick.from...min(pick.to, hunk.lines.count - 1)])
        // Numbers of the file as it is now; of removed lines, of the file as it was.
        let gone = lines.allSatisfy { $0.kind == .removed }
        let numbers = lines.compactMap { gone ? $0.old : $0.new }
        guard let from = numbers.first, let to = numbers.last else { return }
        let text = lines.map(\.text).joined(separator: "\n")
        ask?(DiffHunks.quote(path: path, from: from, to: to, text: text, note: gone ? L("removed") : nil))
        self.pick = nil
    }

    private func numberButton(_ hunk: DiffHunks.Hunk, _ index: Int, _ value: Int?, width: CGFloat) -> some View {
        Button { choose(hunk, index) } label: {
            Text(verbatim: value.map { String($0) } ?? "").frame(width: width, alignment: .trailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(ask == nil)
        .accessibilityLabel(L("Select line \(String(value ?? 0))"))
    }

    private func lineRow(_ hunk: DiffHunks.Hunk, _ index: Int, _ line: DiffHunks.Line, number: CGFloat) -> some View {
        HStack(alignment: .top, spacing: 0) {
            numberButton(hunk, index, line.old, width: number)
            numberButton(hunk, index, line.new, width: number)
            Text(verbatim: line.kind == .added ? "+" : line.kind == .removed ? "−" : " ").frame(width: 16)
            code(line.text)
        }
        .textFont(11, design: .monospaced)
        .foregroundStyle(Color.inkFaint)
        .padding(.vertical, 1).padding(.trailing, 8)
        .background(picked(hunk, index) ? Color.selectedFill : fill(line.kind))
        .accessibilityElement(children: .combine)
        .accessibilityValue(kindWord(line.kind))
    }

    @ViewBuilder private func half(_ hunk: DiffHunks.Hunk, _ found: (index: Int, line: DiffHunks.Line)?,
                                   old: Bool, number: CGFloat) -> some View {
        HStack(alignment: .top, spacing: 0) {
            if let found {
                numberButton(hunk, found.index, old ? found.line.old : found.line.new, width: number)
                Color.clear.frame(width: 8, height: 1)
                code(found.line.text)
            } else {
                Spacer(minLength: 0)
            }
        }
        .textFont(11, design: .monospaced)
        .foregroundStyle(Color.inkFaint)
        .padding(.vertical, 1).padding(.trailing, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(found.map { picked(hunk, $0.index) ? Color.selectedFill : fill($0.line.kind) } ?? Color.sunken.opacity(0.5))
        .accessibilityElement(children: .combine)
        .accessibilityValue(found.map { kindWord($0.line.kind) } ?? "")
    }

    private func code(_ text: String) -> some View {
        let shown = DiffRows.shown(text)
        // Colour only for lines of a usual length.
        return Text(shown.utf16.count <= 400 ? highlightedCode(shown, language: DiffRows.language(path)) : AttributedString(shown))
            .foregroundStyle(Color.ink)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fill(_ kind: DiffHunks.Line.Kind) -> Color {
        kind == .added ? Color.ok.opacity(0.13) : kind == .removed ? Color.danger.opacity(0.12) : .clear
    }

    private func kindWord(_ kind: DiffHunks.Line.Kind) -> String {
        switch kind {
        case .added: L("Added")
        case .removed: L("Removed")
        case .same: ""
        }
    }

    /// Removed and added lines of one change next to each other.
    static func paired(_ lines: [DiffHunks.Line])
        -> [(old: (index: Int, line: DiffHunks.Line)?, new: (index: Int, line: DiffHunks.Line)?)] {
        var out: [(old: (index: Int, line: DiffHunks.Line)?, new: (index: Int, line: DiffHunks.Line)?)] = []
        var removed: [(Int, DiffHunks.Line)] = [], added: [(Int, DiffHunks.Line)] = []
        func flush() {
            for i in 0..<max(removed.count, added.count) {
                out.append((i < removed.count ? (removed[i].0, removed[i].1) : nil,
                            i < added.count ? (added[i].0, added[i].1) : nil))
            }
            removed = []; added = []
        }
        for (index, line) in lines.enumerated() {
            switch line.kind {
            case .removed: removed.append((index, line))
            case .added: added.append((index, line))
            case .same:
                flush()
                out.append(((index, line), (index, line)))
            }
        }
        flush()
        return out
    }
}

extension DiffView where Actions == EmptyView {
    init(path: String, hunks: [DiffHunks.Hunk], sideBySide: Bool = false, ask: ((String) -> Void)? = nil) {
        self.init(path: path, hunks: hunks, sideBySide: sideBySide, ask: ask) { _ in EmptyView() }
    }
}
