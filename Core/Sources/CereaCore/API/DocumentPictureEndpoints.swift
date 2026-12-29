import Foundation

/// A picture kept as a file of a chat for its documents (newer than 0.97.0).
public struct DocumentPicture: Decodable, Sendable {
    /// What the Markdown holds: `cerea-file:<sha256>`.
    public var ref: String
}

extension CereaClient {
    public func addDocumentPicture(conversation id: String, uploadID: String) async throws -> DocumentPicture {
        try await decode(Call(method: "POST", path: ["conversations", id, "documents", "pictures"],
                              body: try Self.json(["uploadId": .string(uploadID)]), timeout: 180))
    }

    public func documentPicture(conversation id: String, sha256: String) async throws -> Data {
        let (data, response) = try await perform(Call(path: ["conversations", id, "documents", "pictures", sha256], timeout: 180))
        guard response.statusCode == 200 else { throw APIError.unreadable(status: response.statusCode) }
        return data
    }
}

/// The raster pictures a document can hold, told by their first bytes. Never SVG, which can hold
/// links and more.
public enum RasterPicture {
    public static let limit = 30 * 1024 * 1024

    public static func type(of data: Data) -> String? {
        let head = [UInt8](data.prefix(12))
        if head.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if head.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if head.starts(with: Array("GIF8".utf8)) { return "image/gif" }
        if head.count == 12, head.starts(with: Array("RIFF".utf8)), Array(head[8...]) == Array("WEBP".utf8) { return "image/webp" }
        return nil
    }
}
