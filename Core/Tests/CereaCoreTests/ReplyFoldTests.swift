import XCTest
@testable import CereaCore

final class ReplyFoldTests: XCTestCase {
    private let recording = ReplyRecording.sample

    private func keys(_ fold: ReplyFold) -> [String] { fold.updates.map { "\($0.type.raw)/\($0.subtype ?? "")/\($0.id)" } }

    private func check(_ fold: ReplyFold, _ why: String, line: UInt = #line) {
        XCTAssertEqual(fold.parts.map(\.text), ReplyRecording.text, why, line: line)
        XCTAssertEqual(fold.parts.map(\.complete), [true, true, true, true], why, line: line)
        XCTAssertEqual(fold.parts.map(\.id), ["p0", "p1", "p2", "p3"], why, line: line)
        XCTAssertEqual(fold.parts[2].edits, [TextEdit(old: "a", new: "b")], why, line: line)
        XCTAssertEqual(keys(fold), ReplyRecording.updateKeys, why, line: line)
        XCTAssertEqual(fold.lastEventNumber, 13, why, line: line)
    }

    /// Feeds bytes; true once `end` came.
    @discardableResult
    private func feed(_ bytes: Data, into fold: inout ReplyFold) -> Bool {
        var reader = ServerSentEventReader()
        for byte in bytes {
            if let event = reader.feed(byte), case .ended = fold.apply(event) { return true }
        }
        return false
    }

    func testTheWholeStream() {
        var fold = ReplyFold()
        XCTAssertTrue(feed(ReplyRecording.wire(recording.connection(after: 0)), into: &fold))
        check(fold, "uncut")
        // A replaced update keeps its place among the parts.
        XCTAssertEqual(fold.updates.first { $0.type == .status }?.afterPart, 2)
        XCTAssertEqual(fold.updates.first { $0.type == .status }?.statusUpdate?.status, "keepAlive")
        XCTAssertEqual(fold.updates[0].tool?.call?.parameters?["q"], .string("x/y"))
    }

    func testCutAtEveryEvent() {
        // Both a first connection and one resumed in the middle.
        for first in [0, 6] {
            let events = recording.connection(after: first)
            for cut in 0..<events.count {
                var fold = ReplyFold()
                if first > 0 { feed(ReplyRecording.wire(recording.connection(after: 0).filterUpTo(first)), into: &fold) }
                feed(ReplyRecording.wire(Array(events[0..<cut])), into: &fold)
                feed(ReplyRecording.wire(recording.connection(after: fold.lastEventNumber)), into: &fold)
                check(fold, "after \(first), cut \(cut)")
            }
        }
    }

    func testCutAtEveryByte() {
        let wire = ReplyRecording.wire(recording.connection(after: 0))
        // The next connection depends only on the number reached.
        var next: [Int: Data] = [:]
        var fold = ReplyFold()
        var reader = ServerSentEventReader()
        for (i, byte) in wire.enumerated() {
            var resumed = fold
            let number = resumed.lastEventNumber
            let again = next[number] ?? ReplyRecording.wire(recording.connection(after: number))
            next[number] = again
            XCTAssertTrue(feed(again, into: &resumed))
            check(resumed, "cut at byte \(i)")
            if let event = reader.feed(byte), case .ended = fold.apply(event) { break }
        }
        check(fold, "uncut")
    }

    func testEventsExpiredAndNonsense() {
        var fold = ReplyFold()
        XCTAssertEqual(fold.apply(ServerSentEvent(event: "events_expired", data: "{}")), .expired)
        for (name, data) in [("partDelta", #"{"id":"p9","text":"x"}"#), ("partStart", "not json"), ("partReset", "{}"),
                             ("later", #"{"anything":1}"#), ("tool", #"{"type":"status","id":"a","afterPart":0}"#)] {
            XCTAssertEqual(fold.apply(ServerSentEvent(id: "4", event: name, data: data)), .ignored, name)
        }
        XCTAssertEqual(fold, ReplyFold())
        XCTAssertEqual(fold.apply(ServerSentEvent(event: "end", data: #"{"status":"new-status"}"#)),
                       .ended(Open(raw: "new-status")))
    }

    func testAnUnknownKindOfPartKeepsItsText() {
        var fold = ReplyFold()
        _ = fold.apply(ServerSentEvent(event: "partStart", data: #"{"index":0,"part":{"type":"video","id":"p0"}}"#))
        _ = fold.apply(ServerSentEvent(event: "partDelta", data: #"{"id":"p0","text":"hi"}"#))
        XCTAssertEqual(fold.parts, [fold.parts[0]])
        XCTAssertNil(fold.parts[0].type.known)
        XCTAssertEqual(fold.parts[0].text, "hi")
    }
}

private extension Array where Element == (ReplyRecording.Event, id: Int?) {
    /// The events up to the one that carries `number`.
    func filterUpTo(_ number: Int) -> Self {
        Array(self[0...(firstIndex { $0.id == number } ?? count - 1)])
    }
}
