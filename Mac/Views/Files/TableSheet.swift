import CereaCore
import SwiftUI

/// The grid: cells to type in, rows and columns to add and take away. The first row is the header.
/// What is typed is kept by the editor (`TableEditing`).
struct TableSheet: View {
    let editor: DocumentEditor
    @Bindable var grid: TableEditing
    /// False when the table is not in the text as it was.
    let done: () -> Bool
    let cancel: () -> Void
    @State private var gone = false

    private var locked: Bool { editor.held || editor.state == .locked }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Edit Table")).textFont(15, .semibold).accessibilityAddTraits(.isHeader)
            ScrollView([.horizontal, .vertical]) {
                Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                    GridRow {
                        ForEach(grid.columns) { column in
                            removeButton(L("Delete Column")) { grid.removeColumn(column.id) }
                                .disabled(grid.columns.count < 2)
                        }
                    }
                    ForEach($grid.rows) { $row in
                        GridRow {
                            ForEach(grid.columns) { column in
                                TextField("", text: Binding(
                                    get: { row.cells[column.id] ?? "" }, set: { row.cells[column.id] = $0 }))
                                    .textFieldStyle(.roundedBorder).frame(width: 150)
                                    .font(row.id == grid.rows.first?.id ? .body.bold() : .body)
                                    .accessibilityLabel(L("Cell"))
                            }
                            removeButton(L("Delete Row")) { grid.removeRow(row.id) }
                                .opacity(row.id == grid.rows.first?.id ? 0 : 1)
                                .disabled(row.id == grid.rows.first?.id)
                        }
                    }
                }
                .padding(2)
            }
            .disabled(locked)
            if locked {
                note(L("The assistant is writing. You can edit again when it has finished."))
            } else if gone {
                note(L("The table changed meanwhile. Copy yours and put it in by hand."))
            }
            HStack(spacing: 8) {
                Button(L("Add Row")) { grid.addRow() }.disabled(locked)
                Button(L("Add Column")) { grid.addColumn() }.disabled(locked)
                Button(L("Copy Table")) { copyToPasteboard(grid.markdown) }
                Spacer(minLength: 0)
                Button(L("Cancel"), action: cancel).keyboardShortcut(.cancelAction)
                Button(L("Done")) { gone = !done() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(locked)
            }
        }
        .padding(20)
        .frame(minWidth: 460, idealWidth: 600, maxWidth: 900, minHeight: 260, idealHeight: 420, maxHeight: 700)
    }

    private func note(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle").textFont(12).foregroundStyle(Color.inkMuted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func removeButton(_ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "minus.circle").foregroundStyle(Color.inkFaint)
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
}
