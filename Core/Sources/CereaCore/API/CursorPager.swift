import Foundation

/// A list read page by page. Items are kept once each, by id.
///
/// The list can change meanwhile: what a later page repeats is updated where it is; what was added
/// or moved to the top comes with `refresh`. When the server no longer takes the cursor, the list is
/// read again from the start, at least as far as it had been read.
public actor CursorPager<Item: Decodable & Sendable & Identifiable> where Item.ID: Sendable {
    public typealias Fetch = @Sendable (_ cursor: String?) async throws -> Page<Item>

    private let fetch: Fetch
    public private(set) var items: [Item] = []
    private var cursor: String?
    private var started = false
    /// Calls take turns: two at once would add the same page twice.
    private var busy: Task<Void, Never>?

    public init(fetch: @escaping Fetch) { self.fetch = fetch }

    public var hasMore: Bool { !started || cursor != nil }

    /// The next page, added. Returns the whole list.
    @discardableResult
    public func loadMore() async throws -> [Item] {
        try await alone { try await self.more() }
    }

    /// Reads again from the start, as far as was read, and replaces the list: what changed, moved
    /// or went is then right. On a failure the list stays as it was.
    @discardableResult
    public func refresh() async throws -> [Item] {
        try await alone { try await self.restart(atLeast: max(1, self.items.count)) }
    }

    private func alone(_ body: @escaping () async throws -> Void) async throws -> [Item] {
        while let busy { await busy.value }
        let task = Task { try await body() }
        busy = Task { _ = await task.result; self.busy = nil }
        try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        return items
    }

    private func more() async throws {
        guard hasMore else { return }
        do {
            let page = try await fetch(cursor)
            add(page.items, to: &items)
            cursor = page.nextCursor
            started = true
        } catch let error as APIError where error.code == .invalid_cursor && cursor != nil {
            // Start again, and go one page further than before.
            try await restart(atLeast: items.count + 1)
        }
    }

    private func restart(atLeast count: Int) async throws {
        var fresh: [Item] = []
        var next: String?
        var restarts = 0
        var done = false
        while !done {
            do {
                let page = try await fetch(next)
                add(page.items, to: &fresh)
                // A server that repeats a cursor would go on for ever.
                done = page.nextCursor == nil || page.nextCursor == next
                next = page.nextCursor
                if fresh.count >= count { done = true }
            } catch let error as APIError where error.code == .invalid_cursor && next != nil && restarts < 3 {
                restarts += 1
                (fresh, next) = ([], nil)
            }
        }
        items = fresh
        cursor = next
        started = true
    }

    private func add(_ new: [Item], to list: inout [Item]) {
        var at: [Item.ID: Int] = [:]
        for (i, item) in list.enumerated() { at[item.id] = i }
        for item in new {
            if let i = at[item.id] { list[i] = item } else {
                at[item.id] = list.count
                list.append(item)
            }
        }
    }
}
