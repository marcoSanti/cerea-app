import Foundation

/// Something the model made, as the lists of artifacts name it (newer than 0.97.0).
public struct ArtifactItem: Decodable, Hashable, Sendable, Identifiable {
    public struct Agent: Decodable, Hashable, Sendable {
        public var artifactId: String
        public var computerId: String
        public var sessionId: String
        public var computerName: String?
        public var sessionTitle: String?
    }
    public struct Withheld: Decodable, Hashable, Sendable { public var rule: String? }

    /// "file" the model made, "artifact" a document inside a message, "agent" a file an agent showed.
    public var kind: String
    public var name: String
    public var identifier: String
    public var type: String
    public var versionCount: Int?
    public var updatedAt: String?
    public var conversationId: String?
    public var conversationTitle: String?
    public var size: Int?
    public var fileId: String?
    public var versionId: String?
    public var withheld: Withheld?
    public var agent: Agent?

    public var id: String { agent.map { "agent:" + $0.artifactId } ?? "\(conversationId ?? "")/\(kind)/\(identifier)" }

    public var file: FileVersionRef? {
        guard kind == "file", withheld == nil, let conversationId, let fileId, let versionId else { return nil }
        return FileVersionRef(conversationID: conversationId, fileID: fileId, versionID: versionId)
    }

    public var savable: Bool {
        file != nil || (kind == "artifact" && conversationId != nil) || (agent != nil && versionId != nil && withheld == nil)
    }

    /// What a saved copy is called: the name, with an ending that says what it is.
    public var fileName: String {
        // An agent's file may be named by its path.
        if kind == "agent" { return (name as NSString).lastPathComponent }
        guard kind == "artifact", (name as NSString).pathExtension.isEmpty else { return name }
        let endings = ["html": "html", "markdown": "md", "svg": "svg", "react": "jsx", "mermaid": "mmd",
                       "table": "csv", "slides": "md"]
        return name + "." + (endings[type] ?? "txt")
    }
}

extension CereaClient {
    /// What was made in the chats of a project, or with no project given in the chats of none.
    public func artifacts(projectID: String?, search: String? = nil, cursor: String? = nil) async throws -> Page<ArtifactItem> {
        try await page(["artifacts"], cursor: cursor, limit: nil, query: [
            ("projectId", projectID ?? "none"), ("q", search?.isEmpty == false ? search : nil),
        ])
    }

    /// The latest text of a document that lives inside a chat's messages.
    public func artifactContent(conversation id: String, identifier: String) async throws -> Data {
        let (data, response) = try await perform(Call(path: ["conversations", id, "artifacts", "content"],
                                                      query: [("identifier", identifier)]))
        guard response.statusCode == 200 else { throw APIError.unreadable(status: response.statusCode) }
        return data
    }

    /// Keeps the current version. A version with a share link stays; how many were deleted and kept.
    public func deleteOlderArtifactVersions(conversation id: String, identifier: String) async throws
        -> (deleted: Int, keptShared: Int) {
        struct Answer: Decodable { var deleted: Int; var keptShared: Int }
        let answer: Answer = try await decode(Call(method: "DELETE",
                                                   path: ["conversations", id, "artifacts", "older-versions"],
                                                   query: [("identifier", identifier)]))
        return (answer.deleted, answer.keptShared)
    }
}
