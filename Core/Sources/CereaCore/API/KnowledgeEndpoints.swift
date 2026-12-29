import Foundation

public struct KnowledgeBase: Decodable, Hashable, Sendable, Identifiable {
    public struct Counts: Decodable, Hashable, Sendable {
        public var inProgress: Int?
        public var completed: Int?
        public var failed: Int?
        public var total: Int?
    }
    public struct Project: Decodable, Hashable, Sendable {
        public var id: String
        public var name: String
    }

    public var id: String
    public var name: String
    public var description: String?
    @Soft public var documentCounts: Counts?
    public var embeddingModelId: String?
    public var embeddingModelChosen: Bool?
    public var documentReaderId: String?
    /// Prepared with another search model than the server uses now.
    public var stale: Bool?
    public var owned: Bool?
    /// `owner` or `viewer`.
    public var role: String?
    /// A project's own space, not one of the user's bases.
    @Soft public var project: Project?
}

public struct KnowledgeDocument: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var createdAt: String?
    /// `pending`, `extracting`, `embedding`, `ready` or `failed`.
    public var status: String
    public var title: String
    public var filename: String?
    public var hasFile: Bool?
    @Whole public var chunkCount: Int?
    public var error: String?
    public var documentReaderId: String?
    public var readerFallback: Bool?

    /// Still being prepared: the list is read again.
    public var preparing: Bool { status != "ready" && status != "failed" }
}

public struct KnowledgeStatus: Decodable, Hashable, Sendable {
    public var ready: Bool
    public var detail: String?
    public var embeddingModelId: String?
    @Lossy public var embeddingModelIds: [String]
    @Whole public var maxDocumentBytes: Int?
}

public struct KnowledgeShare: Decodable, Hashable, Sendable, Identifiable {
    /// `user` or `group`.
    public var kind: String
    /// An email address or a group's name.
    public var principal: String
    public var role: String?
    public var id: String { kind + "/" + principal }
}

public struct KnowledgeText: Decodable, Hashable, Sendable {
    public var title: String
    public var text: String
}

public struct KnowledgeBaseDraft: Equatable, Sendable {
    public var name = ""
    public var description = ""
    /// Empty: the server's default.
    public var embeddingModelID = ""
    public var documentReaderID = ""
    public init() {}
}

extension CereaClient {
    public func knowledgeStatus() async throws -> KnowledgeStatus {
        try await decode(Call(path: ["knowledge-bases", "status"]))
    }

    public func knowledgeBases(cursor: String? = nil) async throws -> Page<KnowledgeBase> {
        try await page(["knowledge-bases"], cursor: cursor, limit: 500)
    }

    public func knowledgeBase(_ id: String) async throws -> KnowledgeBase {
        try await decode(Call(path: ["knowledge-bases", id]))
    }

    public func createKnowledgeBase(_ draft: KnowledgeBaseDraft) async throws -> KnowledgeBase {
        var body: [String: JSONValue] = ["name": .string(draft.name.trimmingCharacters(in: .whitespacesAndNewlines)),
                                         "description": .string(draft.description)]
        if !draft.embeddingModelID.isEmpty { body["embeddingModelId"] = .string(draft.embeddingModelID) }
        if !draft.documentReaderID.isEmpty { body["documentReaderId"] = .string(draft.documentReaderID) }
        return try await decode(Call(method: "POST", path: ["knowledge-bases"], body: try Self.json(body)))
    }

    /// For files added from now on. Nil: the server's default.
    public func setKnowledgeReader(_ id: String, _ reader: String?) async throws -> KnowledgeBase {
        try await decode(Call(method: "PATCH", path: ["knowledge-bases", id],
                              body: try Self.json(["documentReaderId": reader.map(JSONValue.string) ?? .null])))
    }

    public func deleteKnowledgeBase(_ id: String) async throws {
        try await perform(Call(method: "DELETE", path: ["knowledge-bases", id]))
    }

    public func knowledgeDocuments(_ base: String, cursor: String? = nil) async throws -> Page<KnowledgeDocument> {
        try await page(["knowledge-bases", base, "documents"], cursor: cursor, limit: 500)
    }

    public func addKnowledgeDocument(_ base: String, upload: String, title: String? = nil) async throws -> KnowledgeDocument {
        var body: [String: JSONValue] = ["uploadId": .string(upload)]
        if let title { body["title"] = .string(title) }
        return try await decode(Call(method: "POST", path: ["knowledge-bases", base, "documents"],
                                     body: try Self.json(body), timeout: 120))
    }

    public func addKnowledgeNote(_ base: String, text: String, title: String) async throws -> KnowledgeDocument {
        try await decode(Call(method: "POST", path: ["knowledge-bases", base, "documents", "text"],
                              body: try Self.json(["text": .string(text), "title": .string(title)]), timeout: 120))
    }

    public func deleteKnowledgeDocument(_ base: String, _ document: String) async throws {
        try await perform(Call(method: "DELETE", path: ["knowledge-bases", base, "documents", document]))
    }

    public func retryKnowledgeDocument(_ base: String, _ document: String) async throws -> KnowledgeDocument {
        try await decode(Call(method: "POST", path: ["knowledge-bases", base, "documents", document, "retry"]))
    }

    /// With another reader. Nil: the server's default.
    public func rereadKnowledgeDocument(_ base: String, _ document: String, reader: String?) async throws -> KnowledgeDocument {
        try await decode(Call(method: "POST", path: ["knowledge-bases", base, "documents", document, "reread"],
                              body: try Self.json(["documentReaderId": reader.map(JSONValue.string) ?? .null]),
                              timeout: 120))
    }

    public func knowledgeText(_ base: String, _ document: String) async throws -> KnowledgeText {
        try await decode(Call(path: ["knowledge-bases", base, "documents", document, "text"], timeout: 120))
    }

    /// The original file.
    public func downloadKnowledgeDocument(_ base: String, _ document: String, to destination: URL) async throws {
        let (data, _) = try await perform(Call(path: ["knowledge-bases", base, "documents", document, "content"],
                                               timeout: 300))
        try data.write(to: destination)
    }

    /// Prepares every document again. Nil: with the model it has. Empty: with the server's default.
    public func reindexKnowledgeBase(_ id: String, model: String?) async throws -> KnowledgeBase {
        var body: [String: JSONValue] = [:]
        if let model { body["embeddingModelId"] = .string(model) }
        return try await decode(Call(method: "POST", path: ["knowledge-bases", id, "reindex"],
                                     body: try Self.json(body), timeout: 120))
    }

    public func knowledgeShares(_ id: String, cursor: String? = nil) async throws -> Page<KnowledgeShare> {
        try await page(["knowledge-bases", id, "shares"], cursor: cursor, limit: 500)
    }

    /// `kind` is `user` (an email address) or `group` (its name).
    public func addKnowledgeShare(_ id: String, kind: String, principal: String) async throws -> KnowledgeShare {
        try await decode(Call(method: "POST", path: ["knowledge-bases", id, "shares"],
                              body: try Self.json(["kind": .string(kind), "principal": .string(principal)])))
    }

    public func removeKnowledgeShare(_ id: String, kind: String, principal: String) async throws {
        try await perform(Call(method: "DELETE", path: ["knowledge-bases", id, "shares"],
                               query: [("kind", kind), ("principal", principal)]))
    }
}
