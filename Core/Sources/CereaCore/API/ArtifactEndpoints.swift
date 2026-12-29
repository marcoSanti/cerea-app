import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What a save of a hand edit answers.
public struct DocumentSaved: Decodable, Sendable {
    @Whole public var version: Int?
    public var unchanged: Bool?
}

extension CereaClient {
    /// Saves a hand edit of a Markdown or table artifact as a new version. `conflict`: the artifact
    /// changed since `baseVersion`.
    /// `leaf`: the last message of the branch shown. An older server ignores it.
    public func saveDocument(conversation id: String, identifier: String, key: String, message: String,
                             baseVersion: Int, content: String, beforeAssistant: Bool = false,
                             leaf: String? = nil) async throws -> DocumentSaved {
        var body: [String: JSONValue] = ["identifier": .string(identifier), "key": .string(key), "messageId": .string(message),
                                         "baseVersion": .int(baseVersion), "content": .string(content)]
        if beforeAssistant { body["beforeAssistant"] = .bool(true) }
        if let leaf { body["leafId"] = .string(leaf) }
        return try await decode(Call(method: "POST", path: ["conversations", id, "documents", "versions"],
                                     body: try Self.json(body)))
    }

    public enum EditorSignal: String, Sendable { case beat, ack, close }

    /// Says an editor is open. True when the assistant holds the document: stop editing.
    @discardableResult
    public func documentEditor(conversation id: String, identifier: String, key: String, _ signal: EditorSignal) async throws -> Bool {
        struct Answer: Decodable { var locked: Bool? }
        let answer: Answer = try await decode(Call(method: "POST", path: ["conversations", id, "documents", "editor"],
                                                   body: try Self.json(["identifier": .string(identifier), "key": .string(key),
                                                                        "action": .string(signal.rawValue)])))
        return answer.locked == true
    }

    private func bytes(_ call: Call) async throws -> (Data, HTTPURLResponse) {
        var call = call
        call.timeout = 180
        let (data, response) = try await perform(call)
        guard response.statusCode == 200 else { throw APIError.unreadable(status: response.statusCode) }
        return (data, response)
    }

    /// A Markdown document as `docx` or `pdf`.
    /// `message`: the one the version is counted from. An older server ignores it.
    public func exportDocument(conversation id: String, identifier: String, version: Int, format: String,
                               message: String? = nil) async throws -> Data {
        var query = [("identifier", identifier), ("version", String(version)), ("format", format)]
        if let message { query.append(("messageId", message)) }
        return try await bytes(Call(path: ["conversations", id, "documents", "export"], query: query)).0
    }

    /// Whether this server counts an artifact's versions on a branch of the chat, as its contract
    /// says: the export then takes the message the version is counted from.
    public func countsVersionsByBranch() async throws -> Bool {
        struct Contract: Decodable {
            struct Parameter: Decodable { var name: String? }
            struct Operation: Decodable { var parameters: [Parameter]? }
            struct Path: Decodable { var get: Operation? }
            struct Paths: Decodable {
                var export: Path?
                enum CodingKeys: String, CodingKey { case export = "/api/v3/conversations/{id}/documents/export" }
            }
            var paths: Paths
        }
        let contract: Contract = try await decode(Call(path: ["openapi.json"]))
        return contract.paths.export?.get?.parameters?.contains { $0.name == "messageId" } == true
    }

    /// Makes a Word file of a document and puts it in the chat; returns its name.
    public func makeDocumentFile(conversation id: String, identifier: String, version: Int, message: String) async throws -> String {
        struct Answer: Decodable { var name: String }
        let answer: Answer = try await decode(Call(method: "POST", path: ["conversations", id, "documents", "files"],
                                                   body: try Self.json(["identifier": .string(identifier),
                                                                        "version": .int(version), "messageId": .string(message)]),
                                                   timeout: 180))
        return answer.name
    }

    public func tableSpreadsheet(content: String, title: String) async throws -> Data {
        try await bytes(Call(method: "POST", path: ["tables", "xlsx"],
                             body: try Self.json(["content": .string(content), "title": .string(String(title.prefix(200)))]))).0
    }

    public func slidesPDF(content: String, logo: String?, notes: Bool) async throws -> Data {
        var body: [String: JSONValue] = ["content": .string(content), "notes": .bool(notes)]
        if let logo { body["logo"] = .string(logo) }
        return try await bytes(Call(method: "POST", path: ["slides", "pdf"], body: try Self.json(body))).0
    }

    /// The numbers of the slides that come out simpler in PowerPoint.
    public func slidesPowerPointCheck(content: String) async throws -> [Int] {
        struct Answer: Decodable { @Lossy var custom: [Int] }
        let answer: Answer = try await decode(Call(method: "POST", path: ["slides", "pptx", "check"],
                                                   body: try Self.json(["content": .string(content)])))
        return answer.custom
    }

    /// The file, and how many parts were left out.
    public func slidesPowerPoint(content: String) async throws -> (Data, dropped: Int) {
        let (data, response) = try await bytes(Call(method: "POST", path: ["slides", "pptx"],
                                                    body: try Self.json(["content": .string(content)])))
        return (data, response.value(forHTTPHeaderField: "X-Export-Dropped").flatMap { Int($0) } ?? 0)
    }

    /// The organisation's logo for slides, as a `data:` address; nil when it has none.
    public func slideLogo() async throws -> String? {
        do {
            let (data, response) = try await bytes(Call(path: ["slides", "logo"]))
            let type = response.value(forHTTPHeaderField: "Content-Type")?.split(separator: ";").first.map(String.init) ?? "image/png"
            return "data:\(type);base64," + data.base64EncodedString()
        } catch let error as APIError where error.code.known == .not_found {
            return nil
        }
    }
}
