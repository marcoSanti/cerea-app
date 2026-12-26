import Foundation

// Projects and what is in them. The list and a project's chats work on 0.97.0; the rest is revision 2.

public struct ProjectDetail: Decodable, Hashable, Sendable, Identifiable {
    public struct Member: Decodable, Hashable, Sendable {
        /// "user" (an address) or "group" (a name).
        public var kind: String
        public var principal: String
        public init(kind: String, principal: String) { self.kind = kind; self.principal = principal }
    }

    /// What this user may do; what is not said is not offered.
    public struct Permissions: Decodable, Hashable, Sendable {
        public var change: Bool?
        public var delete: Bool?
        public var share: Bool?
        public var addFiles: Bool?
        public var addNotes: Bool?
        public var reindex: Bool?
    }

    public var id: String
    public var name: String
    public var description: String?
    public var shared: Bool?
    public var role: String?
    public var conversationCount: Int?
    @Lossy public var knowledgeBaseIds: [String]
    public var indexPastChats: Bool?
    public var instructions: String?
    public var retrievalLimit: Int?
    public var defaultWebSearch: Bool?
    public var othersCount: Int?
    @Lossy public var members: [Member]
    public var permissions: Permissions?
}

/// The fields of a project to set; only those set are sent.
public struct ProjectPatch: Equatable, Sendable {
    public private(set) var fields: [String: JSONValue] = [:]
    public init() {}
    public var isEmpty: Bool { fields.isEmpty }
    public mutating func setName(_ value: String) { fields["name"] = .string(value) }
    public mutating func setDescription(_ value: String) { fields["description"] = .string(value) }
    public mutating func setInstructions(_ value: String) { fields["instructions"] = .string(value) }
    public mutating func setKnowledgeBases(_ ids: [String]) { fields["knowledgeBaseIds"] = .array(ids.map(JSONValue.string)) }
    public mutating func setIndexPastChats(_ on: Bool) { fields["indexPastChats"] = .bool(on) }
    public mutating func setRetrievalLimit(_ value: Int) { fields["retrievalLimit"] = .int(value) }
    public mutating func setDefaultWebSearch(_ on: Bool) { fields["defaultWebSearch"] = .bool(on) }
    public mutating func setPastChatsModel(_ id: String) { fields["pastChatsEmbeddingModelId"] = .string(id) }
}

public struct ProjectFile: Decodable, Hashable, Sendable, Identifiable {
    public enum Status: String, Sendable { case pending, ready, failed }
    public var id: String
    public var name: String
    public var type: String?
    public var size: Int?
    public var chars: Int?
    public var status: Open<Status>
    public var error: String?
    public var hasText: Bool?
    public var pinned: Bool?
    public var origin: String?
    public var conversationId: String?
    public var addedBy: String?
    public var mine: Bool?
    public var canManage: Bool?
    public var createdAt: String?
}

/// A project's files with the limits they are under.
public struct ProjectFiles: Decodable, Sendable {
    @Lossy public var items: [ProjectFile]
    public var nextCursor: String?
    public var usedChars: Int?
    public var maxPinnedChars: Int?
    public var maxFiles: Int?
    public var maxFileBytes: Int?
}

public struct ProjectNote: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var text: String
    /// "user" wrote it, or the "model" remembered it.
    public var source: String?
    public var author: String?
    public var mine: Bool?
    public var canManage: Bool?
    public var conversationId: String?
    public var createdAt: String?
    public var updatedAt: String?
}

public struct ProjectNotes: Decodable, Sendable {
    @Lossy public var items: [ProjectNote]
    public var nextCursor: String?
    public var maxNotes: Int?
    public var maxNoteChars: Int?
    public var maxPromptChars: Int?
}

public struct PastChatsIndex: Decodable, Equatable, Sendable {
    public enum State: String, Sendable { case none, indexing, indexed, failed }
    public var state: Open<State>
    public var indexed: Int?
    public var indexing: Int?
    public var failed: Int?
    public var error: String?
    public var embeddingModelId: String?
    public var embeddingModelChosen: Bool?
    @Lossy public var embeddingModelIds: [String]
    public var defaultEmbeddingModelId: String?
    public var canManage: Bool?
}

public struct PastChatsModels: Decodable, Sendable {
    @Lossy public var embeddingModelIds: [String]
    public var defaultEmbeddingModelId: String?
}

/// A knowledge base as far as linking it to a project needs.
public struct LinkableKnowledgeBase: Decodable, Hashable, Sendable, Identifiable {
    public struct Counts: Decodable, Hashable, Sendable { public var completed: Int? }
    public struct Owner: Decodable, Hashable, Sendable { public var id: String }
    public var id: String
    public var name: String
    public var owned: Bool?
    public var documentCounts: Counts?
    /// A project's own index: the server refuses to link it.
    public var project: Owner?
}

