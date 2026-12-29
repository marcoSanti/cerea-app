import Foundation

public struct Memory: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var text: String
    /// `model` when the assistant wrote it in a chat, else `user`.
    public var source: String?
    public var conversationId: String?
    /// Sent with each message. The oldest are left out when not all fit.
    public var inPrompt: Bool?
    public var createdAt: String?

    /// The longest a memory may be.
    public static let longest = 400
}

public struct Skill: Decodable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var description: String?
    /// `user`, or `deployment`: offered to everybody, and not changed here.
    public var scope: String?
    public var enabled: Bool
    public var updatedAt: String?
    @Lossy public var files: [String]
    /// Its instructions, when one skill is read.
    public var content: String?

    public var own: Bool { scope != "deployment" }
}

public struct SkillFile: Decodable, Hashable, Sendable {
    public var path: String
    public var content: String
    /// `utf-8` or `base64`.
    public var encoding: String?
    public var isText: Bool { encoding != "base64" }
}

extension CereaClient {
    public func memories(cursor: String? = nil) async throws -> Page<Memory> {
        try await page(["memories"], cursor: cursor, limit: 200)
    }

    public func createMemory(_ text: String) async throws -> Memory {
        try await decode(Call(method: "POST", path: ["memories"], body: try Self.json(["text": .string(text)])))
    }

    public func updateMemory(_ id: String, text: String) async throws -> Memory {
        try await decode(Call(method: "PATCH", path: ["memories", id], body: try Self.json(["text": .string(text)])))
    }

    public func deleteMemory(_ id: String) async throws {
        try await perform(Call(method: "DELETE", path: ["memories", id]))
    }

    public func skills(cursor: String? = nil) async throws -> Page<Skill> {
        try await page(["skills"], cursor: cursor, limit: 500)
    }

    public func skill(_ id: String) async throws -> Skill {
        try await decode(Call(path: ["skills", id]))
    }

    public func createSkill(content: String) async throws -> Skill {
        try await decode(Call(method: "POST", path: ["skills"], body: try Self.json(["content": .string(content)])))
    }

    public func updateSkill(_ id: String, content: String? = nil, enabled: Bool? = nil) async throws -> Skill {
        var body: [String: JSONValue] = [:]
        if let content { body["content"] = .string(content) }
        if let enabled { body["enabled"] = .bool(enabled) }
        return try await decode(Call(method: "PATCH", path: ["skills", id], body: try Self.json(body)))
    }

    public func deleteSkill(_ id: String) async throws {
        try await perform(Call(method: "DELETE", path: ["skills", id]))
    }

    /// A skill from a zip of its folder.
    public func importSkill(zip: Data, fileName: String) async throws -> Skill {
        let boundary = "cerea-" + UUID().uuidString
        let safe = fileName.filter { !$0.isNewline && $0 != "\"" && $0 != "\\" }
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(safe)\"\r\nContent-Type: application/zip\r\n\r\n".utf8)
        body.append(zip)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return try await decode(Call(method: "POST", path: ["skills", "import"], body: body,
                                     headers: ["Content-Type": "multipart/form-data; boundary=\(boundary)"],
                                     timeout: 120))
    }

    public func skillFile(_ id: String, path: String) async throws -> SkillFile {
        try await decode(Call(path: ["skills", id, "files"], query: [("path", path)]))
    }

    public func deleteSkillFile(_ id: String, path: String) async throws -> Skill {
        try await decode(Call(method: "DELETE", path: ["skills", id, "files"], query: [("path", path)]))
    }
}
