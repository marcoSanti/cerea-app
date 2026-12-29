#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// What a page can't do by sending much, or by words that are not seen; no server.
final class McpAppLimitsTests: XCTestCase {
    func testABurstAndThenSoManyASecond() {
        var bucket = McpAppBucket(capacity: 3, perSecond: 2)
        for _ in 0..<3 { XCTAssertTrue(bucket.take(at: 10)) }
        XCTAssertFalse(bucket.take(at: 10))
        XCTAssertTrue(bucket.take(at: 10.6))
        XCTAssertFalse(bucket.take(at: 10.7))
        for _ in 0..<3 { XCTAssertTrue(bucket.take(at: 100)) }
        XCTAssertFalse(bucket.take(at: 100), "no more than the burst, however long it was silent")
    }

    func testTheRelayHoldsTheSameLimits() {
        let script = McpAppDocument.relayScript
        XCTAssertTrue(script.contains("var burst=300, rate=100, most=1048576,"), script)
        XCTAssertTrue(script.contains("if(tokens<1) return flood();"))
        XCTAssertTrue(script.contains("new TextEncoder().encode(text).length>most)) return flood();"))
    }

    func testEveryCharacterOfAnArgumentIsSeen() {
        let hidden = "a\u{202E}b\u{200B}c\u{2066}d\u{2028}e\u{2029}f\u{FEFF}g\u{E0041}h\u{85}i\u{3164}j"
        XCTAssertEqual(VisibleText.escaped(hidden),
                       #"a\u202Eb\u200Bc\u2066d\u2028e\u2029f\uFEFFg\uDB40\uDC41h\u0085i\u3164j"#)
        XCTAssertEqual(VisibleText.escaped("è 日本 👍\n\tx"), "è 日本 👍\\u000A\\u0009x")
        XCTAssertEqual(VisibleText.escaped("{\n}", newlines: true), "{\n}")
    }

    func testACapCountsScalars() {
        // One character, many scalars.
        let stacked = "e" + String(repeating: "\u{301}", count: 10_000)
        XCTAssertEqual(stacked.count, 1)
        XCTAssertEqual(VisibleText.capped(stacked, scalars: 100).unicodeScalars.count, 100)
    }

    func testPagesNearOrAskingStayAndAFewOfTheLastSeen() {
        var keeper = McpAppKeeper()
        for n in 1...7 {
            keeper.seen("\(n)", near: true)
            keeper.started("\(n)")
        }
        XCTAssertEqual(keeper.release(holding: []), [], "all near")
        for n in 1...6 { keeper.seen("\(n)", near: false) }
        // 1 asks something; 2 was left longest ago, then 3.
        XCTAssertEqual(keeper.release(holding: ["1"]), ["2", "3", "4"])
        XCTAssertEqual(keeper.running, ["7", "1", "5", "6"])
        // Seen again, it is the last to go.
        keeper.seen("1", near: true)
        keeper.seen("1", near: false)
        keeper.started("8")
        XCTAssertEqual(keeper.release(holding: []), ["5"])
    }

    func testAUsedPageStaysUntilTheHardLimit() {
        var keeper = McpAppKeeper()
        for n in 1...6 { keeper.started("\(n)") }
        XCTAssertEqual(keeper.release(holding: [], used: ["1", "2"]), ["3", "4"])
        XCTAssertEqual(keeper.running, ["1", "2", "5", "6"])
        for n in 7...16 { keeper.started("\(n)") }
        let used = Set(keeper.running)
        // Fourteen run, all used; 1 has a call under way.
        XCTAssertEqual(keeper.release(holding: ["1"], used: used), ["2", "5"])
        XCTAssertEqual(keeper.running.count, McpAppKeeper.hardLimit)
    }

    func testTheWheelMovesTheChatUnlessThePageCanUseIt() {
        XCTAssertTrue(McpAppScroll.goesToPage(dx: 5, dy: 1, room: []), "sideways")
        XCTAssertFalse(McpAppScroll.goesToPage(dx: 0, dy: -3, room: []))
        XCTAssertFalse(McpAppScroll.goesToPage(dx: 1, dy: 3, room: .down), "at its top")
        XCTAssertTrue(McpAppScroll.goesToPage(dx: 1, dy: 3, room: .up))
        XCTAssertTrue(McpAppScroll.goesToPage(dx: 0, dy: -3, room: [.up, .down]))
    }

    func testFrameHostsAreNotGivenToAPage() {
        let app = McpApp.example(network: .init(connect: ["https://api.other.net"], frames: ["https://video.other.net"]))
        let policy = McpAppDocument.policy(app, ownOrigins: [])
        XCTAssertEqual(policy.frameDomains, [])
        XCTAssertEqual(policy.networkHostAllowList, ["api.other.net"])
        XCTAssertTrue(policy.contentSecurityPolicy.contains("frame-src 'none'"))
    }

    func testAPageIsTheSameOnceTheServerHasCutItsData() {
        let app = McpApp.example()
        let live = LiveApp(conversationID: "c", messageID: "m", callID: "call", app: app, input: ["q": .string("all of it")])
        var later = live
        later.input = ["q": .string("all")]
        later.app.input = ["q": .string("all")]
        later.truncated = true
        later.content = [.string("cut")]
        XCTAssertNotEqual(live, later)
        XCTAssertTrue(later.samePage(as: live))
        later.app.id = "another"
        XCTAssertFalse(later.samePage(as: live))
    }
}
#endif