extension CereaClient {
    public func project(_ id: String) async throws -> ProjectDetail {
        try await decode(Call(path: ["projects", id]))
    }

    public func createProject(_ patch: ProjectPatch) async throws -> ProjectDetail {
        try await decode(Call(method: "POST", path: ["projects"], body: try Self.json(patch.fields)))
    }

    public func change(project id: String, _ patch: ProjectPatch) async throws -> ProjectDetail {
        try await decode(Call(method: "PATCH", path: ["projects", id], body: try Self.json(patch.fields)))
    }

    public func delete(project id: String, keepConversations: Bool,
                       agents: AgentSessionsChoice? = nil) async throws {
        try await perform(Call(method: "DELETE", path: ["projects", id],
                               query: [("keepConversations", keepConversations ? "true" : nil),
                                       ("agents", agents?.rawValue)]))
    }

    public func addMember(_ member: ProjectDetail.Member, project id: String) async throws {
        try await perform(Call(method: "POST", path: ["projects", id, "members"],
                               body: try Self.json(["kind": .string(member.kind), "principal": .string(member.principal)])))
    }

    public func removeMember(_ member: ProjectDetail.Member, project id: String) async throws -> ProjectDetail {
        try await decode(Call(method: "DELETE", path: ["projects", id, "members"],
                              query: [("kind", member.kind), ("principal", member.principal)]))
    }

    public func projectFiles(_ id: String, cursor: String? = nil) async throws -> ProjectFiles {
        try await decode(Call(path: ["projects", id, "files"], query: [("cursor", cursor)]))
    }

    public func addProjectFile(_ id: String, uploadID: String) async throws -> ProjectFile {
        struct Answer: Decodable { var file: ProjectFile }
        let answer: Answer = try await decode(Call(method: "POST", path: ["projects", id, "files"],
                                                   body: try Self.json(["uploadId": .string(uploadID)])))
        return answer.file
    }

    public func pinProjectFile(_ file: String, project id: String, _ pinned: Bool) async throws -> ProjectFile {
        try await decode(Call(method: "PATCH", path: ["projects", id, "files", file],
                              body: try Self.json(["pinned": .bool(pinned)])))
    }

    public func deleteProjectFile(_ file: String, project id: String) async throws {
        try await perform(Call(method: "DELETE", path: ["projects", id, "files", file]))
    }

    public func retryProjectFile(_ file: String, project id: String) async throws -> ProjectFile {
        try await decode(Call(method: "POST", path: ["projects", id, "files", file, "retry"]))
    }

    public func projectNotes(_ id: String, cursor: String? = nil) async throws -> ProjectNotes {
        try await decode(Call(path: ["projects", id, "memory"], query: [("cursor", cursor)]))
    }

    public func addProjectNote(_ text: String, project id: String) async throws -> ProjectNote {
        try await decode(Call(method: "POST", path: ["projects", id, "memory"], body: try Self.json(["text": .string(text)])))
    }

    public func changeProjectNote(_ note: String, project id: String, text: String) async throws -> ProjectNote {
        try await decode(Call(method: "PATCH", path: ["projects", id, "memory", note],
                              body: try Self.json(["text": .string(text)])))
    }

    public func deleteProjectNote(_ note: String, project id: String) async throws {
        try await perform(Call(method: "DELETE", path: ["projects", id, "memory", note]))
    }

    public func pastChats(_ id: String) async throws -> PastChatsIndex {
        try await decode(Call(path: ["projects", id, "past-chats"]))
    }

    /// Rebuilds the index, or makes it with a chosen model.
    public func reindexPastChats(_ id: String, model: String? = nil) async throws -> PastChatsIndex {
        try await decode(Call(method: "POST", path: ["projects", id, "past-chats"],
                              body: try Self.json(model.map { ["embeddingModelId": .string($0)] } ?? [:])))
    }

    public func retryPastChats(_ id: String) async throws -> PastChatsIndex {
        try await decode(Call(method: "POST", path: ["projects", id, "past-chats", "retry"]))
    }

    public func pastChatsModels() async throws -> PastChatsModels {
        try await decode(Call(path: ["projects", "past-chats-models"]))
    }

    public func linkableKnowledgeBases(cursor: String? = nil) async throws -> Page<LinkableKnowledgeBase> {
        try await page(["knowledge-bases"], cursor: cursor, limit: nil)
    }
}
