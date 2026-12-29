import XCTest
@testable import CereaCore

final class ChatOpeningTests: XCTestCase {
    private func pane(_ chosen: String?, _ shown: String?, ready: Bool = false, failed: Bool = false,
                      waited: Bool = false) -> ChatOpening {
        ChatOpening.of(chosen: chosen, shown: shown, ready: ready, failed: failed, waited: waited)
    }

    func testAChatThatIsThereShowsAtOnce() {
        XCTAssertEqual(pane("a", "a", ready: true), .transcript)
        XCTAssertEqual(pane(nil, nil, ready: true), .transcript)
        XCTAssertEqual(pane("a", "a", failed: true), .failed)
    }

    func testLoadingIsSaidOnlyAfterAMoment() {
        XCTAssertEqual(pane("a", "a"), .held)
        XCTAssertEqual(pane("a", "a", waited: true), .loading)
    }

    func testAnotherChatIsDrawnAtOnce() {
        XCTAssertTrue(ChatOpening.redrawMayWait(streaming: true, open: "a", drawn: "a"))
        XCTAssertFalse(ChatOpening.redrawMayWait(streaming: true, open: "b", drawn: "a"))
        XCTAssertFalse(ChatOpening.redrawMayWait(streaming: true, open: nil, drawn: "a"))
        XCTAssertFalse(ChatOpening.redrawMayWait(streaming: false, open: "a", drawn: "a"))
    }

    func testAnotherChatsMessagesAreNeverShown() {
        XCTAssertEqual(pane("b", "a", ready: true), .held)
        XCTAssertEqual(pane("b", "a", ready: true, waited: true), .loading)
        XCTAssertEqual(pane("b", "a", failed: true), .held)
        XCTAssertEqual(pane(nil, "a", ready: true), .held)
    }
}
