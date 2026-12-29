import Foundation

/// What the tools can do for the user now (`GET /tools`, newer than 0.97.0).
public struct ToolStatus: Decodable, Hashable, Sendable {
    public struct Reader: Decodable, Hashable, Sendable, Identifiable {
        public var id: String
        public var local: Bool?
    }
    public struct Extraction: Decodable, Hashable, Sendable {
        public var available: Bool
        public var reachable: Bool
        @Lossy public var documentReaders: [Reader]
        public var defaultDocumentReaderId: String?
        public var pdfOnly: Bool?
        public var maxBytes: Int
    }
    public struct Transcription: Decodable, Hashable, Sendable {
        public var available: Bool
        public var reachable: Bool
        @Lossy public var modelIds: [String]
        public var defaultModelId: String?
        public var maxBytes: Int
    }
    public struct Speech: Decodable, Hashable, Sendable {
        public var available: Bool
        public var reachable: Bool
        @Lossy public var modelIds: [String]
        public var defaultModelId: String?
        public var maxChars: Int
    }
    public var extraction: Extraction
    public var transcription: Transcription
    public var speech: Speech
}

public enum ToolRunKind: String, Sendable { case extraction, transcription }

/// An entry of the user's history of a tool: a file and the results made from it.
public struct ToolRun: Decodable, Hashable, Sendable, Identifiable {
    public struct Options: Decodable, Hashable, Sendable {
        public var model: String?
        public var language: String?
        public var pages: String?
    }
    public struct Entry: Decodable, Hashable, Sendable {
        public var key: String
        public var options: Options?
        public var producedBy: String?
        public var chars: Int?
        public var createdAt: String?
    }
    public var id: String
    public var tool: String?
    public var name: String
    public var type: String?
    public var size: Int
    public var createdAt: String?
    public var updatedAt: String?
    public var producedBy: String?
    @Lossy public var results: [Entry]
}

/// The text a run gave, with what is said about how it was made. Both tools answer this shape;
/// each leaves out what only the other has.
public struct ToolResult: Decodable, Hashable, Sendable {
    /// Of a stored result.
    public var key: String?
    public var text: String
    public var name: String
    public var cached: Bool?
    /// The history entry it is kept in, when it could be kept.
    @Soft public var run: ToolRun?
    public var pages: Int?
    public var type: String?
    public var documentReaderId: String?
    public var wholeRead: Bool?
    public var pagesIgnored: Bool?
    public var readerFallback: Bool?
    public var model: String?
    public var language: String?
    public var durationSeconds: Double?

    public init(text: String, name: String) {
        self.text = text; self.name = name
        _run = Soft(wrappedValue: nil)
    }
}

/// One entry and a stored result of it, the latest unless one was named.
public struct ToolRunDetail: Decodable, Sendable {
    public var run: ToolRun
    /// Absent when what was stored can't be read.
    @Soft public var result: ToolResult?
}

public struct SpeechVoices: Decodable, Hashable, Sendable {
    public struct Voice: Decodable, Hashable, Sendable, Identifiable {
        public var id: String
        public var label: String
    }
    @Lossy public var voices: [Voice]
    public var defaultVoice: String?
}

/// What a tool works on: a finished upload, or an entry of the history.
public enum ToolSource: Equatable, Sendable {
    case upload(String)
    case run(String)

    var field: (String, JSONValue) {
        switch self {
        case .upload(let id): ("uploadId", .string(id))
        case .run(let id): ("runId", .string(id))
        }
    }
}

extension CereaClient {
    public func toolStatus() async throws -> ToolStatus { try await decode(Call(path: ["tools"])) }

    private func toolCall(_ path: String, _ source: ToolSource, _ options: [(String, String)],
                          timeout: TimeInterval) async throws -> ToolResult {
        var body = [source.field.0: source.field.1]
        for (name, value) in options where !value.isEmpty { body[name] = .string(value) }
        return try await decode(Call(method: "POST", path: ["tools", path], body: try Self.json(body), timeout: timeout))
    }

    /// The text of a document. The reader may take minutes.
    public func extract(_ source: ToolSource, pages: String = "", reader: String = "") async throws -> ToolResult {
        try await toolCall("extractions", source, [("pages", pages), ("documentReaderId", reader)], timeout: 360)
    }

    /// The transcript of a recording.
    public func transcribeRecording(_ source: ToolSource, language: String = "", model: String = "") async throws -> ToolResult {
        try await toolCall("transcripts", source, [("language", language), ("model", model)], timeout: 420)
    }

    public func toolRuns(_ tool: ToolRunKind, cursor: String? = nil) async throws -> Page<ToolRun> {
        try await page(["tools", "runs"], cursor: cursor, limit: 20, query: [("tool", tool.rawValue)])
    }

    public func toolRun(_ id: String, result: String? = nil) async throws -> ToolRunDetail {
        try await decode(Call(path: ["tools", "runs", id], query: [("result", result)]))
    }

    public func deleteToolRun(_ id: String) async throws {
        try await perform(Call(method: "DELETE", path: ["tools", "runs", id]))
    }

    public func voices(model: String) async throws -> SpeechVoices {
        try await decode(Call(path: ["tools", "voices"], query: [("model", model)]))
    }

    /// One audio file. Nothing is kept by the server; cancelling the task cancels the request.
    public func speech(_ input: String, model: String, voice: String, speed: Double, format: String) async throws -> Data {
        var body: [String: JSONValue] = ["input": .string(input), "speed": .number(speed), "format": .string(format)]
        if !model.isEmpty { body["model"] = .string(model) }
        if !voice.isEmpty { body["voice"] = .string(voice) }
        return try await perform(Call(method: "POST", path: ["tools", "speech"], body: try Self.json(body),
                                      timeout: 360)).0
    }
}
