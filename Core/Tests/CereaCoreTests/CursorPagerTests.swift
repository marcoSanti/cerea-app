import XCTest
@testable import CereaCore

final class CursorPagerTests: XCTestCase {
    struct Item: Decodable, Sendable, Identifiable, Equatable { var id: String; var v = 0 }

    /// A list paged by "after this id", as the server's: a deleted id is `invalid_cursor`.
    final class List: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [Item]
        private var calls: [String?] = []
        var fail: APIError?
        init(_ ids: [String]) { stored = ids.map { Item(id: $0) } }
        var items: [Item] {
            get { lock.lock(); defer { lock.unlock() }; return stored }
            set { lock.lock(); stored = newValue; lock.unlock() }
        }
        var asked: [String?] { lock.lock(); defer { lock.unlock() }; return calls }

        func page(_ cursor: String?) throws -> Page<Item> {
            lock.lock(); defer { lock.unlock() }
            calls.append(cursor)
            if let fail { throw fail }
            var from = 0
            if let cursor {
                guard let at = stored.firstIndex(where: { $0.id == cursor }) else {
                    throw APIError(status: 400, code: Open(.invalid_cursor))
                }
                from = at + 1
            }
            let page = Array(stored.dropFirst(from).prefix(2))
            return Page(items: page, nextCursor: from + page.count < stored.count ? page.last?.id : nil)
        }
    }

    private func pager(_ list: List) -> CursorPager<Item> { CursorPager { try list.page($0) } }

    func testReadsToTheEndOnce() async throws {
        let list = List(["a", "b", "c", "d", "e"])
        let pager = pager(list)
        var items: [Item] = []
        for _ in 0..<5 { items = try await pager.loadMore() }
        XCTAssertEqual(items.map(\.id), ["a", "b", "c", "d", "e"])
        let more = await pager.hasMore
        XCTAssertFalse(more)
        XCTAssertEqual(list.asked, [nil, "b", "d"])
    }

    func testWhatMovesOrIsAddedMeanwhileIsNotDuplicated() async throws {
        let list = List(["a", "b", "c", "d"])
        let pager = pager(list)
        try await pager.loadMore()
        // "a" moves down and "x" comes on top.
        list.items = [Item(id: "x"), Item(id: "b"), Item(id: "c"), Item(id: "a", v: 1), Item(id: "d")]
        var items = try await pager.loadMore()
        items = try await pager.loadMore()
        XCTAssertEqual(items.map(\.id), ["a", "b", "c", "d"])
        XCTAssertEqual(items[0].v, 1)
        items = try await pager.refresh()
        XCTAssertEqual(items.map(\.id), ["x", "b", "c", "a"])
        items = try await pager.loadMore()
        XCTAssertEqual(items.map(\.id), ["x", "b", "c", "a", "d"])
    }

    func testARefusedCursorStartsAgainAndLosesNothing() async throws {
        let list = List(["a", "b", "c", "d", "e", "f"])
        let pager = pager(list)
        try await pager.loadMore()
        try await pager.loadMore()
        list.items.removeAll { $0.id == "d" || $0.id == "b" }
        let items = try await pager.loadMore()
        XCTAssertEqual(items.map(\.id), ["a", "c", "e", "f"])
    }

    func testAFailureLeavesTheListAsItWas() async throws {
        let list = List(["a", "b", "c"])
        let pager = pager(list)
        try await pager.loadMore()
        list.fail = APIError(status: 503, code: Open(.unavailable))
        for body in [{ try await pager.refresh() }, { try await pager.loadMore() }] {
            do { _ = try await body(); XCTFail("no error") }
            catch { XCTAssertEqual((error as? APIError)?.status, 503) }
        }
        let items = await pager.items
        XCTAssertEqual(items.map(\.id), ["a", "b"])
        list.fail = nil
        let all = try await pager.loadMore()
        XCTAssertEqual(all.count, 3)
    }

    func testCallsAtOnceTakeTurns() async throws {
        let list = List((0..<20).map(String.init))
        let pager = pager(list)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 { group.addTask { _ = try? await pager.loadMore() } }
        }
        let items = await pager.items
        XCTAssertEqual(items.map(\.id), (0..<16).map(String.init))
    }

    func testAnEmptyList() async throws {
        let pager = pager(List([]))
        let items = try await pager.refresh()
        XCTAssertTrue(items.isEmpty)
        let more = await pager.hasMore
        XCTAssertFalse(more)
    }
}
