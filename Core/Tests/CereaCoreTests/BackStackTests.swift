import XCTest
@testable import CereaCore

final class BackStackTests: XCTestCase {
    private func go(_ stack: inout BackStack<String>, _ from: String?, _ to: String?) {
        stack.note(from: from, to: to, same: { $0.first == $1.first })
    }

    func testBackGoesTheWayTheUserCame() {
        var stack = BackStack<String>()
        go(&stack, nil, "list")
        XCTAssertNil(stack.last)
        go(&stack, "list", "a1")
        // Another version of the same thing is not somewhere else.
        go(&stack, "a1", "a2")
        go(&stack, "a2", "b")
        XCTAssertEqual(stack.items, ["list", "a2"])
        go(&stack, "b", "a2")
        XCTAssertEqual(stack.items, ["list"])
        go(&stack, "a2", "list")
        XCTAssertEqual(stack.items, [])
    }

    func testClosingForgetsAndTheStackIsBounded() {
        var stack = BackStack<String>()
        let names = (0..<40).map { String(Character(UnicodeScalar(65 + $0)!)) }
        for (from, to) in zip(names, names.dropFirst()) { go(&stack, from, to) }
        XCTAssertEqual(stack.items.count, 20)
        XCTAssertEqual(stack.last, names[38])
        go(&stack, names[39], nil)
        XCTAssertNil(stack.last)
    }
}
