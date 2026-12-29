import AppKit
import CereaCore
import SwiftUI

/// One row of a `SearchChooser`.
struct ChooserRow: Identifiable, Equatable {
    var id: String
    var title: String
    var detail: String? = nil
    var symbol: String? = nil
    /// A heading stands where this changes from the row above.
    var group: String? = nil
    var checked = false
    /// A second, smaller line under the title.
    var note: String? = nil
    /// Small marks after the title, such as "custom".
    var marks: [String] = []
}

/// A search field over a list: arrows move, Return chooses, Escape leaves. For the ⌘K palette, and
/// for any long choice such as a model or knowledge bases.
struct SearchChooser: View {
    let placeholder: String
    /// What an empty list says.
    let nothing: String
    /// The rows for what is typed, in their order.
    let rows: (String) -> [ChooserRow]
    let choose: (ChooserRow) -> Void
    let cancel: () -> Void
    /// Told what is typed, to ask a server for more.
    var typed: ((String) -> Void)? = nil

    @State private var query = ""
    /// The row chosen with the arrows or the pointer; the first while nil.
    @State private var chosen: String? = nil

    var body: some View {
        let shown = rows(query)
        let active = QuickSearch.current(chosen, in: shown.map(\.id))
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.inkFaint).accessibilityHidden(true)
                ChooserField(text: $query, placeholder: placeholder,
                             move: { move($0, in: shown) },
                             confirm: { if let row = shown.first(where: { $0.id == active }) { choose(row) } },
                             cancel: cancel)
            }
            .padding(.horizontal, 14).frame(height: 46)
            Divider()
            if shown.isEmpty {
                Text(verbatim: nothing).textFont(13).foregroundStyle(Color.inkFaint)
                    .multilineTextAlignment(.center).padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list(shown, active: active)
            }
        }
        .frame(width: 520, height: 400)
        .onChange(of: query) { _, words in
            chosen = nil
            typed?(words)
        }
    }

    private func list(_ shown: [ChooserRow], active: String?) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, row in
                        if let group = row.group, index == 0 || shown[index - 1].group != group {
                            Text(verbatim: group).textFont(11, .semibold).foregroundStyle(Color.inkFaint)
                                .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 2)
                                .accessibilityAddTraits(.isHeader)
                        }
                        line(row, selected: row.id == active)
                            .id(row.id)
                            .onHover { if $0 { chosen = row.id } }
                    }
                }
                .padding(8)
            }
            .onChange(of: active) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
    }

    private func line(_ row: ChooserRow, selected: Bool) -> some View {
        Button { choose(row) } label: {
            HStack(spacing: 8) {
                if let symbol = row.symbol {
                    Image(systemName: symbol).textFont(12).foregroundStyle(Color.inkFaint).frame(width: 16)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(verbatim: row.title).textFont(13).lineLimit(1).truncationMode(.tail).foregroundStyle(Color.ink)
                        ForEach(row.marks, id: \.self) { RowMark(text: $0) }
                    }
                    if let note = row.note, !note.isEmpty {
                        Text(verbatim: note).textFont(11).lineLimit(1).truncationMode(.tail).foregroundStyle(Color.inkFaint)
                    }
                }
                Spacer(minLength: 8)
                if let detail = row.detail {
                    Text(verbatim: detail).textFont(11).lineLimit(1).foregroundStyle(Color.inkFaint)
                        .frame(maxWidth: 190, alignment: .trailing)
                }
                if row.checked {
                    Image(systemName: "checkmark").textFont(11, .semibold).foregroundStyle(Color.brand)
                        .accessibilityLabel(L("Chosen"))
                }
            }
            .padding(.horizontal, 8).frame(minHeight: 30)
            .background(selected ? Color.selectedFill : .clear,
                        in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func move(_ by: Int, in shown: [ChooserRow]) {
        chosen = QuickSearch.step(chosen, by: by, in: shown.map(\.id))
        if let row = shown.first(where: { $0.id == chosen }) {
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: row.title,
                                            .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
    }
}

/// A small mark beside a row's name.
struct RowMark: View {
    let text: String
    var body: some View {
        Text(verbatim: text).textFont(10, .medium).foregroundStyle(Color.inkMuted)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Color.hoverFill, in: Capsule())
            .fixedSize()
    }
}

/// The chooser's field: it takes the keyboard and keeps the arrows, Return and Escape for the list.
private struct ChooserField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let move: (Int) -> Void
    let confirm: () -> Void
    let cancel: () -> Void

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.placeholderString = placeholder
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 15)
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.delegate = context.coordinator
        field.setAccessibilityLabel(placeholder)
        DispatchQueue.main.async { [weak field] in field?.window?.makeFirstResponder(field) }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: ChooserField
        init(parent: ChooserField) { self.parent = parent }

        func controlTextDidChange(_ note: Notification) {
            parent.text = (note.object as? NSTextField)?.stringValue ?? ""
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): parent.move(-1)
            case #selector(NSResponder.moveDown(_:)): parent.move(1)
            case #selector(NSResponder.insertNewline(_:)): parent.confirm()
            case #selector(NSResponder.cancelOperation(_:)): parent.cancel()
            default: return false
            }
            return true
        }
    }
}
