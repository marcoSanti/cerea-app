import XCTest
@testable import CereaCore

final class MessageTreeTests: XCTestCase {
    private func m(_ id: String, _ parent: String?, _ children: [String] = [], at: Int) -> Message {
        var message = Message(id: id, parentId: parent, children: children, role: .user)
        message.createdAt = String(format: "2026-12-22T10:00:%02d.000Z", at)
        return message
    }

    /// root → u1 → (a1, a2 → u2 → b1, a3), and a second first message r2.
    private var all: [Message] {
        [m("root", nil, ["u1"], at: 0), m("u1", "root", ["a1", "a2", "a3"], at: 1), m("a1", "u1", at: 2),
         m("a2", "u1", ["u2"], at: 3), m("u2", "a2", ["b1"], at: 4), m("b1", "u2", at: 5), m("a3", "u1", at: 6)]
    }

    func testPagesNewestFirstGiveTheSameTreeAsAllAtOnce() {
        let newestFirst = Array(all.reversed())
        var tree = MessageTree()
        for start in stride(from: 0, to: newestFirst.count, by: 2) {
            tree.insert(Array(newestFirst[start..<min(start + 2, newestFirst.count)]))
        }
        XCTAssertEqual(tree, MessageTree(all))
        XCTAssertEqual(tree.children(of: "u1"), ["a1", "a2", "a3"])
        XCTAssertEqual(tree.defaultLeaf(), "a3")
    }

    /// u1 was answered twice (a1, then a2); the user went back to a1 and wrote on.
    func testTheDefaultIsFromTheNewestMessageWhetherOrNotTheStartIsLoaded() {
        let all = [m("u1", nil, ["a1", "a2"], at: 0), m("a1", "u1", ["u2"], at: 1), m("a2", "u1", at: 2),
                   m("u2", "a1", ["b2"], at: 3), m("b2", "u2", at: 4)]
        XCTAssertEqual(MessageTree(all).defaultLeaf(), "b2")
        XCTAssertEqual(MessageTree(Array(all.dropFirst())).defaultLeaf(), "b2")
    }

    func testPathSiblingsAndSwitching() {
        let tree = MessageTree(all)
        XCTAssertEqual(tree.path(to: "b1").messages.map(\.id), ["root", "u1", "a2", "u2", "b1"])
        XCTAssertTrue(tree.path(to: "b1").complete)
        XCTAssertEqual(tree.position(of: "a2")?.index, 2)
        XCTAssertEqual(tree.position(of: "a2")?.count, 3)
        XCTAssertEqual(tree.position(of: "root")?.count, 1)
        XCTAssertEqual(tree.sibling(of: "a2", offset: -1), "a1")
        XCTAssertNil(tree.sibling(of: "a3", offset: 1))
        XCTAssertEqual(tree.newestLeaf(under: "a2"), "b1")
        XCTAssertNil(tree.position(of: "nobody"))
    }

    func testWithOnlyTheNewestPageLoaded() {
        let tree = MessageTree(Array(all.reversed().prefix(3)))
        let path = tree.path(to: "b1")
        XCTAssertEqual(path.messages.map(\.id), ["u2", "b1"])
        XCTAssertFalse(path.complete)
        XCTAssertEqual(tree.defaultLeaf(), "a3")
        XCTAssertFalse(tree.path(to: "nobody").complete)
    }

    func testAReplacedMessageAndARemovedBranch() {
        var tree = MessageTree(all)
        var changed = m("a3", "u1", at: 6)
        changed.parts = [MessagePart(id: "p0", type: .text, text: "new")]
        tree.insert([changed])
        XCTAssertEqual(tree["a3"]?.parts.first?.text, "new")
        XCTAssertEqual(tree.children(of: "u1"), ["a1", "a2", "a3"])
        tree.remove("a2")
        XCTAssertEqual(tree.count, 4)
        XCTAssertNil(tree["b1"])
        XCTAssertEqual(tree.children(of: "u1"), ["a1", "a3"])
        XCTAssertEqual(tree.position(of: "a3")?.count, 2)
    }

    func testANewBranchBeforeTheParentIsReadAgain() {
        var tree = MessageTree(all)
        tree.insert([m("a4", "u1", at: 9)])
        XCTAssertEqual(tree.children(of: "u1"), ["a1", "a2", "a3", "a4"])
        XCTAssertEqual(tree.siblings(of: "a4"), ["a1", "a2", "a3", "a4"])
        XCTAssertEqual(tree.defaultLeaf(), "a4")
    }

    func testACycleDoesNotHang() {
        let tree = MessageTree([m("x", "y", ["y"], at: 0), m("y", "x", ["x"], at: 1)])
        XCTAssertEqual(tree.path(to: "x").messages.count, 2)
        _ = tree.newestLeaf(under: "x")
        var removing = tree
        removing.remove("x")
        XCTAssertEqual(removing.count, 0)
    }
}

final class ByteCacheTests: XCTestCase {
    func testKeepsTheMostRecentlyUsedWithinItsSize() {
        let cache = ByteCache(limit: 10)
        cache["a"] = Data(count: 4)
        cache["b"] = Data(count: 4)
        _ = cache["a"]
        cache["c"] = Data(count: 4)
        XCTAssertNil(cache["b"])
        XCTAssertNotNil(cache["a"])
        XCTAssertEqual(cache.byteCount, 8)
        cache["a"] = Data(count: 1)
        XCTAssertEqual(cache.byteCount, 5)
        cache["huge"] = Data(count: 11)
        XCTAssertNil(cache["huge"])
        cache.removeAll()
        XCTAssertEqual(cache.byteCount, 0)
    }
}
