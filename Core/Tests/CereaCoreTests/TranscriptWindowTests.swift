import XCTest
@testable import CereaCore

final class TranscriptWindowTests: XCTestCase {
    func testLongMessagesStillListAFew() {
        XCTAssertEqual(TranscriptWindow.start(before: 46, weight: 8_000) { _ in 9_000 }, 44)
    }

    func testShortMessagesListUntilTheyFillAView() {
        XCTAssertEqual(TranscriptWindow.start(before: 46, weight: 8_000) { _ in 500 }, 30)
        XCTAssertEqual(TranscriptWindow.start(before: 30, weight: 12_000) { _ in 500 }, 6)
    }

    func testASwitchOfTheFirstListedMessageListsTheChosenOne() {
        let before = ["u0", "a0", "u1", "a1", "u2", "a2"]
        // "a1", the first listed, is switched to another answer with nothing after it.
        XCTAssertEqual(TranscriptWindow.start(at: "a1", count: 3, previous: before, now: ["u0", "a0", "u1", "b1"]), 3)
        XCTAssertEqual(TranscriptWindow.start(at: "a1", count: 3, previous: before,
                                              now: ["u0", "a0", "u1", "b1", "v", "b", "w", "c"]), 3)
        XCTAssertEqual(TranscriptWindow.start(at: "u2", count: 2, previous: before, now: ["p", "u0"] + before), 6)
        XCTAssertEqual(TranscriptWindow.start(at: "u0", count: 6, previous: before, now: ["x0", "y0"]), 0)
    }

    func testAShortChatIsListedWhole() {
        XCTAssertEqual(TranscriptWindow.start(before: 3, weight: 8_000) { _ in 10 }, 0)
        XCTAssertEqual(TranscriptWindow.start(before: 0, weight: 8_000) { _ in 10 }, 0)
    }
}
