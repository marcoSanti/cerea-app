import XCTest
@testable import CereaCore

final class VisitHistoryTests: XCTestCase {
    func testBackAndForward() {
        var h = VisitHistory("chat")
        XCTAssertNil(h.goBack(from: "chat"))
        h.visit("computers"); h.visit("folder"); h.visit("session"); h.visit("session")
        XCTAssertEqual(h.goBack(from: "session"), "folder")
        XCTAssertEqual(h.goBack(from: "folder"), "computers")
        XCTAssertEqual(h.goForward(from: "computers"), "folder")
        XCTAssertTrue(h.canGoForward(from: "folder"))
        h.visit("tools")
        XCTAssertFalse(h.canGoForward(from: "tools"), "another way was taken")
        XCTAssertEqual(h.goBack(from: "tools"), "folder")
        XCTAssertEqual(h.goBack(from: "folder"), "computers")
        XCTAssertEqual(h.goBack(from: "computers"), "chat")
        XCTAssertFalse(h.canGoBack(from: "chat"))
    }

    /// What is shown changed without the user going anywhere.
    func testWhatIsShownCounts() {
        var h = VisitHistory("")
        h.visit("tools", from: "chat 1")
        XCTAssertEqual(h.goBack(from: "tools"), "chat 1")
        // The chat before is what is shown by itself now: back goes past it.
        h.visit("chat 2")
        h.visit("chat 3")
        XCTAssertEqual(h.goBack(from: "chat 2"), "chat 1")
    }

    func testDeletedAndRenamed() {
        var h = VisitHistory("a")
        h.visit("new"); h.visit("b"); h.visit("gone"); h.visit("b"); h.visit("c")
        h.rename("new", to: "made")
        h.forget("gone")
        XCTAssertEqual(h.goBack(from: "c"), "b")
        XCTAssertEqual(h.goBack(from: "b"), "made", "the two visits of b beside each other are one")
        XCTAssertEqual(h.goBack(from: "made"), "a")
    }

    /// A session opened from a chat is deleted, and the chat is shown again.
    func testNothingToGoBackToAfterADeletion() {
        var h = VisitHistory("chat")
        h.visit("session")
        h.forget("session")
        XCTAssertFalse(h.canGoBack(from: "chat"))
        XCTAssertNil(h.goBack(from: "chat"))
    }

    func testItDoesNotGrowForever() {
        var h = VisitHistory(0)
        for i in 1...200 { h.visit(i) }
        var steps = 0
        while h.goBack(from: h.current) != nil { steps += 1 }
        XCTAssertEqual(steps, 50)
    }
}
