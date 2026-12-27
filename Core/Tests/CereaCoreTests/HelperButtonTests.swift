import XCTest
@testable import CereaCore

final class HelperButtonTests: XCTestCase {
    func testFromWhichCereaSendingMovesHelpers() {
        for version in ["0.103.0", "0.103.0-rc.1", "0.110.2", "1.0.0", "v0.103.0"] {
            XCTAssertTrue(PageContext.sendingMovesHelpers(version: version), version)
        }
        for version in ["0.102.0", "0.97.3", "", "main", "main-2026.12", "build 20261227.1", "2026.12"] {
            XCTAssertFalse(PageContext.sendingMovesHelpers(version: version), version)
        }
    }
}
