import XCTest
@testable import CereaCore

final class RepeatCheckTests: XCTestCase {
    func testRequestsDuringARunAskForExactlyOneMore() {
        var check = RepeatCheck()
        XCTAssertTrue(check.request())
        XCTAssertFalse(check.request())
        XCTAssertFalse(check.request())
        XCTAssertTrue(check.finished())
        XCTAssertFalse(check.finished())
        // Then the next request runs again.
        XCTAssertTrue(check.request())
        XCTAssertFalse(check.finished())
    }

    func testARequestDuringTheSecondRunIsNotLost() {
        var check = RepeatCheck()
        _ = check.request()
        _ = check.request()
        XCTAssertTrue(check.finished())
        XCTAssertFalse(check.request())
        XCTAssertTrue(check.finished())
        XCTAssertFalse(check.finished())
    }
}
