import Foundation

/// An approval or a question as the transcript names it: what it asks is in `GET /agents/approvals`.
public struct AgentAskRef: Decodable, Hashable, Sendable {
    public var id: String
    /// `checking`, `open` or `closed`.
    public var state: String
    /// The session that asks, when not the one followed.
    public var agentId: String?
    /// Of a closed one: `accept` or `decline`.
    public var action: String?
}

/// A message waiting for the running turn.
public struct AgentQueuedRecord: Decodable, Hashable, Sendable {
    public var messageId: String
    public var text: String
    public var files: Int?
}

/// What a session's stream has said so far (`public-api-agent-timeline.md`). Pure: events go in,
/// the transcript comes out.
public struct TimelineFold: Equatable, Sendable {
    public enum Effect: Equatable, Sendable {
        case ignored
        case changed
        /// The sign-in is too old now.
        case lapsed
    }

    public struct Usage: Decodable, Equatable, Sendable {
        public var used: Double?
        public var max: Double?
        public var input: Double?
        public var output: Double?
        public var cacheRead: Double?
        public var reasoning: Double?
    }

    /// Oldest first.
    public private(set) var messages: [AgentWireMessage] = []
    /// Asks that belong to no message: shown after the last one.
    public private(set) var looseAsks: [ReplyUpdate] = []
    public private(set) var queued: [AgentQueuedRecord] = []
    public private(set) var state: TurnStateUpdate?
    public private(set) var usage: Usage?
    public private(set) var hasMore = false
    /// Where the older page starts.
    public private(set) var before: String?
    /// The id to resume after, as it came.
    public private(set) var lastEventID: String?
    /// What is held is whole and can be shown: `ready` has come once.
    public private(set) var loaded = false
    /// A `reset` emptied it and `ready` has not said that it is whole again.
    public private(set) var rebuilding = false
    /// What comes now happens now.
    public private(set) var caughtUp = false
    /// Raised when an ask came, changed or went: read the list of asks again.
    public private(set) var askRevision = 0
    /// Raised when a sub-agent did something.
    public private(set) var subagentRevision = 0

    /// What was held before a `reset`, for its older messages.
    private var stash: Held?

    private struct Held: Equatable, Sendable {
        var messages: [AgentWireMessage]
        var hasMore: Bool
        var before: String?
    }

    public init() {}

    private struct MessageEvent: Decodable { var message: AgentWireMessage }
    private struct Addressed: Decodable { var messageId: String? }
    private struct Queue: Decodable { @Lossy var queued: [AgentQueuedRecord] }
    private struct Ready: Decodable { var hasMore: Bool?; var before: String? }

    /// A new connection: nothing on it is new until it says `caughtUp`.
    public mutating func connecting() { caughtUp = false }

    public mutating func apply(_ event: ServerSentEvent) -> Effect {
        let effect = take(event)
        // After the event: a resume must not skip what was not applied.
        if let id = event.id { lastEventID = id }
        return effect
    }

