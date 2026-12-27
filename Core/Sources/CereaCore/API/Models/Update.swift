import Foundation

/// What a reply did besides writing text. One object for every kind: `type` names it, and the
/// payload is under the field of that name, kept as it came. An unknown kind has `type`, `id` and
/// `afterPart`.
public struct ReplyUpdate: Decodable, Hashable, Sendable {
    public enum Kind: String, Sendable {
        case status, title, tool, file, finalAnswer, reasoning, routerMetadata, turnStats, elicitation, plan,
             subAgent, browse, memory, turnState, backgroundTask, codeExecution, agentSession, compaction, artifactDraft, toolDraft
    }

    public var type: Open<Kind>
    /// For `tool`, `elicitation`, `codeExecution` and `reasoning`.
    public var subtype: String?
    public var id: String
    /// How many parts come before it.
    public var afterPart: Int
    public var payload: JSONValue { didSet { decoded = DecodedPayload() } }
    private var decoded = DecodedPayload()

    public init(type: String, subtype: String? = nil, id: String, afterPart: Int, payload: JSONValue = .null) {
        self.type = Open(raw: type); self.subtype = subtype; self.id = id
        self.afterPart = afterPart; self.payload = payload
    }

    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        type = try c.decode(Open<Kind>.self, forKey: Key(stringValue: "type"))
        subtype = try c.decodeIfPresent(String.self, forKey: Key(stringValue: "subtype"))
        id = try c.decode(String.self, forKey: Key(stringValue: "id"))
        afterPart = try c.decode(Int.self, forKey: Key(stringValue: "afterPart"))
        payload = (try? c.decode(JSONValue.self, forKey: Key(stringValue: type.raw))) ?? .null
    }

    /// Whether a later event replaces this one.
    func isSame(as other: ReplyUpdate) -> Bool { type == other.type && subtype == other.subtype && id == other.id }

    /// Decoded once: decoding goes through JSON both ways, and a reply being written is folded anew at
    /// every update, with all the updates it already had.
    private func typed<T: Decodable & Sendable>(_ kind: Kind) -> T? {
        type == kind ? decoded.value { payload.decode() } : nil
    }

    // Each is nil for another kind, or a payload that does not have the shape.
    public var statusUpdate: StatusUpdate? { typed(.status) }
    public var titleUpdate: TitleUpdate? { typed(.title) }
    public var tool: ToolUpdate? { typed(.tool) }
    public var file: FileUpdate? { typed(.file) }
    public var finalAnswer: FinalAnswerUpdate? { typed(.finalAnswer) }
    public var reasoningStatus: ReasoningStatusUpdate? { typed(.reasoning) }
    public var routerMetadata: Route? { typed(.routerMetadata) }
    public var turnStats: TurnStatsUpdate? { typed(.turnStats) }
    public var elicitation: ElicitationUpdate? { typed(.elicitation) }
    public var plan: PlanUpdate? { typed(.plan) }
    public var subAgent: SubAgentUpdate? { typed(.subAgent) }
    public var browse: BrowseUpdate? { typed(.browse) }
    public var memory: MemoryUpdate? { typed(.memory) }
    public var turnState: TurnStateUpdate? { typed(.turnState) }
    public var backgroundTask: BackgroundTaskUpdate? { typed(.backgroundTask) }
    public var codeExecution: CodeExecutionUpdate? { typed(.codeExecution) }
    public var agentSession: AgentSessionUpdate? { typed(.agentSession) }
    public var compaction: CompactionUpdate? { typed(.compaction) }
    public var artifactDraft: ArtifactDraftUpdate? { typed(.artifactDraft) }
    public var toolDraft: ToolDraftUpdate? { typed(.toolDraft) }
}

/// What a payload was decoded to, shared by the copies of one update. It says nothing about which
/// update this is, so it takes no part in comparing them.
final class DecodedPayload: Hashable, @unchecked Sendable {
    private let lock = NSLock()
    private var held: Any?

    func value<T: Sendable>(_ make: () -> T?) -> T? {
        lock.lock()
        defer { lock.unlock() }
        // Looked up by the type asked for: nil is kept as well.
        if let held = held as? Held<T> { return held.value }
        let made = make()
        held = Held<T>(value: made)
        return made
    }

    private struct Held<T> { let value: T? }

    static func == (a: DecodedPayload, b: DecodedPayload) -> Bool { true }
    func hash(into hasher: inout Hasher) {}
}
