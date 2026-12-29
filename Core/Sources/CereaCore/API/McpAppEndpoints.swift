import Foundation

/// An MCP app's page that a tool's result came with (`Update.tool.result.app`). The page and all it
/// sends are untrusted: it comes from the connector. The rules are in Cerea's docs/dev/public-api-artifacts.md.
public struct McpApp: Decodable, Hashable, Sendable {
    public struct Network: Decodable, Hashable, Sendable {
        @Lossy public var connect: [String]
        @Lossy public var resources: [String]
        @Lossy public var frames: [String]

        public init(connect: [String] = [], resources: [String] = [], frames: [String] = []) {
            _connect = Lossy(wrappedValue: connect)
            _resources = Lossy(wrappedValue: resources)
            _frames = Lossy(wrappedValue: frames)
        }
    }

    /// Names the stored page.
    public var id: String
    public var connector: String
    /// The connector's name, to show.
    public var server: String
    public var tool: String
    public var uri: String
    @Whole public var size: Int?
    public var prefersBorder: Bool?
    public var network: Network?
    public var input: [String: JSONValue]?
    public var contentSecurityPolicy: String?
}

/// What the server made of a call a page asked for.
public struct McpAppCallAnswer: Decodable, Sendable {
    public struct Result: Decodable, Hashable, Sendable {
        public var content: [JSONValue]?
        public var structuredContent: [String: JSONValue]?
        public var isError: Bool?
    }
    public struct Asked: Decodable, Hashable, Sendable {
        public var id: String
        /// `server:tool`.
        public var tool: String?
    }
    /// `done`, `approval_required` or `denied`.
    public var status: String
    public var result: Result?
    public var approval: Asked?
}

/// The user's own answer to a call that needs it, with the id the server issued for exactly that call.
public struct McpAppApprovalAnswer: Equatable, Sendable {
    public enum Choice: String, Sendable { case once, conversation, deny }
    public var id: String
    public var choice: Choice
    public init(id: String, choice: Choice) { self.id = id; self.choice = choice }
}

extension CereaClient {
    /// The page's HTML, sent as plain text. It is shown only in the sealed web view.
    public func mcpAppPage(conversation id: String, app: String) async throws -> Data {
        try await perform(Call(path: ["conversations", id, "mcp-apps", app, "content"])).0
    }

    /// Runs a tool a page asked for, on the page's own connector. Never sent twice.
    public func callMcpAppTool(conversation id: String, connector: String, tool: String,
                               arguments: [String: JSONValue], approval: McpAppApprovalAnswer? = nil) async throws -> McpAppCallAnswer {
        var body: [String: JSONValue] = ["connector": .string(connector), "tool": .string(tool), "arguments": .object(arguments)]
        if let approval { body["approval"] = .object(["id": .string(approval.id), "choice": .string(approval.choice.rawValue)]) }
        return try await decode(Call(method: "POST", path: ["conversations", id, "mcp-apps", "calls"],
                                     body: try Self.json(body), timeout: 300, alone: true))
    }

    /// Says once that a page failed, for the server's log: kinds and addresses, never a message.
    public func reportMcpAppErrors(conversation id: String, connector: String, uri: String,
                                   errors: [(kind: String, source: String?)]) async throws {
        let list: [JSONValue] = errors.map { error in
            var entry: [String: JSONValue] = ["kind": .string(error.kind)]
            if let source = error.source { entry["source"] = .string(String(source.prefix(300))) }
            return .object(entry)
        }
        try await perform(Call(method: "POST", path: ["conversations", id, "mcp-apps", "reports"],
                               body: try Self.json(["connector": .string(connector), "uri": .string(uri), "errors": .array(list)]),
                               alone: true))
    }
}
