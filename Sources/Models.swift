import Foundation

struct PromptExample: Hashable { let title: String; let prompt: String }

struct ModelInfo: Identifiable, Hashable {
    let id: String
    let name: String
    let description: String?
    var examples: [PromptExample] = []
    var multimodal = false
}

struct ProjectInfo: Identifiable, Hashable {
    let id: String
    let name: String
}

private let isoFractional: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()
private let isoPlain = ISO8601DateFormatter()
func parseDate(_ v: Any?) -> Date? {
    guard let s = v as? String else { return nil }
    return isoFractional.date(from: s) ?? isoPlain.date(from: s)
}

struct ConvSummary: Identifiable, Hashable {
    let id: String
    var title: String
    var updated: Date?
    var model: String?
    var snippet: String?
    var projectId: String?

    init?(_ o: [String: Any]) {
        guard let id = (o["id"] as? String) ?? (o["_id"] as? String) else { return nil }
        self.id = id
        title = (o["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "New chat"
        updated = parseDate(o["lastActivityAt"]) ?? parseDate(o["updatedAt"])
        model = o["model"] as? String
        snippet = o["snippet"] as? String
        projectId = o["projectId"] as? String
    }
    init(id: String, title: String) { self.id = id; self.title = title }
}

struct ChatMessage: Identifiable, Equatable {
    enum Role: String { case user, assistant, system }
    let id: String
    var role: Role
    var content: String
    var reasoning: String = ""
    var interrupted = false
    var files: [FileRef] = []
    var children: [String] = []
}

struct ConversationData {
    var id: String
    var title: String
    var model: String
    var rootMessageId: String
    /// The branch the web app shows by default: from the root, always the newest child.
    var path: [ChatMessage]

    init?(_ o: [String: Any]) {
        guard let id = o["id"] as? String, let root = o["rootMessageId"] as? String else { return nil }
        self.id = id; rootMessageId = root
        title = (o["title"] as? String) ?? ""
        model = (o["model"] as? String) ?? (o["modelId"] as? String) ?? ""
        var byId: [String: ChatMessage] = [:]
        for m in o["messages"] as? [[String: Any]] ?? [] {
            guard let mid = m["id"] as? String, let from = m["from"] as? String,
                  let role = ChatMessage.Role(rawValue: from) else { continue }
            byId[mid] = ChatMessage(id: mid, role: role, content: m["content"] as? String ?? "",
                                    reasoning: m["reasoning"] as? String ?? "",
                                    interrupted: m["interrupted"] as? Bool ?? false,
                                    files: (m["files"] as? [[String: Any]] ?? []).map { FileRef(name: $0["name"] as? String ?? "file", mime: $0["mime"] as? String ?? "") },
                                    children: m["children"] as? [String] ?? [])
        }
        var out: [ChatMessage] = []
        var cur: String? = root
        var seen = Set<String>()
        while let c = cur, let m = byId[c], seen.insert(c).inserted {
            if m.role != .system { out.append(m) }
            cur = m.children.last
        }
        path = out
    }
}
