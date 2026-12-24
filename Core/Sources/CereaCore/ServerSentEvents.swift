import Foundation

/// One server-sent event.
public struct ServerSentEvent: Equatable, Sendable {
    public var id: String?
    public var event: String
    public var data: String
    public init(id: String? = nil, event: String = "message", data: String) {
        self.id = id; self.event = event; self.data = data
    }
}

/// Turns the lines of an event stream into events (WHATWG "event stream interpretation").
/// Feed it one line at a time, without its line ending; it answers with an event at each blank line.
public struct ServerSentEventParser: Sendable {
    public private(set) var lastEventId: String?
    private var event = ""
    private var data: [String] = []

    public init(lastEventId: String? = nil) { self.lastEventId = lastEventId }

    public mutating func feed(_ line: String) -> ServerSentEvent? {
        if line.isEmpty {
            defer { event = ""; data = [] }
            guard !data.isEmpty else { return nil }
            return ServerSentEvent(id: lastEventId, event: event.isEmpty ? "message" : event, data: data.joined(separator: "\n"))
        }
        if line.hasPrefix(":") { return nil }
        let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        var value = parts.count > 1 ? parts[1] : ""
        if value.hasPrefix(" ") { value = value.dropFirst() }
        switch parts[0] {
        case "event": event = String(value)
        case "data": data.append(String(value))
        case "id": if !value.contains("\0") { lastEventId = String(value) }
        default: break
        }
        return nil
    }
}

/// Feeds the parser from a byte stream. Needed because `AsyncBytes.lines` drops the blank lines
/// that end an event.
public struct ServerSentEventReader: Sendable {
    private var parser: ServerSentEventParser
    private var line: [UInt8] = []

    public init(lastEventId: String? = nil) { parser = ServerSentEventParser(lastEventId: lastEventId) }

    public mutating func feed(_ byte: UInt8) -> ServerSentEvent? {
        if byte != 10 { line.append(byte); return nil }
        if line.last == 13 { line.removeLast() }
        defer { line.removeAll(keepingCapacity: true) }
        return parser.feed(String(decoding: line, as: UTF8.self))
    }
}