    private mutating func take(_ event: ServerSentEvent) -> Effect {
        let data = Data(event.data.utf8)
        func read<T: Decodable>(_ type: T.Type) -> T? { try? decodeJSON(T.self, from: data) }
        switch event.event {
        case "reset":
            if stash == nil, loaded { stash = Held(messages: messages, hasMore: hasMore, before: before) }
            messages = []; looseAsks = []; queued = []
            hasMore = false; before = nil
            rebuilding = true
            askRevision += 1
        case "message":
            guard let found = read(MessageEvent.self)?.message else { return .ignored }
            let asked = refs(found.message.updates)
            if let i = index(found.id) {
                if refs(messages[i].message.updates) != asked { askRevision += 1 }
                messages[i] = found
            } else {
                if !asked.isEmpty { askRevision += 1 }
                messages.append(found)
            }
            if !asked.isEmpty {
                let kept = looseAsks.filter { loose in !asked.contains { Self.same($0, Self.ref(loose)) } }
                looseAsks = kept
            }
        case "partReset", "partStart", "partDelta", "partEdit", "partEnd":
            guard let id = read(Addressed.self)?.messageId, let i = index(id) else { return .ignored }
            // Moved out and back, so that the text is not copied for every delta.
            var fold = ReplyFold(parts: messages[i].message.parts)
            messages[i].message.parts = []
            let outcome = fold.apply(event)
            messages[i].message.parts = fold.parts
            return outcome == .changed ? .changed : .ignored
        case "tool", "plan", "backgroundTask", "compaction", "turnState":
            guard let update = read(ReplyUpdate.self), update.type.raw == event.event,
                  let id = read(Addressed.self)?.messageId, let i = index(id) else { return .ignored }
            upsert(update, into: i)
        case "approval":
            guard var update = read(ReplyUpdate.self), update.type.raw == "approval", let asked = Self.ref(update) else { return .ignored }
            askRevision += 1
            if let i = messages.indices.last(where: { messages[$0].message.updates.contains { Self.same(Self.ref($0), asked) } }),
               let j = messages[i].message.updates.firstIndex(where: { Self.same(Self.ref($0), asked) }) {
                update.afterPart = messages[i].message.updates[j].afterPart
                messages[i].message.updates[j] = update
            } else if let id = read(Addressed.self)?.messageId, let i = index(id) {
                messages[i].message.updates.append(update)
                dropLoose(asked)
            } else if let j = looseAsks.firstIndex(where: { Self.same(Self.ref($0), asked) }) {
                looseAsks[j] = update
            } else {
                looseAsks.append(update)
            }
        case "usage":
            guard let found = read(Usage.self) else { return .ignored }
            usage = found
        case "queued":
            guard let found = read(Queue.self) else { return .ignored }
            queued = found.queued
        case "state":
            guard let found = read(TurnStateUpdate.self) else { return .ignored }
            state = found
        case "subagent":
            subagentRevision += 1
        case "ready":
            guard let ready = read(Ready.self) else { return .ignored }
            isReady(ready)
        case "caughtUp":
            caughtUp = true
        case "reauth_required":
            return .lapsed
        default:
            return .ignored
        }
        return .changed
    }

    private mutating func isReady(_ ready: Ready) {
        // After a reset it says what is older; on a resume it says nothing and what was held stands.
        if rebuilding || !loaded || ready.hasMore != nil {
            hasMore = ready.hasMore ?? false
            before = ready.before
        }
        // Older messages do not change: those held before the newest ones stay.
        if let held = stash, let oldest = messages.first?.id,
           let i = held.messages.firstIndex(where: { $0.id == oldest }), i > 0 {
            messages = Array(held.messages[..<i]) + messages
            hasMore = held.hasMore
            before = held.before
        }
        stash = nil
        rebuilding = false
        loaded = true
    }

    /// An older page, asked for with `asked`. False when what is held changed meanwhile.
    @discardableResult
    public mutating func prepend(_ page: AgentMessagePage, asked: String) -> Bool {
        guard !rebuilding, before == asked else { return false }
        let known = Set(messages.map(\.id))
        messages.insert(contentsOf: page.items.filter { !known.contains($0.id) }, at: 0)
        hasMore = page.hasMore ?? false
        before = page.before
        return true
    }

    private func index(_ id: String) -> Int? {
        // The newest are the ones that change.
        messages.indices.reversed().first { messages[$0].id == id }
    }

    private mutating func upsert(_ update: ReplyUpdate, into i: Int) {
        var update = update
        if let j = messages[i].message.updates.firstIndex(where: { $0.isSame(as: update) }) {
            update.afterPart = messages[i].message.updates[j].afterPart
            messages[i].message.updates[j] = update
        } else {
            messages[i].message.updates.append(update)
        }
    }

    public static func ref(_ update: ReplyUpdate) -> AgentAskRef? {
        update.type.raw == "approval" ? update.payload.decode(AgentAskRef.self) : nil
    }

    private func refs(_ updates: [ReplyUpdate]) -> [AgentAskRef] { updates.compactMap(Self.ref) }

    private mutating func dropLoose(_ asked: AgentAskRef) {
        let kept = looseAsks.filter { !Self.same(Self.ref($0), asked) }
        looseAsks = kept
    }

    /// Ids are unique only within a session.
    private static func same(_ a: AgentAskRef?, _ b: AgentAskRef?) -> Bool {
        guard let a, let b else { return false }
        return a.id == b.id && (a.agentId == b.agentId || a.agentId == nil || b.agentId == nil)
    }
}
