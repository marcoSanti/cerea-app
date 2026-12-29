import Foundation

/// What the form of a custom assistant holds.
public struct CustomModelDraft: Equatable, Sendable {
    public static let nameLimit = 60, descriptionLimit = 160, promptLimit = 20_000

    public var name = ""
    public var baseModelID = ""
    public var description = ""
    public var instructions = ""
    public init(name: String = "", baseModelID: String = "", description: String = "", instructions: String = "") {
        self.name = name; self.baseModelID = baseModelID; self.description = description
        self.instructions = instructions
    }

    public init(_ model: CustomModel) {
        self.init(name: model.name, baseModelID: model.baseModelId, description: model.description ?? "",
                  instructions: model.systemPrompt ?? "")
    }

    /// The server wants a name, a base model and instructions.
    public var complete: Bool {
        !name.allSatisfy(\.isWhitespace) && !baseModelID.isEmpty && !instructions.allSatisfy(\.isWhitespace)
    }

    var json: [String: JSONValue] {
        let about = description.trimmingCharacters(in: .whitespacesAndNewlines)
        return ["name": .string(name.trimmingCharacters(in: .whitespacesAndNewlines)),
                "baseModelId": .string(baseModelID), "systemPrompt": .string(instructions),
                // Always sent, so that clearing it clears it.
                "description": about.isEmpty ? .null : .string(about)]
    }
}

extension CereaClient {
    public func createCustomModel(_ draft: CustomModelDraft) async throws -> CustomModel {
        try await decode(Call(method: "POST", path: ["custom-models"], body: try Self.json(draft.json)))
    }

    public func updateCustomModel(_ id: String, _ draft: CustomModelDraft) async throws -> CustomModel {
        try await decode(Call(method: "PATCH", path: ["custom-models", id], body: try Self.json(draft.json)))
    }

    /// Chats on it move to its base model.
    public func deleteCustomModel(_ id: String) async throws {
        try await perform(Call(method: "DELETE", path: ["custom-models", id]))
    }
}
