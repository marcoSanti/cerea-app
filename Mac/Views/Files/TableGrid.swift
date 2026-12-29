import AppKit
import CereaCore
import SwiftUI

/// A CSV table as the Mac's own table, which stays fluid with many rows. Headers sort; with
/// `edit`, cells are typed in.
struct TableGrid: View {
    let csv: String
    var separator: Unicode.Scalar = ","
    /// Called with the new CSV text; nil shows the table read only.
    var edit: ((String) -> Void)? = nil
    /// Told while a cell is typed in how to take what is in it, then nil.
    var typing: (((@MainActor () -> Void)?) -> Void)? = nil
    @State private var model = TableModel()
    @State private var selected: [Int] = []

    var body: some View {
        content
            .onChange(of: csv, initial: true) { _, csv in model.load(csv, separator: separator) }
            .onChange(of: model.epoch) { _, _ in selected = [] }
    }

    @ViewBuilder private var content: some View {
        if let table = model.table {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    TextField(L("Filter rows"), text: $model.filter).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                    Text(L("\(model.rows.count) of \(table.rows.count) rows")).textFont(11).foregroundStyle(Color.inkFaint)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if edit != nil {
                        Button(L("Add Row")) {
                            endTyping()
                            apply(model.addRow())
                        }
                        Button(L("Delete Row")) {
                            // What is typed in a cell goes in first, while the rows are where they were.
                            endTyping()
                            apply(model.delete(Set(selected)))
                            selected = []
                        }
                        .disabled(selected.isEmpty)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                NativeGrid(model: model, revision: model.revision, selected: $selected, set: edit, typing: typing)
                if model.rows.count > CSVTable.shownLimit {
                    Text(L("Only the first \(CSVTable.shownLimit) rows are shown. Filter to find others."))
                        .textFont(11).foregroundStyle(Color.inkFaint).padding(6)
                }
                if table.rows.isEmpty {
                    Text(L("The table has no rows.")).textFont(12).foregroundStyle(Color.inkFaint).padding(8)
                }
            }
        } else if model.reading || model.revision == 0 {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            // What can't be read as a table is shown as it is.
            CodeTextView(text: csv)
        }
    }

    private func endTyping() { NSApp.keyWindow?.makeFirstResponder(nil) }

    private func apply(_ text: String?) {
        if let text { edit?(text) }
    }
}

private struct NativeGrid: NSViewRepresentable {
    let model: TableModel
    /// What makes this view be updated.
    let revision: Int
    @Binding var selected: [Int]
    var set: ((String) -> Void)?
    var typing: (((@MainActor () -> Void)?) -> Void)?
    @Environment(\.textScale) private var scale

