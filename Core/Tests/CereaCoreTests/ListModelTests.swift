import Foundation
import XCTest
@testable import CereaCore

final class ListModelTests: XCTestCase {
    private struct Row: Codable, Sendable, Identifiable, Equatable { var id: Int }

    /// Serves pages of one row; a page can be made to fail once.
    private actor Rows {
        var failing: String?
        func fail(_ cursor: String?) { failing = cursor }
        func page(_ cursor: String?) throws -> Page<Row> {
            if let failing, failing == cursor { self.failing = nil; throw URLError(.notConnectedToInternet) }
            let at = cursor.flatMap(Int.init) ?? 1
            return Page(items: [Row(id: at)], nextCursor: at < 5 ? String(at + 1) : nil)
        }
    }

    @MainActor private func list(_ rows: Rows) throws -> ListModel<Row> {
        let context = try XCTUnwrap(PageContext.sample())
        return ListModel(context) { try await rows.page($0) }
    }

    func testReadingAgainWhileReadingOnLeavesNoGap() async throws {
        let list = try await list(Rows())
        await list.load(); await list.more(); await list.more()
        async let again: Void = list.load()
        async let more: Void = list.more()
        _ = await (again, more)
        let ids = await list.items.map(\.id)
        XCTAssertEqual(ids, Array(1...ids.count))
        XCTAssertGreaterThanOrEqual(ids.count, 3)
    }

    func testAPageThatFailsCanBeAskedForAgain() async throws {
        let rows = Rows()
        let list = try await list(rows)
        await list.load()
        await rows.fail("2")
        await list.more()
        let (failed, has) = await (list.moreFailed, list.hasMore)
        XCTAssertNotNil(failed)
        XCTAssertTrue(has)
        await list.more()
        let (ids, after) = await (list.items.map(\.id), list.moreFailed)
        XCTAssertEqual(ids, [1, 2])
        XCTAssertNil(after)
    }
}
