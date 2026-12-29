import XCTest
@testable import CereaCore

final class EarlierMessagesTests: XCTestCase {
    func testAsksOnlyWithinAScreenOfTheTop() {
        XCTAssertTrue(EarlierMessages.wanted(offset: 0, viewport: 600, more: true, loading: false, failed: false))
        XCTAssertTrue(EarlierMessages.wanted(offset: 2400, viewport: 600, more: true, loading: false, failed: false))
        XCTAssertFalse(EarlierMessages.wanted(offset: 2401, viewport: 600, more: true, loading: false, failed: false))
    }

    func testDoesNotAskWhenThereIsNothingOrOneIsOnItsWayOrItFailed() {
        XCTAssertFalse(EarlierMessages.wanted(offset: 0, viewport: 600, more: false, loading: false, failed: false))
        XCTAssertFalse(EarlierMessages.wanted(offset: 0, viewport: 600, more: true, loading: true, failed: false))
        XCTAssertFalse(EarlierMessages.wanted(offset: 0, viewport: 600, more: true, loading: false, failed: true))
        XCTAssertFalse(EarlierMessages.wanted(offset: 0, viewport: 0, more: true, loading: false, failed: false))
    }

    func testKeepsWhatWasOnScreenWhereItWas() {
        // The first message stood 52 - 10 = 42 down the view; it is now 900 down the content.
        XCTAssertEqual(EarlierMessages.kept(moved: 900, first: 52, offset: 10), 858)
        // Scrolled past it: it stays above the view.
        XCTAssertEqual(EarlierMessages.kept(moved: 900, first: 52, offset: 300), 1148)
        XCTAssertEqual(EarlierMessages.kept(moved: 0, first: 52, offset: 0), 0)
    }

    func testAStepUnderAMovingHandWaitsUntilFewerScreensAreLeft() {
        func wanted(_ offset: Double, moving: Bool = false, waits: Bool = false) -> Bool {
            EarlierMessages.wanted(offset: offset, viewport: 600, more: true, loading: false, failed: false,
                                   moving: moving, waits: waits)
        }
        XCTAssertTrue(wanted(1500, moving: true))
        XCTAssertFalse(wanted(1501, moving: true))
        // A reply being written, a chat just opened: only what is about to be seen.
        XCTAssertTrue(wanted(600, waits: true))
        XCTAssertFalse(wanted(601, waits: true))
        XCTAssertFalse(wanted(601, moving: true, waits: true))
        XCTAssertLessThan(EarlierMessages.pause(moving: true), EarlierMessages.pause(moving: false))
    }

    func testThePlaceIsKeptFromTheEndAndFollowsTheHand() {
        var place = PlaceFromEnd(content: 3000, offset: 1000)
        // The user scrolls on before the older messages are there.
        XCTAssertNil(place.observe(content: 3000, offset: 900))
        XCTAssertEqual(place.observe(content: 3500, offset: 900), 1400)
        // Measured once more, taller still.
        XCTAssertEqual(place.observe(content: 3520, offset: 1400), 1420)
        XCTAssertNil(place.observe(content: 3520, offset: 1420))
        // At the end it stays at the end.
        var end = PlaceFromEnd(content: 1000, offset: 400)
        XCTAssertEqual(end.observe(content: 1600, offset: 400), 1000)
        // Never above the top.
        var short = PlaceFromEnd(content: 900, offset: 0)
        XCTAssertEqual(short.observe(content: 100, offset: 0), 0)
    }
}

final class PlaceAfterActTests: XCTestCase {
    func testAClickAfterTheStepsHeightDropsThePlaceAtOnce() {
        var place = PlaceFromEnd(content: 3000, offset: 1000)
        XCTAssertEqual(place.observe(content: 3500, offset: 1000), 1500)
        XCTAssertTrue(place.arrived)
        XCTAssertFalse(place.done)
        XCTAssertTrue(place.userActed())
    }

    func testAClickBeforeItKeepsThePlaceForThatHeightOnly() {
        var place = PlaceFromEnd(content: 3000, offset: 1000)
        XCTAssertFalse(place.userActed())
        XCTAssertNil(place.observe(content: 3000, offset: 900))
        XCTAssertFalse(place.done)
        XCTAssertEqual(place.observe(content: 3500, offset: 900), 1400)
        XCTAssertTrue(place.done)
    }

    func testAViewThatShowsAllOfAShortContentStaysAtTheEnd() {
        var place = PlaceFromEnd(content: 300, offset: 0, viewport: 600)
        XCTAssertNil(place.observe(content: 300, offset: 0))
        var long = PlaceFromEnd(content: 300, offset: 0, viewport: 600)
        XCTAssertEqual(long.observe(content: 900, offset: 0), 300)
        // Further up than a screen it is counted from the end as before.
        var up = PlaceFromEnd(content: 3000, offset: 1000, viewport: 600)
        XCTAssertEqual(up.observe(content: 3500, offset: 1000), 1500)
    }

    func testStepsAreLargerWhereTheViewIsPutBackByMessage() {
        func exact(_ listed: Int, live: Bool = false, going: Bool = false) -> Bool {
            EarlierMessages.keepsFromEnd(listed: listed, lazyAbove: 200, live: live, going: going)
        }
        XCTAssertTrue(exact(200))
        XCTAssertFalse(exact(201))
        XCTAssertFalse(exact(10, live: true))
        XCTAssertFalse(exact(10, going: true))
        XCTAssertGreaterThan(TranscriptWindow.largeStep, TranscriptWindow.step)
    }
}

final class TranscriptStampTests: XCTestCase {
    private func stamp(_ ids: [String], blocks: Int = 1, pictures: Int = 0, scale: Double = 1) -> TranscriptStamp {
        TranscriptStamp(rows: ids.map { .init(id: $0, blocks: blocks, pictures: pictures) }, scale: scale)
    }

    func testOlderMessagesAreToldFromNewContent() {
        let old = stamp(["c", "d"])
        XCTAssertEqual(stamp(["c", "d"]).change(from: old), .none)
        XCTAssertEqual(stamp(["a", "b", "c", "d"]).change(from: old), .older)
        XCTAssertEqual(stamp(["c", "d", "e"]).change(from: old), .other)
        XCTAssertEqual(stamp(["b", "c", "d", "e"]).change(from: old), .other)
        XCTAssertEqual(stamp(["b", "c", "d"], blocks: 2).change(from: old), .other)
        XCTAssertEqual(stamp(["b", "c", "d"], scale: 1.2).change(from: old), .other)
        XCTAssertEqual(stamp(["c", "d"], pictures: 1).change(from: old), .other)
        XCTAssertEqual(stamp(["c"]).change(from: old), .other)
        XCTAssertEqual(old.change(from: stamp([])), .other)
    }
}

/// A step upwards is about one message, so that no step holds the main thread for long.
final class EarlierStepTests: XCTestCase {
    func testAStepIsAMessageOrAFewShortOnes() {
        func step(_ weights: [Int]) -> Int {
            weights.count - TranscriptWindow.start(before: weights.count, least: 1, weight: TranscriptWindow.step) { weights[$0] }
        }
        XCTAssertEqual(step([5_000, 5_000]), 1)
        XCTAssertEqual(step([300, 300, 300, 5_000]), 1)
        XCTAssertEqual(step([9_000, 100, 100, 100, 100, 100, 100]), 6)
        XCTAssertEqual(step([50]), 1)
    }
}
