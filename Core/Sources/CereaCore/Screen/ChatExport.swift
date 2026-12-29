import Foundation

/// A chat written out as a file, on this computer: the branch shown, in Markdown as the web
/// interface writes it, or as one JSON document. Files and pictures are named, never included.
public struct ChatExport: Sendable {
    public enum Format: String, Sendable, CaseIterable {
        case markdown, json
        public var fileExtension: String { self == .markdown ? "md" : "json" }
    }

    public var id: String
    public var title: String
    /// The model's name, for the answers' headings.
    public var model: String?
    /// The visible branch, oldest first.
    public var messages: [Message]
    public var includeToolCalls: Bool

    public init(id: String, title: String, model: String?, messages: [Message], includeToolCalls: Bool) {
        self.id = id
        self.title = title
        self.model = model
        self.messages = messages
        self.includeToolCalls = includeToolCalls
    }

    private var shownTitle: String {
        let line = title.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? "Untitled conversation" : line
    }

    /// `<words-of-the-title>-<end-of-the-id>.md`, as the web interface names it.
    public func fileName(_ format: Format) -> String {
        let plain = title.lowercased().folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        let words = plain.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.joined(separator: "-")
        var slug = String(words.prefix(60))
        while slug.hasSuffix("-") { slug.removeLast() }
        let short = String(id.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.suffix(6))
        return "\(slug.isEmpty ? "conversation" : slug)-\(short.isEmpty ? "export" : short).\(format.fileExtension)"
    }

    public func data(_ format: Format, now: Date = Date()) -> Data {
        format == .markdown ? Data(markdown().utf8) : json(now: now)
    }

    // MARK: What a message holds

    private struct Call {
        var id: String
        var name: String
        var arguments: [String: JSONValue] = [:]
        var parent: String?
        var status: String?
        var result: String?
    }

    private func calls(_ message: Message) -> [Call] {
        var calls: [Call] = [], at: [String: Int] = [:]
        for update in message.updates {
            guard let tool = update.tool else { continue }
            let call = tool.call ?? tool.result?.call
            if at[tool.uuid] == nil {
                at[tool.uuid] = calls.count
                calls.append(Call(id: tool.uuid, name: call?.name ?? "tool"))
            }
            let index = at[tool.uuid]!
            if let name = call?.name { calls[index].name = name }
            if let parameters = call?.parameters, !parameters.isEmpty { calls[index].arguments = parameters }
            if let parent = tool.parentUuid { calls[index].parent = parent }
            if let result = tool.result {
                calls[index].status = result.status == "success" ? "done" : "error"
                calls[index].result = result.message ?? result.outputs.flatMap(TranscriptBuilder.text)
            } else if update.subtype == "error" {
                calls[index].status = "error"
                calls[index].result = tool.message
            }
        }
        return calls
    }

    private func text(_ message: Message, _ kind: PartKind) -> [String] {
        message.parts.filter { $0.type.known == kind && !$0.text.isEmpty }.map(\.text)
    }

    /// The written answer, with what was made into documents as fenced blocks.
    private func body(_ message: Message) -> String {
        var out: [String] = []
        for part in message.parts where part.deleted != true {
            switch part.type.known {
            case .text: out.append(part.text)
            case .artifact:
                let identifier = part.identifier ?? part.id
                if part.operation?.known == .update {
                    let count = part.edits?.count ?? 1
                    out.append("\n\n_Edited artifact `\(identifier)` (\(count) change\(count == 1 ? "" : "s"))._\n\n")
                } else {
                    let fence = Self.fence(part.text, part.language ?? part.artifactType ?? "")
                    out.append("\n\n**Artifact: \(part.title ?? identifier) (`\(identifier)`)**\n\n\(fence)\n\n")
                }
            default: break
            }
        }
        return Self.spaced(out.joined()).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// One empty line at most between blocks. Inside a fenced block every line is kept as it is.
    static func spaced(_ text: String) -> String {
        var out: [Substring] = []
        var fence: (mark: Character, count: Int)?
        var empty = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let written = line.drop { $0 == " " || $0 == "\t" }
            let mark = written.first
            let count = mark == "`" || mark == "~" ? written.prefix { $0 == mark }.count : 0
            let rest = written.dropFirst(count)
            if let open = fence {
                if mark == open.mark, count >= open.count, rest.allSatisfy(\.isWhitespace) { fence = nil }
            } else {
                if line.isEmpty, empty { continue }
                if count >= 3, let mark, mark != "`" || !rest.contains("`") { fence = (mark, count) }
            }
            empty = fence == nil && line.isEmpty
            out.append(line)
        }
        return out.joined(separator: "\n")
    }

    private func made(_ message: Message) -> [String] {
        var names: [String] = []
        for update in message.updates {
            let found = [update.file?.name].compactMap { $0 } + (update.codeExecution?.files.map(\.name) ?? [])
            for name in found where !name.isEmpty && !names.contains(name) { names.append(name) }
        }
        return names
    }

    /// Helpers, background work and sessions, one line each, in the order met.
    private func events(_ message: Message) -> [String] {
        var order: [String] = [], lines: [String: String] = [:]
        func put(_ key: String, _ line: String) {
            if lines[key] == nil { order.append(key) }
            lines[key] = line
        }
        for update in message.updates {
            if let agent = update.subAgent {
                put("agent/" + agent.uuid, "Sub-agent: \(agent.title)\(agent.model.map { ", \($0)" } ?? ""), \(agent.status)")
            }
            if let task = update.backgroundTask {
                put("task/" + task.taskId, "Background task: \(task.summary ?? task.taskId), \(task.state)")
            }
            if let session = update.agentSession {
                put("session/" + session.sessionId, "Agent session \(session.action): \(session.title)")
            }
        }
        return order.compactMap { lines[$0] }
    }

