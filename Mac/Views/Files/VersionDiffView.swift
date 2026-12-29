import AppKit
import CereaCore
import SwiftUI

/// What changed from an earlier version to this one: words in a document, lines elsewhere. Worked
/// out away from the main thread.
struct VersionDiffView: View {
    let old: String
    let new: String
    let byWord: Bool
    @State private var diff: TextDiff? = nil
    /// Counts the asks to go to the first change.
    @State private var jumps = 0

    var body: some View {
        VStack(spacing: 0) {
            if old.utf8.count > TextDiff.limit || new.utf8.count > TextDiff.limit {
                PanelMessage(text: L("These versions are too long to compare."), symbol: "doc.on.doc")
            } else if let diff {
                if diff.added == 0 && diff.removed == 0 {
                    PanelMessage(text: L("Nothing changed."), symbol: "equal.circle")
                } else {
                    HStack(spacing: 10) {
                        Text(verbatim: "+\(diff.added)").foregroundStyle(Color.ok)
                        Text(verbatim: "−\(diff.removed)").foregroundStyle(Color.danger)
                        Text(byWord ? L("words") : L("lines")).foregroundStyle(Color.inkFaint)
                        Spacer(minLength: 4)
                        Button(L("First Change")) { jumps += 1 }.controlSize(.small)
                    }
                    .textFont(11).monospacedDigit()
                    .padding(.horizontal, 12).padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(byWord ? L("\(String(diff.added)) words added, \(String(diff.removed)) removed")
                        : L("\(String(diff.added)) lines added, \(String(diff.removed)) removed"))
                    DiffText(diff: diff, byWord: byWord, jumps: jumps)
                }
            } else {
                ProgressView(L("Comparing…")).controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: [old, new]) {
            let old = old, new = new, byWord = byWord
            guard old.utf8.count <= TextDiff.limit, new.utf8.count <= TextDiff.limit else { return }
            let found = await Task.detached { byWord ? TextDiff.words(old, new) : TextDiff.lines(old, new) }.value
            guard !Task.isCancelled else { return }
            diff = found
        }
    }
}

private struct DiffText: NSViewRepresentable {
    let diff: TextDiff
    let byWord: Bool
    let jumps: Int
    @Environment(\.textScale) private var scale

    final class Holder {
        var shown: TextDiff? = nil
        var scale: CGFloat = 0
        var first: NSRange? = nil
        var jumped = 0
    }

    func makeCoordinator() -> Holder { Holder() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.isSelectable = true
            view.drawsBackground = false
            view.usesFindBar = true
            view.textContainerInset = NSSize(width: 12, height: 10)
            view.setAccessibilityLabel(L("Changes"))
        }
        scroll.drawsBackground = false
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        let holder = context.coordinator
        if holder.shown != diff || holder.scale != scale {
            holder.shown = diff
            holder.scale = scale
            holder.first = nil
            view.textStorage?.setAttributedString(text(holder))
        }
        if holder.jumped != jumps {
            holder.jumped = jumps
            if let first = holder.first {
                view.scrollRangeToVisible(first)
                view.showFindIndicator(for: first)
            }
        }
    }

    private func text(_ holder: Holder) -> NSAttributedString {
        let size = (12 * scale).rounded()
        let font = byWord ? NSFont.systemFont(ofSize: size + 1) : NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        let out = NSMutableAttributedString()
        for piece in diff.pieces {
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Palette.ink]
            switch piece.kind {
            case .same: break
            case .added:
                attributes[.backgroundColor] = NSColor.systemGreen.withAlphaComponent(0.22)
            case .removed:
                attributes[.backgroundColor] = NSColor.systemRed.withAlphaComponent(0.2)
                // Not by colour alone.
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
            // A line says which it is by its sign too.
            let sign = piece.kind == .added ? "+ " : piece.kind == .removed ? "− " : "  "
            let run = byWord ? piece.text : sign + piece.text + "\n"
            if piece.kind != .same && holder.first == nil {
                holder.first = NSRange(location: out.length, length: (run as NSString).length)
            }
            out.append(NSAttributedString(string: run, attributes: attributes))
        }
        return out
    }
}
