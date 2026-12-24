import Foundation

/// The one channel out of a sealed MCP app: a narrow, typed reading of what its page posts.
/// Anything that is not one of these few messages is refused.
/// https://github.com/modelcontextprotocol/ext-apps (specification 2026-01-26)
public struct MCPAppBridge: Sendable {
    public static let maxMessageBytes = 64 * 1024

    public enum RequestID: Equatable, Sendable {
        case number(Int), string(String)
        var json: Any {
            switch self {
            case .number(let n): return n
            case .string(let s): return s
            }
        }
    }

    public enum Action: Equatable, Sendable {
        /// Send this JSON back to the page.
        case reply(String)
        /// Run the tool, then send `toolResult` or `failure`.
        case callTool(id: RequestID, name: String, argumentsJSON: String)
        case ignore
    }

    public var allowedTools: Set<String>
    public init(allowedTools: Set<String>) { self.allowedTools = allowedTools }

    public func handle(_ message: String) -> Action {
        guard message.utf8.count <= Self.maxMessageBytes,
              let object = (try? JSONSerialization.jsonObject(with: Data(message.utf8))) as? [String: Any],
              object["jsonrpc"] as? String == "2.0", let method = object["method"] as? String else { return .ignore }
        let id: RequestID?
        if let s = object["id"] as? String, s.utf8.count <= 128 { id = .string(s) }
        else if let n = object["id"] as? NSNumber, !Self.isBoolean(n), n.doubleValue == Double(n.intValue) {
            id = .number(n.intValue)
        }
        else { id = nil }
        // Notifications (no id) need no answer, and do nothing here.
        guard let id else { return .ignore }
        switch method {
        case "ui/initialize":
            return .reply(Self.result(id, [
                "protocolVersion": "2026-01-26",
                "hostInfo": ["name": "Cerea", "version": "1"],
                "hostCapabilities": ["serverTools": [String: Any]()],
                "hostContext": ["displayMode": "inline"],
            ]))
        case "ping":
            return .reply(Self.result(id, [:]))
        case "tools/call":
            guard let params = object["params"] as? [String: Any], let name = params["name"] as? String,
                  allowedTools.contains(name) else { return .reply(Self.failure(id, code: -32602, message: "Unknown tool")) }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            guard let data = try? JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys]) else {
                return .reply(Self.failure(id, code: -32602, message: "Invalid arguments"))
            }
            return .callTool(id: id, name: name, argumentsJSON: String(decoding: data, as: UTF8.self))
        default:
            return .reply(Self.failure(id, code: -32601, message: "Method not found"))
        }
    }

    public static func toolResult(_ id: RequestID, text: String) -> String {
        result(id, ["content": [["type": "text", "text": text]]])
    }

    public static func failure(_ id: RequestID, code: Int, message: String) -> String {
        encode(["jsonrpc": "2.0", "id": id.json, "error": ["code": code, "message": message] as [String: Any]])
    }

    private static func result(_ id: RequestID, _ value: [String: Any]) -> String {
        encode(["jsonrpc": "2.0", "id": id.json, "result": value])
    }

    /// JSON's true and false come as numbers too, stored as a C char or bool.
    private static func isBoolean(_ number: NSNumber) -> Bool {
        #if canImport(Darwin)
        return CFGetTypeID(number) == CFBooleanGetTypeID()
        #else
        return String(cString: number.objCType) == "c"
        #endif
    }

    private static func encode(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}
