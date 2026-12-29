import XCTest
@testable import CereaCore

final class WorkFoldTests: XCTestCase {
    func testFinishedWellIsPutAway() {
        XCTAssertEqual(WorkFold.of(state: "done", archived: nil), .completed)
        XCTAssertEqual(WorkFold.of(state: "completed", archived: false), .completed)
    }

    func testWhatMayNeedTheUserStaysInView() {
        for state in ["running", "waiting", "needs_user", "failed", "cancelled", "interrupted", "stopped", "new"] {
            XCTAssertEqual(WorkFold.of(state: state, archived: nil), .open, state)
        }
    }

    func testArchivedWins() {
        XCTAssertEqual(WorkFold.of(state: "done", archived: true), .archived)
        XCTAssertEqual(WorkFold.of(state: "failed", archived: true), .archived)
    }
}
