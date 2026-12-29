import Foundation

/// Calls for what stands inside a chat.
public extension CereaClient {
    /// Takes back what a reply's memory card says was stored: a note goes, a forgotten one comes
    /// back, an added file is removed. API revision 2.
    func undoMemory(_ update: MemoryUpdate) async throws {
        guard let undo = MemoryUndo(update) else { throw APIError(status: 0, code: Open(.not_found)) }
        try await perform(Call(method: undo.method, path: undo.path,
                               body: try undo.text.map { try Self.json(["text": .string($0)]) }))
    }
}

/// What undoing a memory card asks of the server. Nil when the card does not name enough.
public struct MemoryUndo: Equatable, Sendable {
    public var method: String
    public var path: [String]
    /// The note to store again.
    public var text: String?

    public init?(_ update: MemoryUpdate) {
        let file = update.action == "file_added"
        let base = update.scope == "knowledge_base" ? update.knowledgeBaseId : nil
        let project = update.scope == "knowledge_base" ? nil : update.projectId
        let root: [String]
        if let base { root = ["knowledge-bases", base, "documents"] }
        else if let project { root = ["projects", project, file ? "files" : "memory"] }
        else if update.scope == "project" { return nil }
        else { root = ["memories"] }
        switch update.action {
        case "file_added":
            guard let id = update.documentId, base != nil || project != nil else { return nil }
            (method, path) = ("DELETE", root + [id])
        case "remembered":
            guard base == nil, let id = update.memoryId else { return nil }
            (method, path) = ("DELETE", root + [id])
        case "forgot":
            guard base == nil, !update.text.isEmpty else { return nil }
            (method, path, text) = ("POST", root, update.text)
        default:
            // A replaced file's old text is gone.
            return nil
        }
    }
}

extension CereaClient {
    /// The first hundred knowledge bases, for the message box's chooser (API revision 2).
    public func knowledgeChoices() async throws -> [LiveChoices.Base] {
        struct Item: Decodable { var id: String; var name: String }
        var out: [LiveChoices.Base] = [], cursor: String?
        for _ in 0..<50 {
            let found: Page<Item> = try await page(["knowledge-bases"], cursor: cursor, limit: 100)
            out += found.items.map { LiveChoices.Base(id: $0.id, name: $0.name) }
            cursor = found.nextCursor
            if cursor == nil { break }
        }
        return out
    }
}
