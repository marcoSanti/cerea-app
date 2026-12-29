#if os(macOS) || os(Linux)
import Foundation
import Observation

/// A table on screen: read, filtered and sorted once for each change, a large one off the main
/// thread. Rows are named by their place in the table, so an edit lands in the row it was made in,
/// however they are shown.
@MainActor
@Observable
public final class TableModel {
    /// Nil until it is read, or when the text is not a table.
    public private(set) var table: CSVTable?
    /// The places of the rows shown, in order.
    public private(set) var rows: [Int] = []
    /// Another text is being read: nothing can be changed.
    public private(set) var reading = false
    /// Counts what changed of `table` or `rows`.
    public private(set) var revision = 0
    /// Counts the texts read and the rows removed: after one, a place held from before means
    /// another row.
    public private(set) var epoch = 0
    public var filter = "" {
        didSet { if filter != oldValue { arrange() } }
    }
    public private(set) var sortColumn: Int? = nil
    public private(set) var ascending = true
    @ObservationIgnored private var source: String? = nil
    @ObservationIgnored private var work: Task<Void, Never>? = nil
    @ObservationIgnored private var round = 0
    /// Text up to this many bytes is done at once; more would hold up the screen.
    @ObservationIgnored private let atOnce: Int

    public init(atOnce: Int = 50_000) { self.atOnce = atOnce }

    private var small: Bool { (source?.utf8.count ?? 0) <= atOnce }

    /// Reads the text, unless it is the one here already.
    public func load(_ text: String, separator: Unicode.Scalar = ",") {
        guard text != source else { return }
        source = text
        epoch += 1
        reading = true
        arrange(parsing: (text, separator))
    }

    /// Up, down, then as written.
    public func sort(by column: Int) {
        if sortColumn != column { sortColumn = column; ascending = true }
        else if ascending { ascending = false }
        else { sortColumn = nil; ascending = true }
        arrange()
    }

    /// Until what was asked for is done.
    public func settle() async {
        while let running = work { await running.value }
    }

    private func arrange(parsing: (text: String, separator: Unicode.Scalar)? = nil) {
        // A text still being read is read again, with the order asked for now.
        let parsing = parsing ?? (reading ? source.map { ($0, separator) } : nil)
        if let parsing { separator = parsing.separator }
        round += 1
        work?.cancel()
        work = nil
        let round = round, table = table, filter = filter, column = sortColumn, ascending = ascending
        let make: @Sendable () -> (CSVTable?, [Int]) = {
            let next = parsing.map { CSVTable.parse($0.text, separator: $0.separator) } ?? table
            return (next, next?.shown(filter: filter, column: column, ascending: ascending) ?? [])
        }
        if small { return take(make(), round: round) }
        work = Task { [weak self] in
            let made = await Task.detached(priority: .userInitiated, operation: make).value
            self?.take(made, round: round)
        }
    }

    @ObservationIgnored private var separator: Unicode.Scalar = ","

    private func take(_ made: (CSVTable?, [Int]), round: Int) {
        guard round == self.round else { return }
        table = made.0
        rows = made.1
        reading = false
        work = nil
        revision += 1
    }

    // MARK: Edits. Each returns the table's new text, or nil when nothing changed.

    public func set(_ value: String, row: Int, column: Int) -> String? {
        guard !reading, var next = table, next.rows.indices.contains(row), column >= 0, column < next.header.count,
              next.rows[row][column] != value else { return nil }
        next.rows[row][column] = value
        let text = keep(next)
        // Filtered and sorted as it now is.
        arrange()
        return text
    }

    /// The new row is shown at the end, whatever the filter.
    public func addRow() -> String? {
        guard !reading, var next = table else { return nil }
        next.rows.append(Array(repeating: "", count: next.header.count))
        let text = keep(next)
        show(rows + [next.rows.count - 1])
        return text
    }

    public func delete(_ places: Set<Int>) -> String? {
        guard !reading, var next = table, !places.isEmpty else { return nil }
        var moved: [Int: Int] = [:]
        var kept: [[String]] = []
        for (place, row) in next.rows.enumerated() where !places.contains(place) {
            moved[place] = kept.count
            kept.append(row)
        }
        guard kept.count < next.rows.count else { return nil }
        next.rows = kept
        epoch += 1
        let text = keep(next)
        show(rows.compactMap { moved[$0] })
        return text
    }

    private func keep(_ next: CSVTable) -> String {
        // An order still being made is of the table before.
        round += 1
        work?.cancel()
        work = nil
        table = next
        let text = next.text()
        source = text
        revision += 1
        return text
    }

    private func show(_ places: [Int]) {
        rows = places
        revision += 1
    }
}
#endif
