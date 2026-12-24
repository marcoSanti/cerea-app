import Foundation

public struct AgentQuestion: Hashable, Sendable {
    public struct Field: Hashable, Sendable {
        public let name: String
        public let title: String
        public let detail: String
        public let options: [String]
        public let multiple: Bool
    }
    public let fields: [Field]
}

public struct AgentItem: Identifiable, Equatable {
    public enum Kind: Equatable {
        case user(String, pending: Bool)
        case text(String)
        case reasoning(String)
        case tool(name: String, summary: String, state: ToolState, input: String, output: String)
        case plan(goal: String, steps: [(String, String)])
        case approval(title: String, tool: String, detail: String, readOnly: Bool, reviewing: Bool, child: String?, answer: String?)
        case question(message: String, AgentQuestion, child: String?, answer: String?)
        case notice(String)

        public static func == (a: Kind, b: Kind) -> Bool { String(describing: a) == String(describing: b) }
    }
    public enum ToolState: Sendable { case running, done, failed }
    public let id: String
    public var kind: Kind
    public static func == (a: AgentItem, b: AgentItem) -> Bool { a.id == b.id && a.kind == b.kind }
}

/// An agent session's transcript, folded from the server's updates.
public struct AgentFold {
    public private(set) var items: [AgentItem] = []
    public var running = false
    public var loaded = false
    public private(set) var hasEarlier = false
    private var seenUserIds = Set<String>()
    private var repeatedUser = false

    public init() {}

    /// A message just sent, shown before the machine echoes it.
    public mutating func addPending(_ text: String, id: String) {
        items.append(AgentItem(id: id, kind: .user(text, pending: true)))
        running = true
    }

    public mutating func remove(_ id: String) { items.removeAll { $0.id == id } }

    /// Takes one update. True when the session's state changed, so the session list is out of date.
    @discardableResult
    public mutating func apply(_ u: [String: Any]) -> Bool {
        switch u["type"] as? String ?? "" {
        case "reset": items = []; seenUserIds = []; repeatedUser = false; running = false
        case "historyDone": loaded = true
        case "historyMeta": hasEarlier = u["hasMore"] as? Bool ?? false
        case "messageBoundary":
            guard (u["role"] as? String) == "user", let mid = u["messageId"] as? String else { break }
            repeatedUser = seenUserIds.contains(mid); seenUserIds.insert(mid)
        case "user":
            if repeatedUser { repeatedUser = false; break }
            let text = u["text"] as? String ?? ""
            if let i = items.firstIndex(where: { if case .user(let t, true) = $0.kind { return t == text } else { return false } }) {
                items[i].kind = .user(text, pending: false)   // the machine's echo of what was just sent
            } else {
                items.append(AgentItem(id: "u\(items.count)-\(UUID().uuidString.prefix(6))", kind: .user(text, pending: false)))
            }
        case "stream":
            let token = u["token"] as? String ?? "", part = "t:\(u["partId"] as? String ?? "-")"
            // A part that resumes after something else gets its own item, with its own id.
            if let last = items.last, case .text(let t) = last.kind, last.id == part || last.id.hasPrefix(part + "#") {
                items[items.count - 1].kind = .text(t + token)
            } else {
                let id = items.contains { $0.id == part } ? "\(part)#\(items.count)" : part
                items.append(AgentItem(id: id, kind: .text(token)))
            }
        case "reasoning":
            let token = u["token"] as? String ?? ""
            if let last = items.last, case .reasoning(let t) = last.kind { items[items.count - 1].kind = .reasoning(t + token) }
            else { items.append(AgentItem(id: "r\(items.count)", kind: .reasoning(token))) }
        case "tool": tool(u)
        case "plan":
            let steps = (u["steps"] as? [[String: Any]] ?? []).map { ($0["step"] as? String ?? "", $0["status"] as? String ?? "pending") }
            upsert("p:\(u["uuid"] as? String ?? "plan")", .plan(goal: u["goal"] as? String ?? "", steps: steps))
        case "elicitation": elicitation(u)
        case "turnState":
            let s = u["state"] as? String ?? ""
            running = s == "running" || s == "waiting-permission"
            if s == "error", let e = u["error"] as? String, !e.isEmpty { items.append(AgentItem(id: "e\(items.count)", kind: .notice(e))) }
            return true
        default: break
        }
        return false
    }

