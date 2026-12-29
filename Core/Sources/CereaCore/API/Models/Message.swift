import Foundation

public enum PartKind: String, Sendable { case text, reasoning, artifact }
public enum ArtifactOperation: String, Sendable { case create, update }

/// One replacement of an artifact update.
public struct TextEdit: Decodable, Hashable, Sendable { public var old: String; public var new: String }

public struct MessagePart: Decodable, Hashable, Sendable, Identifiable {
    /// Unique within the message.
    public var id: String
    public var type: Open<PartKind>
    public var text: String
    public var complete: Bool
    public var identifier: String?
    public var operation: Open<ArtifactOperation>?
    public var artifactType: String?
    public var title: String?
    public var language: String?
    public var edits: [TextEdit]?
    /// The whole text an update results in, where the version it builds on was deleted (a server newer
    /// than 0.100.0). Also empty.
    public var whole: String?
    /// The user deleted this version.
    public var deleted: Bool?

    public init(id: String, type: PartKind, text: String = "", complete: Bool = false) {
        self.id = id; self.type = Open(type); self.text = text; self.complete = complete
    }

    private enum Key: String, CodingKey {
        case id, type, text, complete, identifier, operation, artifactType, title, language, edits, whole, deleted
    }

    /// Also reads a part's header on the stream, which has no text yet.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        id = try c.decode(String.self, forKey: .id)
        type = try c.decode(Open<PartKind>.self, forKey: .type)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        complete = try c.decodeIfPresent(Bool.self, forKey: .complete) ?? false
        identifier = try c.decodeIfPresent(String.self, forKey: .identifier)
        operation = try c.decodeIfPresent(Open<ArtifactOperation>.self, forKey: .operation)
        artifactType = try c.decodeIfPresent(String.self, forKey: .artifactType)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        language = try c.decodeIfPresent(String.self, forKey: .language)
        edits = try c.decodeIfPresent([TextEdit].self, forKey: .edits)
        whole = try c.decodeIfPresent(String.self, forKey: .whole)
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted)
    }
}

public struct Withheld: Decodable, Hashable, Sendable { public var rule: String; public var pipeline: String? }

/// A file on a message. Without `fileId` it is no longer kept.
public struct MessageFile: Decodable, Hashable, Sendable {
    public var fileId: String?
    public var versionId: String?
    public var name: String
    public var mime: String
    @Whole public var size: Int?
    public var available: Bool?
    public var withheld: Withheld?
    @Whole public var pages: Int?
    public var durationSeconds: Double?
    public var extractionError: String?
    public var extractionReason: String? = nil
    public var readerModel: String? = nil
    public var readerFallback: Bool? = nil
}

public struct TurnStats: Decodable, Hashable, Sendable {
    public var model: String?
    @Whole public var inputTokens: Int?
    @Whole public var cachedInputTokens: Int?
    @Whole public var outputTokens: Int?
    @Whole public var reasoningTokens: Int?
    @Whole public var subAgentCalls: Int?
    @Whole public var subAgentInputTokens: Int?
    @Whole public var subAgentOutputTokens: Int?
    @Whole public var subAgentReasoningTokens: Int?
    public var firstTokenMs: Double?
    public var tokensPerSecond: Double?
    /// A decimal number as text.
    public var cost: String?
    public var costSource: String?
    public var costCurrency: String?
    public var at: Double?
    public var stoppedAt: String?
    public var redaction: JSONValue?
}

public struct Route: Decodable, Hashable, Sendable {
    public var route: String
    public var model: String
    public var provider: String?
}

public struct ArtifactHandEdit: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var identifier: String
    public var content: String
    public var beforeAssistant: Bool?
    public var at: String?
    /// It counts only on a branch that contains this message.
    public var branchId: String?
}

public struct Message: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var parentId: String?
    @Lossy public var children: [String]
    public var role: Open<MessageRole>
    public var createdAt: String?
    public var updatedAt: String?
    @Lossy public var parts: [MessagePart]
    @Lossy public var updates: [ReplyUpdate]
    @Lossy public var files: [MessageFile]
    /// Of a reply.
    public var status: Open<ReplyStatus>?
    /// While unfinished: what is here includes every event up to this number.
    public var eventNumber: Int?
    public var origin: String?
    public var dictated: Bool?
    public var score: Int?
    @Soft public var route: Route?
    @Soft public var stats: TurnStats?
    public var oneVersionPerTurn: Bool?
    @Lossy public var artifactEdits: [ArtifactHandEdit]

    /// A reply that may still get more. An unknown status with a number counts: the stream will say.
    public var isUnfinished: Bool {
        guard let status else { return false }
        return status.known?.isUnfinished ?? (eventNumber != nil)
    }

    /// Unfinished and parked on a wait or a question: nothing writes it now. The last turn state is
    /// newer than the status of a reply that is followed.
    public var isResting: Bool {
        guard isUnfinished else { return false }
        let state = updates.last { $0.turnState != nil }?.turnState?.state ?? status?.raw
        return state == "waiting" || state == "awaiting_input"
    }

    public init(id: String, parentId: String? = nil, children: [String] = [], role: MessageRole,
                parts: [MessagePart] = [], status: ReplyStatus? = nil, eventNumber: Int? = nil) {
        self.id = id; self.parentId = parentId; self.role = Open(role)
        _children = Lossy(wrappedValue: children); _parts = Lossy(wrappedValue: parts)
        _updates = Lossy(wrappedValue: []); _route = Soft(wrappedValue: nil); _stats = Soft(wrappedValue: nil); _files = Lossy(wrappedValue: []); _artifactEdits = Lossy(wrappedValue: [])
        self.status = status.map { Open($0) }; self.eventNumber = eventNumber
    }
}
