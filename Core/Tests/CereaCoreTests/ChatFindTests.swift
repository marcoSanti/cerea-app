import XCTest
@testable import CereaCore

final class ChatFindTests: XCTestCase {
    private func segment(_ message: String, _ text: String, _ n: Int = 0) -> FindSegment {
        FindSegment(message: message, place: message + "/\(n)", text: text)
    }

    func testRangesAreInCharactersAndIgnoreCaseAndAccents() {
        XCTAssertEqual(ChatFind.ranges(of: "cafe", in: "👩‍👩‍👧 Café, cafe, CAFE"), [2..<6, 8..<12, 14..<18])
        XCTAssertEqual(ChatFind.ranges(of: "aa", in: "aaaa"), [0..<2, 2..<4])
        XCTAssertEqual(ChatFind.ranges(of: "", in: "abc"), [])
        XCTAssertEqual(ChatFind.ranges(of: "x", in: ""), [])
    }

    func testCountsOverAllSegmentsAndStartsAtTheLast() {
        var find = ChatFind()
        find.update(query: "tea", segments: [segment("a", "tea and Tea"), segment("b", "no"), segment("c", "steam")])
        XCTAssertEqual(find.hits.count, 3)
        XCTAssertEqual(find.current, 2)
        XCTAssertEqual(find.hit?.message, "c")
        find.step(1)
        XCTAssertEqual(find.current, 0)
        XCTAssertEqual(find.hit?.ordinal, 0)
        find.step(-1)
        XCTAssertEqual(find.current, 2)
    }

    func testTheOneShownStaysWhenEarlierMessagesArrive() {
        var find = ChatFind()
        find.update(query: "tea", segments: [segment("b", "tea"), segment("c", "tea")])
        find.step(-1)
        XCTAssertEqual(find.hit?.message, "b")
        find.update(query: "tea", segments: [segment("a", "tea tea"), segment("b", "tea"), segment("c", "tea")])
        XCTAssertEqual(find.current, 2)
        XCTAssertEqual(find.hit?.message, "b")
    }

    func testAGoneHitAndNoHits() {
        var find = ChatFind()
        find.update(query: "tea", segments: [segment("a", "tea"), segment("b", "tea")])
        find.update(query: "tea", segments: [segment("a", "tea")])
        XCTAssertEqual(find.current, 0)
        find.update(query: "coffee", segments: [segment("a", "tea")])
        XCTAssertNil(find.current)
        XCTAssertNil(find.hit)
        find.step(1)
        XCTAssertNil(find.current)
    }

    func testNewWordsStartAtTheLastAgain() {
        var find = ChatFind()
        let segments = [segment("a", "teapot"), segment("b", "teapot")]
        find.update(query: "tea", segments: segments)
        find.step(1)
        find.update(query: "teap", segments: segments)
        XCTAssertEqual(find.current, 1)
    }

    func testASessionsFoldsCarryItsKey() {
        XCTAssertEqual(ChatFind.foldKey(prefix: "", place: "m/i"), "/m/i")
        XCTAssertEqual(ChatFind.foldKey(prefix: "agent/c/a", place: "m/i"), "/agent/c/a/m/i")
    }

    func testOnlyWhatChangedIsReadAgain() async {
        let scanner = FindScanner()
        let first = [segment("a", "tea")], second = [segment("b", "tea")]
        var hits = await scanner.hits(query: "tea", messages: [first, second])
        XCTAssertEqual(hits.map(\.message), ["a", "b"])
        hits = await scanner.hits(query: "tea", messages: [first, [segment("b", "tea, more tea")]])
        XCTAssertEqual(hits.map(\.message), ["a", "b", "b"])
        var reads = await scanner.reads
        XCTAssertEqual(reads, 3)
        hits = await scanner.hits(query: "more", messages: [first, [segment("b", "tea, more tea")]])
        XCTAssertEqual(hits.count, 1)
        reads = await scanner.reads
        XCTAssertEqual(reads, 5)
    }

    func testTypingAndStreamingWait() {
        XCTAssertEqual(FindPacing.delay(typed: true, streaming: true), 0.2)
        XCTAssertEqual(FindPacing.delay(typed: false, streaming: true), 0.5)
        XCTAssertEqual(FindPacing.delay(typed: false, streaming: false), 0)
    }
}