    func makeCoordinator() -> Holder { Holder(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let view = CopyingTable()
        view.usesAlternatingRowBackgroundColors = true
        view.allowsMultipleSelection = true
        view.allowsColumnReordering = false
        view.columnAutoresizingStyle = .noColumnAutoresizing
        view.gridStyleMask = .solidVerticalGridLineMask
        view.style = .plain
        view.delegate = context.coordinator
        view.dataSource = context.coordinator
        view.copyRows = { [weak holder = context.coordinator] in holder?.copySelection() }
        view.setAccessibilityLabel(L("Table"))
        let scroll = NSScrollView()
        scroll.documentView = view
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTableView else { return }
        context.coordinator.parent = self
        context.coordinator.draw(view)
    }

    @MainActor final class Holder: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
        var parent: NativeGrid
        private var reloading = false
        private var header: [String]? = nil
        /// What the rows on screen are: the table, its filter and sort may have moved on since.
        private var rows: [Int] = []
        private var drawn: (revision: Int, epoch: Int, scale: CGFloat, editable: Bool)? = nil

        init(_ parent: NativeGrid) { self.parent = parent }

        private var model: TableModel { parent.model }

        func draw(_ view: NSTableView) {
            guard let table = model.table else { return }
            let scale = parent.scale, editable = parent.set != nil
            let size = (12 * scale).rounded()
            view.rowHeight = size + 10
            // Not while a cell is typed in: the field would go from under the keyboard. Unless it
            // is no longer the cell it was, or may not be typed in any more.
            if (view.window?.firstResponder as? NSTextView)?.isDescendant(of: view) == true {
                guard drawn?.epoch != model.epoch || !editable else { return }
                view.window?.makeFirstResponder(view)
            }
            if header != table.header {
                header = table.header
                drawn = nil
                for column in view.tableColumns.reversed() { view.removeTableColumn(column) }
                for (index, name) in table.header.enumerated() {
                    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(String(index)))
                    column.title = name
                    column.headerToolTip = name
                    // As wide as its first rows, within limits.
                    var longest = name.count
                    for row in table.rows.prefix(100) where index < row.count { longest = max(longest, row[index].count) }
                    column.width = min(360, max(60, CGFloat(longest) * size * 0.62 + 24))
                    column.minWidth = 40
                    view.addTableColumn(column)
                }
            }
            for (index, column) in view.tableColumns.enumerated() {
                let image = model.sortColumn == index
                    ? NSImage(systemSymbolName: model.ascending ? "chevron.up" : "chevron.down",
                              accessibilityDescription: model.ascending ? L("Sorted ascending") : L("Sorted descending"))
                    : nil
                view.setIndicatorImage(image, in: column)
            }
            if let drawn, drawn.revision == model.revision, drawn.scale == scale, drawn.editable == editable { return }
            drawn = (model.revision, model.epoch, scale, editable)
            rows = Array(model.rows.prefix(CSVTable.shownLimit))
            reloading = true
            view.reloadData()
            // The selection is of rows of the table, wherever sorting put them.
            let chosen = Set(parent.selected)
            view.selectRowIndexes(IndexSet(rows.indices.filter { chosen.contains(rows[$0]) }), byExtendingSelection: false)
            reloading = false
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        private func value(place: Int, column: Int) -> String {
            guard let table = model.table, table.rows.indices.contains(place) else { return "" }
            let cells = table.rows[place]
            return cells.indices.contains(column) ? cells[column] : ""
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let tableColumn, let column = Int(tableColumn.identifier.rawValue), rows.indices.contains(row) else { return nil }
            let identifier = NSUserInterfaceItemIdentifier("cell")
            let field = tableView.makeView(withIdentifier: identifier, owner: nil) as? CellField ?? { () -> CellField in
                let field = CellField(frame: .zero)
                field.identifier = identifier
                field.isBezeled = false
                field.isBordered = false
                field.drawsBackground = false
                field.lineBreakMode = .byTruncatingTail
                field.cell?.usesSingleLineMode = false
                field.delegate = self
                return field
            }()
            field.place = rows[row]
            field.column = column
            field.epoch = model.epoch
            let text = value(place: field.place, column: column)
            field.isEditable = parent.set != nil
            field.isSelectable = true
            field.font = NSFont.systemFont(ofSize: (12 * parent.scale).rounded())
            field.stringValue = text
            field.toolTip = text.count > 40 ? String(text.prefix(2000)) : nil
            field.maximumNumberOfLines = 1
            return field
        }

        func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
            guard let column = Int(tableColumn.identifier.rawValue) else { return }
            parent.model.sort(by: column)
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !reloading, let view = notification.object as? NSTableView else { return }
            let chosen = view.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0] : nil }
            if chosen != parent.selected { parent.selected = chosen }
        }

        /// Puts what the field holds into the row it was drawn for.
        private func commit(_ field: CellField) {
            guard field.epoch == model.epoch, let set = parent.set,
                  let text = parent.model.set(field.stringValue, row: field.place, column: field.column) else { return }
            set(text)
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? CellField, parent.set != nil else { return }
            guard field.stringValue != value(place: field.place, column: field.column) else {
                parent.typing?(nil)
                return
            }
            parent.typing?({ [weak self, weak field] in
                if let self, let field { self.commit(field) }
            })
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let field = notification.object as? CellField, let view = field.enclosingTable else { return }
            commit(field)
            parent.typing?(nil)
            // What was held back while it was typed in.
            DispatchQueue.main.async { [weak self, weak view] in
                if let self, let view { self.draw(view) }
            }
        }

        /// Return goes down a cell; with Shift or Option it starts a new line in this one.
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)), let view = control.enclosingTable else { return false }
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                textView.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            let row = view.row(for: control), column = view.column(for: control)
            view.window?.makeFirstResponder(view)
            if row >= 0, column >= 0, row + 1 < rows.count {
                view.selectRowIndexes(IndexSet(integer: row + 1), byExtendingSelection: false)
                view.scrollRowToVisible(row + 1)
                view.editColumn(column, row: row + 1, with: nil, select: true)
            }
            return true
        }

        /// The selected rows as tab-separated text, which spreadsheets take.
        func copySelection() {
            guard let table = model.table else { return }
            let width = table.header.count
            let lines = parent.selected.compactMap { place -> String? in
                guard table.rows.indices.contains(place) else { return nil }
                return (0..<width).map { column in
                    value(place: place, column: column).replacingOccurrences(of: "\t", with: " ")
                        .replacingOccurrences(of: "\n", with: " ")
                }.joined(separator: "\t")
            }
            guard !lines.isEmpty else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        }
    }
}

/// A cell that knows which row and column of the table it shows.
private final class CellField: NSTextField {
    var place = -1
    var column = -1
    var epoch = 0
}

private final class CopyingTable: NSTableView {
    var copyRows: () -> Void = {}
    @objc func copy(_ sender: Any?) { copyRows() }
}

private extension NSView {
    var enclosingTable: NSTableView? {
        var view = superview
        while let current = view {
            if let table = current as? NSTableView { return table }
            view = current.superview
        }
        return nil
    }
}
