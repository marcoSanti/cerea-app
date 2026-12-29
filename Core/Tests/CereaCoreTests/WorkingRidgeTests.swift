import XCTest
@testable import CereaCore

final class WorkingRidgeTests: XCTestCase {
    /// The pixels of the web interface's `MessageAvatar.svelte`, drawn.
    func testTheRidge() {
        var drawn = Array(repeating: Array(repeating: Character("."), count: WorkingRidge.columns), count: WorkingRidge.rows)
        for cell in WorkingRidge.cells { drawn[cell.y][cell.x] = "#" }
        XCTAssertEqual(drawn.map { String($0) }, [
            "...........#............",
            "..........#.#...........",
            ".........#...#..........",
            ".......##.....#.........",
            ".....##........#....#...",
            "....#...........#..#.#..",
            "####.............##...#.",
            ".......................#",
        ])
    }

    /// `ridge-draw 2s steps(24) infinite`: the values at these times follow from its keyframes.
    func testTiming() {
        func frame(_ seconds: Double) -> WorkingRidge.Frame { WorkingRidge.frame(at: seconds) }
        XCTAssertEqual(frame(0), .init(columns: 0, opacity: 1))
        XCTAssertEqual(frame(0.04), .init(columns: 0, opacity: 1))
        XCTAssertEqual(frame(0.5), .init(columns: 12, opacity: 1))
        XCTAssertEqual(frame(0.999), .init(columns: 23, opacity: 1))
        XCTAssertEqual(frame(1), WorkingRidge.still)
        XCTAssertEqual(frame(1.29), WorkingRidge.still)
        XCTAssertEqual(frame(1.3), .init(columns: 24, opacity: 1))
        XCTAssertEqual(frame(1.45), .init(columns: 24, opacity: 0.5))
        XCTAssertEqual(frame(1.6), .init(columns: 24, opacity: 0))
        XCTAssertEqual(frame(1.99), .init(columns: 24, opacity: 0))
        XCTAssertEqual(frame(2.5), frame(0.5))
    }

    /// The view draws only at these times: the frame must not change between them.
    func testTheFrameChangesOnlyWhereItSaysItDoes() {
        var time = 0.0, changes = 0
        while time < 2 * WorkingRidge.period {
            let next = WorkingRidge.change(after: time + 0.001)
            XCTAssertGreaterThan(next, time)
            let shown = WorkingRidge.frame(at: time + 0.001)
            XCTAssertEqual(WorkingRidge.frame(at: next - 0.0005), shown, "between \(time) and \(next)")
            time = next
            changes += 1
        }
        // 24 columns, the whole ridge, 23 steps of fading and the gap, in each of two rounds.
        XCTAssertEqual(changes, 2 * 49)
    }

    func testWhereItStands() {
        XCTAssertTrue(WorkingRidge.trails([]))
        XCTAssertTrue(WorkingRidge.trails([.other]))
        XCTAssertTrue(WorkingRidge.trails([.aside]))
        XCTAssertTrue(WorkingRidge.trails([.tool(.done)]))
        XCTAssertFalse(WorkingRidge.trails([.other, .tool(.running)]))
        XCTAssertFalse(WorkingRidge.trails([.tool(.waiting)]))
        XCTAssertFalse(WorkingRidge.trails([.reasoning(running: true)]))
        XCTAssertFalse(WorkingRidge.trails([.work(.running)]))
        XCTAssertFalse(WorkingRidge.trails([.ask(open: true)]))
        XCTAssertFalse(WorkingRidge.trails([.ask(open: true), .aside]))
        XCTAssertTrue(WorkingRidge.trails([.ask(open: false)]))
    }
}