    private mutating func upsert(_ id: String, _ kind: AgentItem.Kind) {
        if let i = items.lastIndex(where: { $0.id == id }) { items[i].kind = kind } else { items.append(AgentItem(id: id, kind: kind)) }
    }

    private mutating func tool(_ u: [String: Any]) {
        guard let uuid = u["uuid"] as? String else { return }
        let id = "tool:\(uuid)"
        var name = "tool", input = "", output = "", state = AgentItem.ToolState.running
        if case .tool(let n, _, let s, let i, let o)? = items.first(where: { $0.id == id })?.kind { name = n; input = i; output = o; state = s }
        func take(_ call: [String: Any]?) {
            guard let call else { return }
            name = call["name"] as? String ?? name
            if let p = call["parameters"] as? [String: Any], !p.isEmpty { input = Self.pretty(p) }
        }
        switch u["subtype"] as? String ?? "" {
        case "call": take(u["call"] as? [String: Any])
        case "result":
            let r = u["result"] as? [String: Any]
            take(r?["call"] as? [String: Any])
            state = (r?["status"] as? String) == "error" ? .failed : .done
            output = Self.outputText(r?["outputs"] as? [[String: Any]] ?? [], error: r?["message"] as? String)
        case "error": state = .failed; output = u["message"] as? String ?? "Failed"
        default: return
        }
        let params = (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any]
        upsert(id, .tool(name: name, summary: Self.summary(name, params), state: state, input: input, output: output))
    }

    private mutating func elicitation(_ u: [String: Any]) {
        if (u["subtype"] as? String) == "resolved" {
            guard let eid = u["elicitationId"] as? String else { return }
            let answer = (u["action"] as? String) == "accept" ? "Allowed" : "Declined"
            let id = "ask:\(eid)"
            guard let i = items.firstIndex(where: { $0.id == id }) else { return }
            switch items[i].kind {
            case .approval(let t, let tool, let d, let ro, let rv, let c, _): items[i].kind = .approval(title: t, tool: tool, detail: d, readOnly: ro, reviewing: rv, child: c, answer: answer)
            case .question(let m, let q, let c, _): items[i].kind = .question(message: m, q, child: c, answer: answer)
            default: break
            }
            return
        }
        guard let r = u["request"] as? [String: Any], let eid = r["elicitationId"] as? String else { return }
        let child = r["childSessionId"] as? String
        let message = r["message"] as? String ?? "Needs your approval"
        if let ta = r["toolApproval"] as? [String: Any] {
            let args = ta["args"] as? [String: Any] ?? [:]
            upsert("ask:\(eid)", .approval(title: message, tool: ta["tool"] as? String ?? "", detail: Self.pretty(args),
                                           readOnly: r["readOnly"] as? Bool ?? false, reviewing: r["reviewing"] as? Bool ?? false,
                                           child: child, answer: nil))
        } else {
            let fields = (r["fields"] as? [[String: Any]] ?? []).compactMap { f -> AgentQuestion.Field? in
                guard let n = f["name"] as? String else { return nil }
                return .init(name: n, title: f["title"] as? String ?? "", detail: f["description"] as? String ?? "",
                             options: (f["options"] as? [[String: Any]] ?? []).compactMap { $0["value"] as? String },
                             multiple: f["multiple"] as? Bool ?? false)
            }
            upsert("ask:\(eid)", .question(message: message, AgentQuestion(fields: fields), child: child, answer: nil))
        }
    }

    // MARK: Text helpers

    static func pretty(_ o: [String: Any]) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return "" }
        return String(decoding: d, as: UTF8.self)
    }

    static func summary(_ name: String, _ p: [String: Any]?) -> String {
        guard let p else { return name }
        for key in ["command", "filePath", "path", "pattern", "url", "query", "description", "prompt"] {
            if let v = p[key] as? String, !v.isEmpty { return v.replacingOccurrences(of: "\n", with: " ") }
        }
        return ""
    }

    static func outputText(_ outputs: [[String: Any]], error: String?) -> String {
        var parts: [String] = []
        for o in outputs {
            if let s = o["output"] as? String ?? o["text"] as? String ?? o["content"] as? String { parts.append(s) }
            else if let d = try? JSONSerialization.data(withJSONObject: o) { parts.append(String(decoding: d, as: UTF8.self)) }
        }
        if let error, parts.isEmpty { parts.append(error) }
        let all = parts.joined(separator: "\n")
        return all.count > 4000 ? String(all.prefix(4000)) + "\n…" : all
    }
}