    // MARK: Markdown

    /// A fence longer than any run of backticks inside, so the text can never close it.
    static func fence(_ text: String, _ language: String = "") -> String {
        var longest = 2, run = 0
        for character in text {
            run = character == "`" ? run + 1 : 0
            longest = max(longest, run)
        }
        let ticks = String(repeating: "`", count: longest + 1)
        return "\(ticks)\(language.filter { $0.isLetter || $0.isNumber || $0 == "-" })\n\(text)\n\(ticks)"
    }

    private static func code(_ text: String) -> String {
        "`" + text.replacingOccurrences(of: "`", with: "'").split(whereSeparator: \.isWhitespace).joined(separator: " ") + "`"
    }

    private func step(_ call: Call, among all: [Call]) -> String {
        var lines = ["<details>\n<summary>\(call.parent == nil ? "Tool" : "Call made by the code"): \(Self.code(call.name)) (\(call.status ?? "no result"))</summary>"]
        if !call.arguments.isEmpty { lines.append("**Arguments**\n\n" + Self.fence(TranscriptBuilder.pretty(.object(call.arguments)), "json")) }
        lines += all.filter { $0.parent == call.id && $0.id != call.id }.map { step($0, among: all.filter { $0.id != call.id }) }
        if let result = call.result, !result.isEmpty {
            lines.append((call.status == "error" ? "**Error**" : "**Result**") + "\n\n" + Self.fence(result))
        }
        return lines.joined(separator: "\n\n") + "\n\n</details>"
    }

    public func markdown() -> String {
        var turns: [String] = []
        for message in messages {
            var sections: [String] = []
            switch message.role.known {
            case .user:
                sections.append(text(message, .text).joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines))
                sections.append(message.files.map { "- Attachment: \($0.name)" }.joined(separator: "\n"))
                turns.append("## User\n\n" + sections.filter { !$0.isEmpty }.joined(separator: "\n\n"))
            case .assistant:
                let thought = text(message, .reasoning).joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !thought.isEmpty { sections.append("<details>\n<summary>Thinking</summary>\n\n\(thought)\n\n</details>") }
                let calls = calls(message)
                if includeToolCalls {
                    let known = Set(calls.map(\.id))
                    sections += calls.filter { $0.parent.map { !known.contains($0) } ?? true }.map { step($0, among: calls) }
                    sections += events(message)
                } else if !calls.isEmpty {
                    var names: [String] = [], counts: [String: Int] = [:]
                    for call in calls {
                        if counts[call.name] == nil { names.append(call.name) }
                        counts[call.name, default: 0] += 1
                    }
                    let listed = names.map { counts[$0]! > 1 ? "\(Self.code($0)) ×\(counts[$0]!)" : Self.code($0) }
                    sections.append("_Used \(calls.count) tool\(calls.count == 1 ? "" : "s"): \(listed.joined(separator: ", "))._")
                }
                sections.append(body(message))
                sections.append(made(message).map { "- Generated file: \($0)" }.joined(separator: "\n"))
                sections.append(message.files.map { "- Attachment: \($0.name)" }.joined(separator: "\n"))
                if message.status?.known == .stopped { sections.append("_Generation stopped._") }
                let heading = model.map { "## Assistant (\($0))" } ?? "## Assistant"
                turns.append(heading + "\n\n" + sections.filter { !$0.isEmpty }.joined(separator: "\n\n"))
            default: break
            }
        }
        return "# \(shownTitle)\n\n" + turns.joined(separator: "\n\n---\n\n") + "\n"
    }

    // MARK: JSON

    private func json(now: Date) -> Data {
        var list: [JSONValue] = []
        for message in messages {
            guard let role = message.role.known, role == .user || role == .assistant else { continue }
            var out: [String: JSONValue] = [
                "id": .string(message.id), "role": .string(message.role.raw),
                "attachments": .array(message.files.map { .object(["name": .string($0.name), "mimeType": .string($0.mime)]) }),
            ]
            if let at = message.createdAt { out["createdAt"] = .string(at) }
            if role == .user {
                out["content"] = .string(text(message, .text).joined(separator: "\n\n"))
            } else {
                if let model { out["model"] = .string(model) }
                out["reasoning"] = .array(text(message, .reasoning).map(JSONValue.string))
                out["content"] = .string(body(message))
                if includeToolCalls {
                    out["toolCalls"] = .array(calls(message).map { call in
                        var step: [String: JSONValue] = ["id": .string(call.id), "name": .string(call.name),
                                                         "arguments": .object(call.arguments)]
                        if let parent = call.parent { step["parent"] = .string(parent) }
                        if let status = call.status { step["status"] = .string(status) }
                        if let result = call.result { step["result"] = .string(result) }
                        return .object(step)
                    })
                    out["events"] = .array(events(message).map(JSONValue.string))
                }
                out["generatedFiles"] = .array(made(message).map(JSONValue.string))
                out["interrupted"] = .bool(message.status?.known == .stopped)
            }
            list.append(.object(out))
        }
        var conversation: [String: JSONValue] = ["id": .string(id), "title": .string(shownTitle)]
        if let model { conversation["model"] = .string(model) }
        let formatter = ISO8601DateFormatter()
        let document = JSONValue.object([
            "format": .string("cerea-conversation-export"), "version": .int(1), "exportedAt": .string(formatter.string(from: now)),
            "conversation": .object(conversation), "includesToolCalls": .bool(includeToolCalls), "messages": .array(list),
        ])
        return Data((TranscriptBuilder.pretty(document) + "\n").utf8)
    }
}
