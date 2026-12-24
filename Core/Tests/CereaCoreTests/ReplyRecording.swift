import Foundation
@testable import CereaCore

/// A recorded reply stream, as the server's log: events under their numbers. Only the last event of
/// a number carries it.
struct ReplyRecording {
    struct Event {
        var name: String
        var data: String
    }

    var log: [(number: Int, events: [Event])]

    private static func event(_ name: String, _ value: [String: Any]) -> Event {
        var value = value
        value["pad"] = "xxxxxxx"
        let data = try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
        return Event(name: name, data: String(decoding: data, as: UTF8.self))
    }

    private static func start(_ index: Int, _ type: String, _ extra: [String: Any] = [:]) -> Event {
        event("partStart", ["index": index, "part": ["type": type, "id": "p\(index)"].merging(extra) { a, _ in a }])
    }
    private static func delta(_ index: Int, _ text: String) -> Event { event("partDelta", ["id": "p\(index)", "text": text]) }
    private static func end(_ index: Int, complete: Bool = true, edits: [[String: String]]? = nil) -> Event {
        var value: [String: Any] = ["id": "p\(index)", "complete": complete]
        if let edits { value["edits"] = edits }
        return event("partEnd", value)
    }
    private static func tool(_ subtype: String, _ payload: [String: Any]) -> Event {
        event("tool", ["type": "tool", "subtype": subtype, "id": "t1", "afterPart": 2, "tool": payload])
    }

    /// Reasoning, text with accents and emoji, a tool call with progress, an artifact, a final answer
    /// that replaces the end of the text, a kind nobody knows yet, and the end.
    static let sample = ReplyRecording(log: [
        (1, [start(0, "reasoning"), delta(0, "Let me ")]),
        (2, [delta(0, "think."), end(0), start(1, "text"), delta(1, "Città ")]),
        (3, [delta(1, "é 👩‍👩‍👧 done\n\n")]),
        (4, [end(1), tool("call", ["uuid": "t1", "call": ["name": "search", "parameters": ["q": "x/y"]]])]),
        (5, [tool("eta", ["uuid": "t1", "eta": 3])]),
        (6, [tool("result", ["uuid": "t1", "result": ["status": "success", "call": ["name": "search", "parameters": [:]]]])]),
        (7, [event("status", ["type": "status", "id": "status", "afterPart": 2, "status": ["status": "started"]])]),
        (8, [start(2, "artifact", ["identifier": "a1", "operation": "update"]), end(2, edits: [["old": "a", "new": "b"]])]),
        (9, [start(3, "text"), delta(3, "Draft answer")]),
        (10, [event("somethingNew", ["type": "somethingNew", "id": "n1", "afterPart": 4, "somethingNew": ["a": 1]])]),
        (11, [event("status", ["type": "status", "id": "status", "afterPart": 4, "status": ["status": "keepAlive"]])]),
        (12, [event("partReset", ["from": 3]), start(3, "text"), delta(3, "Final "), delta(3, "answer."), end(3)]),
        (13, [event("finalAnswer", ["type": "finalAnswer", "id": "finalAnswer", "afterPart": 4,
                                    "finalAnswer": ["interrupted": false]])]),
    ])

    static let endEvent = event("end", ["status": "done"])

    /// What the whole log gives.
    static let text = ["Let me think.", "Città é 👩‍👩‍👧 done\n\n", "", "Final answer."]
    static let updateKeys = ["tool/call/t1", "tool/eta/t1", "tool/result/t1", "status//status", "somethingNew//n1",
                             "finalAnswer//finalAnswer"]

    /// What a connection that asked for `after` is sent: every part as far as that number, then what
    /// is new.
    func connection(after: Int) -> [(Event, id: Int?)] {
        var fold = ReplyFold()
        for (number, events) in log where number <= after {
            for e in events { _ = fold.apply(ServerSentEvent(id: String(number), event: e.name, data: e.data)) }
        }
        var out: [(Event, id: Int?)] = [(Self.event("partReset", ["from": 0]), nil)]
        for (index, part) in fold.parts.enumerated() {
            var extra: [String: Any] = [:]
            extra["identifier"] = part.identifier
            extra["operation"] = part.operation?.raw
            out.append((Self.start(index, part.type.raw, extra), nil))
            if !part.text.isEmpty { out.append((Self.delta(index, part.text), nil)) }
            if part.complete { out.append((Self.end(index, edits: part.edits?.map { ["old": $0.old, "new": $0.new] }), nil)) }
        }
        for (number, events) in log where number > after {
            for (i, e) in events.enumerated() { out.append((e, i == events.count - 1 ? number : nil)) }
        }
        out.append((Self.endEvent, nil))
        return out
    }

    /// As the server writes it, heartbeats in between.
    static func wire(_ events: [(Event, id: Int?)]) -> Data {
        var out = ""
        for (e, id) in events {
            if let id { out += "id: \(id)\n" }
            out += "event: \(e.name)\ndata: \(e.data)\n\n: heartbeat\n\n"
        }
        return Data(out.utf8)
    }
}
