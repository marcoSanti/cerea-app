import Foundation

public struct PromptExample: Hashable, Sendable {
    public let title: String
    public let prompt: String
    public init(title: String, prompt: String) { self.title = title; self.prompt = prompt }
}

public struct ModelInfo: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let description: String?
    public var examples: [PromptExample] = []
    public var multimodal = false

    /// nil for an entry with no id, or one the server does not list.
    public init?(_ m: [String: Any]) {
        guard let id = m["id"] as? String, m["unlisted"] as? Bool != true else { return nil }
        self.id = id
        name = (m["displayName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (m["name"] as? String) ?? id
        description = m["description"] as? String
        examples = (m["promptExamples"] as? [[String: Any]] ?? []).compactMap { e in
            guard let p = e["prompt"] as? String, !p.isEmpty else { return nil }
            return PromptExample(title: (e["title"] as? String) ?? p, prompt: p)
        }
        multimodal = m["multimodal"] as? Bool ?? false
    }
}

public struct ProjectInfo: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public init?(_ o: [String: Any]) {
        guard let id = o["id"] as? String, let name = o["name"] as? String else { return nil }
        self.id = id; self.name = name
    }
}

private let isoFractional: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()
private let isoPlain = ISO8601DateFormatter()
/// Read once: a chat's and the sidebar's dates are asked for at every update of a reply.
private final class ReadDates: @unchecked Sendable {
    let cache = NSCache<NSString, NSDate>()
    init() { cache.countLimit = 5_000 }
}
private let readDates = ReadDates()

public func parseDate(_ v: Any?) -> Date? {
    guard let s = v as? String else { return nil }
    if let held = readDates.cache.object(forKey: s as NSString) { return held as Date }
    guard let date = isoFractional.date(from: s) ?? isoPlain.date(from: s) else { return nil }
    readDates.cache.setObject(date as NSDate, forKey: s as NSString)
    return date
}

public struct ConvSummary: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var updated: Date?
    public var model: String?
    public var snippet: String?
    public var projectId: String?

    public init?(_ o: [String: Any]) {
        guard let id = (o["id"] as? String) ?? (o["_id"] as? String) else { return nil }
        self.id = id
        title = (o["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "New chat"
        updated = parseDate(o["lastActivityAt"]) ?? parseDate(o["updatedAt"])
        model = o["model"] as? String
        snippet = o["snippet"] as? String
        projectId = o["projectId"] as? String
    }
    public init(id: String, title: String) { self.id = id; self.title = title }
}

/// A file already on a sent message: name and type only, the server keeps the bytes.
public struct FileRef: Equatable, Hashable, Sendable {
    public let name: String
    public let mime: String
    public init(name: String, mime: String) { self.name = name; self.mime = mime }
}

public struct ChatMessage: Identifiable, Equatable, Sendable {
    public enum Role: String, Sendable { case user, assistant, system }
    public let id: String
    public var role: Role
    public var content: String
    public var reasoning: String
    public var interrupted: Bool
    public var files: [FileRef]
    public var children: [String]

    public init(id: String, role: Role, content: String, reasoning: String = "", interrupted: Bool = false,
                files: [FileRef] = [], children: [String] = []) {
        self.id = id; self.role = role; self.content = content; self.reasoning = reasoning
        self.interrupted = interrupted; self.files = files; self.children = children
    }
}

public struct ConversationData: Sendable {
    public var id: String
    public var title: String
    public var model: String
    public var rootMessageId: String
    /// The branch the web app shows by default: from the root, always the newest child.
    public var path: [ChatMessage]

    public init?(_ o: [String: Any]) {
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
