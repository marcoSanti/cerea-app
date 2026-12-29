#if os(macOS) || os(Linux)
import Foundation
import Observation

/// A table of a document while it is edited as a grid. The editor holds it, so that what is typed
/// in the grid counts as unsaved and goes with the edit, also where the grid is taken off the screen.
@MainActor
@Observable
public final class TableEditing: Identifiable {
    public struct Column: Identifiable, Sendable {
        public let id = UUID()
        /// Which column of the table it was; nil for a new one.
        public fileprivate(set) var from: Int?
    }

    public struct Row: Identifiable, Sendable {
        public let id = UUID()
        public var cells: [UUID: String]
    }

    public private(set) var table: MarkdownTable
    /// The first row is the header.
    public var rows: [Row]
    public private(set) var columns: [Column]
    @ObservationIgnored private var startCells: [[String]] = []
    @ObservationIgnored private var startFrom: [Int?] = []

    public init(_ table: MarkdownTable) {
        self.table = table
        // A row with more cells than the header: its column is there too, so that nothing is dropped.
        let width = table.cells.map(\.count).max() ?? 0
        let columns = (0..<width).map { Column(from: $0 < table.columns ? $0 : nil) }
        self.columns = columns
        rows = table.cells.map { cells in
            Row(cells: Dictionary(uniqueKeysWithValues: columns.enumerated().map { index, column in
                (column.id, index < cells.count ? cells[index] : "")
            }))
        }
        startCells = cells
        startFrom = from
    }

    public var cells: [[String]] { rows.map { row in columns.map { row.cells[$0.id] ?? "" } } }
    private var from: [Int?] { columns.map(\.from) }
    public var changed: Bool { cells != startCells || from != startFrom }

    public func addRow() { rows.append(Row(cells: [:])) }
    public func addColumn() { columns.append(Column(from: nil)) }
    public func removeRow(_ id: UUID) {
        if id != rows.first?.id { rows.removeAll { $0.id == id } }
    }
    public func removeColumn(_ id: UUID) {
        if columns.count > 1 { columns.removeAll { $0.id == id } }
    }

    /// The table as the grid has it, to copy.
    public var markdown: String {
        (changed ? table.rewritten(cells, from: from) : nil) ?? table.source
    }

    public enum Outcome: Equatable, Sendable {
        case unchanged
        case change(MarkdownEditing.Change)
        /// The table is not in the text as it was: nothing of it can be replaced.
        case gone
    }

    public func outcome(in text: String) -> Outcome {
        guard changed else { return .unchanged }
        guard MarkdownTable.at(table.location, in: text) == table,
              let new = table.rewritten(cells, from: from) else { return .gone }
        return .change(MarkdownEditing.Change(location: table.location, length: table.length, replacement: new,
                                              selectionLocation: table.location, selectionLength: 0))
    }

    /// The grid was written into `text` while it stays open: it goes on from the table there.
    func written(into text: String) -> Bool {
        guard let now = MarkdownTable.at(table.location, in: text) else { return false }
        table = now
        for index in columns.indices { columns[index].from = index }
        startCells = cells
        startFrom = from
        return true
    }
}
#endif
