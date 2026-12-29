import Foundation

/// A tool's page to show under its row, with what the page is given: the call's arguments and result.
public struct LiveApp: Identifiable, Equatable, Sendable {
    public var conversationID: String
    public var messageID: String
    /// The call it came with.
    public var callID: String
    public var app: McpApp
    public var input: [String: JSONValue]
    /// The result's content blocks, and its structured content.
    public var content: [JSONValue]
    public var structured: [String: JSONValue]?
    /// The server cut the input or the result: both are read whole before the page gets them.
    public var truncated: Bool

    public var id: String { conversationID + "/" + messageID + "/" + callID }

    public init(conversationID: String, messageID: String, callID: String, app: McpApp,
                input: [String: JSONValue] = [:], content: [JSONValue] = [], structured: [String: JSONValue]? = nil,
                truncated: Bool = false) {
        self.conversationID = conversationID; self.messageID = messageID; self.callID = callID; self.app = app
        self.input = input; self.content = content; self.structured = structured; self.truncated = truncated
    }

    /// The page of a call that succeeded; nil when it has none.
    public init?(conversationID: String, messageID: String, update: ToolUpdate, parameters: [String: JSONValue]?) {
        guard let result = update.result, result.status == "success", let app = result.app else { return nil }
        self.init(conversationID: conversationID, messageID: messageID, callID: update.uuid, app: app,
                  input: app.input ?? (update.call?.parameters ?? result.call?.parameters ?? parameters ?? [:]).mapValues(Self.expanded),
                  truncated: update.truncated == true)
        let output = result.outputs?.first
        if let list = output?["content"]?.array, !list.isEmpty {
            content = list
        } else {
            content = [.object(["type": .string("text"), "text": .string(output?["text"]?.string ?? "")])]
        }
        structured = output?["structured"]?.object
    }

    /// A string holding a JSON object or list stands for it: how an argument that is one is kept.
    static func expanded(_ value: JSONValue) -> JSONValue {
        guard let text = value.string,
              let first = text.first(where: { !$0.isWhitespace }), first == "{" || first == "[",
              let parsed = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)),
              parsed.object != nil || parsed.array != nil else { return value }
        return parsed
    }

    /// Whether this is the page already shown: the same call with the same app. What the server
    /// keeps of its data can differ from what came while the reply was written (long values are cut),
    /// and the page has its data already.
    public func samePage(as other: LiveApp) -> Bool {
        var one = app, two = other.app
        one.input = nil
        two.input = nil
        return id == other.id && one == two
    }

    /// The result as the page is given it (an MCP `CallToolResult`).
    public var result: JSONValue {
        var out: [String: JSONValue] = ["content": .array(content)]
        if let structured { out["structuredContent"] = .object(structured) }
        return .object(out)
    }
}
