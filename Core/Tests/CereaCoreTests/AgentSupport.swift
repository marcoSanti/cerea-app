#if os(macOS) || os(Linux)
import XCTest
@testable import CereaCore

/// Events of a session's stream as the server writes them.
enum Frames {
    static func event(_ name: String, _ data: [String: Any], id: String? = nil) -> ServerSentEvent {
        ServerSentEvent(id: id, event: name, data: object(data))
    }
    /// The same as bytes on the wire.
    static func text(_ name: String, _ data: [String: Any], id: String? = nil) -> String {
        frame(name, object(data)).replacingOccurrences(of: "event:", with: (id.map { "id: \($0)\n" } ?? "") + "event:",
                                                       options: .anchored)
    }

    static func part(_ id: String, _ text: String, complete: Bool = true, type: String = "text") -> [String: Any] {
        ["id": id, "type": type, "text": text, "complete": complete]
    }
    static func user(_ id: String, _ text: String, messageId: String? = nil) -> [String: Any] {
        var out: [String: Any] = ["id": id, "role": "user", "createdAt": "2026-12-24T10:00:00.000Z",
                                  "parts": [part("p0", text)], "updates": [], "files": [], "children": []]
        if let messageId { out["messageId"] = messageId }
        return out
    }
    static func assistant(_ id: String, _ parts: [[String: Any]] = [], updates: [[String: Any]] = []) -> [String: Any] {
        ["id": id, "role": "assistant", "createdAt": "2026-12-24T10:00:01.000Z", "parts": parts, "updates": updates,
         "files": [], "children": []]
    }
    static func ask(_ id: String, state: String = "open", agent: String? = "s1", message: String? = nil) -> [String: Any] {
        var ref: [String: Any] = ["id": id, "state": state]
        if let agent { ref["agentId"] = agent }
        var out: [String: Any] = ["type": "approval", "id": id, "afterPart": 0, "approval": ref]
        if let message { out["messageId"] = message }
        return out
    }
    static func call(_ uuid: String, _ name: String, _ parameters: [String: Any] = [:], message: String? = nil) -> [String: Any] {
        var out: [String: Any] = ["type": "tool", "subtype": "call", "id": uuid, "afterPart": 0,
                                  "tool": ["uuid": uuid, "call": ["name": name, "parameters": parameters]]]
        if let message { out["messageId"] = message }
        return out
    }
    static func result(_ uuid: String, _ text: String, message: String? = nil) -> [String: Any] {
        var out: [String: Any] = ["type": "tool", "subtype": "result", "id": uuid, "afterPart": 0,
                                  "tool": ["uuid": uuid, "result": ["status": "success", "message": text]]]
        if let message { out["messageId"] = message }
        return out
    }

    static func message(_ value: [String: Any], id: String? = nil) -> ServerSentEvent {
        event("message", ["message": value], id: id)
    }
    static func ready(hasMore: Bool? = false, before: String? = nil, id: String? = nil) -> ServerSentEvent {
        var data: [String: Any] = [:]
        if let hasMore { data["hasMore"] = hasMore }
        if let before { data["before"] = before }
        return event("ready", data, id: id)
    }
}

extension TimelineFold {
    mutating func apply(_ events: [ServerSentEvent]) { for event in events { _ = apply(event) } }
    var texts: [String] { messages.map { $0.message.parts.map(\.text).joined() } }
    var ids: [String] { messages.map(\.id) }
}
#endif
