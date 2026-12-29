import Foundation

/// What saving a new version of a chat's file answers.
public struct FileVersionSaved: Decodable, Sendable {
    public var fileId: String
    public var version: FileVersion
    /// The bytes are those of a version the file has: nothing was saved.
    public var unchanged: Bool?
    /// A newer version this save does not contain. Both are kept.
    public var supersededVersionId: String?
}

extension CereaClient {
    /// Saves an upload as a new version of a file of a chat. It never overwrites.
    /// - `baseVersion`, `baseContentKey`: the version the new bytes started from, as read.
    /// - `leaf`: the last message of the branch shown.
    /// - `request`: chosen by the client. Sent again, it answers the same and saves nothing.
    public func createFileVersion(conversation id: String, file: String, upload: String, baseVersion: String,
                                  baseContentKey: String, leaf: String, request: String) async throws -> FileVersionSaved {
        let body: [String: JSONValue] = ["uploadId": .string(upload), "baseVersionId": .string(baseVersion),
                                         "baseContentKey": .string(baseContentKey), "leafId": .string(leaf),
                                         "requestId": .string(request)]
        return try await decode(Call(method: "POST", path: ["conversations", id, "files", file, "versions"],
                                     body: try Self.json(body), timeout: 180))
    }
}
