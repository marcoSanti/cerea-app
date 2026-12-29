import Foundation

/// What the details of an answer say: what the privacy rules hid, and whether they refused it.
public struct Redaction: Equatable, Sendable {
    public struct Entity: Equatable, Sendable {
        /// The detector's name for the kind, such as `EMAIL_ADDRESS`, or a pattern's own name.
        public var type: String
        public var count: Int
        public var mode: Mode?
        public var sources: [Source]
        public var rule: Rule?
    }

    public enum Mode: Equatable, Sendable { case restored, hidden, refused }
    public enum Source: Equatable, Sendable { case message, tool, other(String) }
    public struct Rule: Equatable, Sendable, Hashable {
        /// "user" or "admin".
        public var owner: String?
        public var name: String?
    }

    public var applied: Bool
    public var blocked: Bool
    public var entities: [Entity]

    public init?(_ value: JSONValue?) {
        guard case .object(let object)? = value else { return nil }
        applied = object["applied"] == .bool(true)
        blocked = object["blocked"] == .bool(true)
        guard case .array(let list)? = object["entities"] else { entities = []; return }
        entities = list.prefix(100).compactMap { item in
            guard case .object(let entity) = item, case .string(let type)? = entity["type"] else { return nil }
            var count = 1
            if let n = entity["count"]?.int, n >= 0, n < 1_000_000 { count = n }
            var mode: Mode?
            if case .string(let word)? = entity["mode"] { mode = Self.mode(word) }
            var sources: [Source] = []
            if case .array(let all)? = entity["sources"] {
                sources = all.compactMap { if case .string(let word) = $0 { return Self.source(word) } else { return nil } }
            }
            var rule: Rule?
            if case .object(let found)? = entity["rule"] {
                var owner: String?, name: String?
                if case .string(let word)? = found["owner"] { owner = word }
                if case .string(let word)? = found["name"] { name = ToolSteps.line(word, max: 80) }
                if owner != nil || name != nil { rule = Rule(owner: owner, name: name) }
            }
            return Entity(type: ToolSteps.line(type, max: 60), count: count, mode: mode, sources: sources, rule: rule)
        }
    }

    static func mode(_ word: String) -> Mode? {
        let word = word.lowercased()
        if word.isEmpty || word == "off" { return nil }
        if word.range(of: "block|refus|reject|deny", options: .regularExpression) != nil { return .refused }
        if word.range(of: "restor|revers|round|unmask|pseudonym", options: .regularExpression) != nil { return .restored }
        return .hidden
    }

    static func source(_ word: String) -> Source {
        let low = word.lowercased()
        if low.range(of: "^(user|message|prompt|input)", options: .regularExpression) != nil { return .message }
        if low.range(of: "tool|mcp|function", options: .regularExpression) != nil { return .tool }
        return .other(ToolSteps.line(word, max: 40))
    }

    /// The kinds hidden, grouped by the rule that hid them, in the order met.
    public var groups: [(rule: Rule?, kinds: [(type: String, count: Int)])] {
        var out: [(rule: Rule?, kinds: [(type: String, count: Int)])] = []
        for entity in entities {
            let at = out.firstIndex { $0.rule == entity.rule } ?? { out.append((entity.rule, [])); return out.count - 1 }()
            if let kind = out[at].kinds.firstIndex(where: { $0.type == entity.type }) {
                out[at].kinds[kind].count += entity.count
            } else {
                out[at].kinds.append((entity.type, entity.count))
            }
        }
        return out
    }
}
