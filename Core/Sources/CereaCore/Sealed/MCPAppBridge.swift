import Foundation

/// The host's side of the MCP Apps messages between an app's page and Cerea: a narrow, typed reading
/// of what the page posts, and the messages it is sent. Only the few requests the web interface
/// answers are read; every other one is refused. Rules of what each may do are `McpAppSession`'s.
/// https://github.com/modelcontextprotocol/ext-apps (specification 2026-01-26)
public enum MCPAppBridge {
    public static let maxMessageBytes = 1024 * 1024
    public static let protocolVersion = "2026-01-26"
    static let knownVersions = ["2026-01-26", "2025-11-21"]
    public static let maxMessageCharacters = 4000

    public enum Request: Equatable, Sendable {
        case initialize(id: JSONValue, version: String)
        /// The page says it is ready for the tool's input and result.
        case initialized
        case ping(id: JSONValue)
        case callTool(id: JSONValue, name: String, arguments: [String: JSONValue])
        /// A message the page suggests. `text` is nil when it is not one the app takes.
        case message(id: JSONValue, text: String?)
        case openLink(id: JSONValue, url: String)
        case displayMode(id: JSONValue, mode: String)
        case sizeChanged(height: Double)
        case log(level: String, text: String)
        /// A request the app does not have.
        case refused(id: JSONValue, code: Int, message: String)
        case ignore
    }

    public static func read(_ message: JSONValue) -> Request {
        guard let object = message.object, object["jsonrpc"]?.string == "2.0",
              let method = object["method"]?.string else { return .ignore }
        let params = object["params"]?.object ?? [:]
        let id: JSONValue?
        switch object["id"] {
        case .string(let s) where s.utf8.count <= 128: id = .string(s)
        case .int(let n): id = .int(n)
        default: id = nil
        }
        // A notification needs no answer.
        guard let id else {
            guard object["id"] == nil else { return .ignore }
            switch method {
            case "ui/notifications/initialized": return .initialized
            case "ui/notifications/size-changed":
                switch params["height"] {
                case .int(let n): return .sizeChanged(height: Double(n))
                case .number(let n) where n.isFinite: return .sizeChanged(height: n)
                default: return .ignore
                }
            case "notifications/message":
                let data = params["data"]
                return .log(level: params["level"]?.string ?? "", text: data?.string ?? data.map(compact) ?? "")
            default: return .ignore
            }
        }
        switch method {
        case "ui/initialize":
            let asked = params["protocolVersion"]?.string ?? ""
            return .initialize(id: id, version: knownVersions.contains(asked) ? asked : protocolVersion)
        case "ping": return .ping(id: id)
        case "tools/call":
            guard let name = params["name"]?.string, !name.isEmpty, name.utf8.count <= 200 else {
                return .refused(id: id, code: -32602, message: "Unknown tool")
            }
            if let given = params["arguments"], given.object == nil, given != .null {
                return .refused(id: id, code: -32602, message: "Invalid arguments")
            }
            return .callTool(id: id, name: name, arguments: params["arguments"]?.object ?? [:])
        case "ui/message": return .message(id: id, text: suggestion(params))
        case "ui/open-link": return .openLink(id: id, url: params["url"]?.string ?? "")
        case "ui/request-display-mode": return .displayMode(id: id, mode: params["mode"]?.string ?? "")
        default: return .refused(id: id, code: -32601, message: "Method not found")
        }
    }

    /// Role `user` with text blocks only; anything else is refused whole.
    private static func suggestion(_ params: [String: JSONValue]) -> String? {
        guard params["role"]?.string == "user", let content = params["content"] else { return nil }
        let blocks = content.array ?? [content]
        var texts: [String] = []
        for block in blocks {
            guard block["type"]?.string == "text", let text = block["text"]?.string else { return nil }
            texts.append(text)
        }
        guard !texts.isEmpty else { return nil }
        let text = VisibleText.capped(texts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines),
                                      scalars: maxMessageCharacters)
        return text.isEmpty ? nil : text
    }

    public static func initializeResult(_ id: JSONValue, version: String, context: [String: JSONValue]) -> String {
        result(id, .object([
            "protocolVersion": .string(version),
            "hostInfo": .object(["name": .string("Cerea"), "version": .string("1.0.0")]),
            "hostCapabilities": .object([
                "openLinks": .object([:]), "serverTools": .object([:]),
                "message": .object(["text": .object([:])]), "logging": .object([:]),
            ]),
            "hostContext": .object(context),
        ]))
    }

    public static func result(_ id: JSONValue, _ value: JSONValue) -> String {
        compact(.object(["jsonrpc": .string("2.0"), "id": id, "result": value]))
    }

    public static func failure(_ id: JSONValue, code: Int, message: String) -> String {
        compact(.object(["jsonrpc": .string("2.0"), "id": id,
                         "error": .object(["code": .int(code), "message": .string(message)])]))
    }

    public static func notification(_ method: String, _ params: [String: JSONValue]) -> String {
        compact(.object(["jsonrpc": .string("2.0"), "method": .string(method), "params": .object(params)]))
    }

    public static func request(_ id: Int, _ method: String, _ params: [String: JSONValue]) -> String {
        compact(.object(["jsonrpc": .string("2.0"), "id": .int(id), "method": .string(method), "params": .object(params)]))
    }

    static func compact(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? String(decoding: encoder.encode(value), as: UTF8.self)) ?? ""
    }
}
