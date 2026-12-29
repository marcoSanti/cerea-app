import Foundation

/// What a reply's stream has said so far (`public-api-stream.md`, "A client"). Pure: events go in,
/// parts and updates come out.
public struct ReplyFold: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case ignored
        case changed
        /// The reply is over.
        case ended(Open<ReplyStatus>)
        /// Read the messages again and start over.
        case expired
    }

    public private(set) var parts: [MessagePart]
    public private(set) var updates: [ReplyUpdate]
    /// What is held includes every event up to this number: resume after it.
    public private(set) var lastEventNumber: Int
    /// What is being written now, not logged: show it until the finished item arrives.
    public private(set) var drafts: [ReplyDraft] = []

    public init(parts: [MessagePart] = [], updates: [ReplyUpdate] = [], lastEventNumber: Int = 0) {
        self.parts = parts; self.updates = updates; self.lastEventNumber = lastEventNumber
    }

    public init(message: Message) {
        self.init(parts: message.parts, updates: message.updates, lastEventNumber: message.eventNumber ?? 0)
    }

    private struct Reset: Decodable { var from: Int }
    private struct Start: Decodable { var index: Int; var part: MessagePart }
    private struct Delta: Decodable { var id: String; var text: String }
    private struct Edit: Decodable { var id: String; var edit: TextEdit }
    private struct Finish: Decodable { var id: String; var complete: Bool; var edits: [TextEdit]?; var whole: String? }
    private struct End: Decodable { var status: Open<ReplyStatus> }

    public mutating func apply(_ event: ServerSentEvent) -> Outcome {
        let data = Data(event.data.utf8)
        func read<T: Decodable>(_ type: T.Type) -> T? { try? decodeJSON(T.self, from: data) }
        var outcome = Outcome.changed
        switch event.event {
        case "partReset":
            guard let reset = read(Reset.self) else { return .ignored }
            if reset.from < parts.count { parts.removeSubrange(max(0, reset.from)...) }
        case "partStart":
            guard let start = read(Start.self), start.index >= 0 else { return .ignored }
            var part = start.part
            part.text = ""; part.complete = false
            if start.index < parts.count { parts[start.index] = part } else { parts.append(part) }
        case "partDelta":
            guard let delta = read(Delta.self), let i = parts.lastIndex(where: { $0.id == delta.id }) else { return .ignored }
            parts[i].text += delta.text
        case "partEdit":
            guard let more = read(Edit.self), let i = parts.lastIndex(where: { $0.id == more.id }) else { return .ignored }
            parts[i].edits = (parts[i].edits ?? []) + [more.edit]
        case "partEnd":
            guard let end = read(Finish.self), let i = parts.lastIndex(where: { $0.id == end.id }) else { return .ignored }
            parts[i].complete = end.complete
            if let edits = end.edits { parts[i].edits = edits }
            if let whole = end.whole { parts[i].whole = whole }
        case "draft":
            guard let draft = read(ReplyDraft.self) else { return .ignored }
            if let i = drafts.firstIndex(where: { $0.type == draft.type && $0.id == draft.id }) {
                drafts[i] = draft
            } else {
                drafts.append(draft)
            }
        case "end":
            drafts = []
            outcome = .ended(read(End.self)?.status ?? Open(.done))
        case "events_expired":
            return .expired
        default:
            // An update goes out under its kind's name; anything else is not for us.
            guard var update = read(ReplyUpdate.self), update.type.raw == event.event else { return .ignored }
            // The call a draft was of is now written down (the contract drops all of them).
            if update.type == .tool, update.subtype == "call" { drafts = [] }
            if let i = updates.firstIndex(where: { $0.isSame(as: update) }) {
                update.afterPart = updates[i].afterPart
                updates[i] = update
            } else {
                updates.append(update)
            }
        }
        if let number = event.id.flatMap(Int.init) { lastEventNumber = number }
        return outcome
    }

    /// Another connection gives the drafts anew.
    mutating func dropDrafts() { drafts = [] }

    /// Whether nothing shown in `other` would disappear if this were shown instead.
    func covers(_ other: ReplyFold) -> Bool {
        parts.count >= other.parts.count && zip(parts, other.parts).allSatisfy { $0.text.utf8.count >= $1.text.utf8.count }
    }
}
