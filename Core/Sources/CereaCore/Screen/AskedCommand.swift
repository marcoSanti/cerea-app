import Foundation

/// What an approval asks for: the command once, and the rest of the arguments apart from it.
/// goose and Vibe send the command inside their arguments (`acp.command`), opencode as plain text.
public struct AskedCommand: Equatable, Sendable {
    public var command: String?
    /// The arguments without what `command` already says; nil when nothing is left.
    public var details: String?
    /// The arguments name another command too: they are not to be folded away.
    public var differs = false

    public static func of(_ arguments: String?) -> AskedCommand {
        guard let arguments, arguments.contains(where: { !$0.isWhitespace }) else { return AskedCommand() }
        guard let json = try? JSONSerialization.jsonObject(with: Data(arguments.utf8), options: .fragmentsAllowed),
              json is [String: Any] || json is [Any] else {
            // Only a command is sent as anything else than JSON.
            return AskedCommand(command: arguments)
        }
        guard var object = json as? [String: Any] else { return AskedCommand(details: arguments) }
        var inner = object["acp"] as? [String: Any]
        let found = [object["command"], object["cmd"], inner?["command"]].compactMap { $0 as? String }
            .filter { $0.contains { !$0.isWhitespace } }
        guard let command = found.first else { return AskedCommand(details: arguments) }

        func strip(_ part: inout [String: Any]) {
            for key in ["command", "cmd"] where part[key] as? String == command { part[key] = nil }
            // The variables a call sets are also in front of its command.
            if let set = part["env"] as? [String], set.allSatisfy(command.contains) { part["env"] = nil }
            if part["kind"] as? String == "execute" { part["kind"] = nil }
        }
        strip(&object)
        if inner != nil {
            strip(&inner!)
            object["acp"] = inner!.isEmpty ? nil : inner
        }
        var out = AskedCommand(command: command, differs: Set(found).count > 1)
        if !object.isEmpty {
            let data = try? JSONSerialization.data(withJSONObject: object,
                                                   options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            out.details = data.map { String(decoding: $0, as: UTF8.self) } ?? arguments
        }
        return out
    }

    /// What "always" would let through, with the command on the card named and not written out again.
    public func covers(_ covers: [String], thisCommand: String) -> [String] {
        guard let command = command.map(Self.trimmed) else { return covers }
        return covers.map { Self.trimmed($0) == command ? thisCommand : $0 }
    }

    /// The server's own sentence about an "always", which ends in the same list.
    public func help(_ help: String, covers: [String], thisCommand: String) -> String {
        let list = covers.joined(separator: ", ")
        guard !list.isEmpty, let at = help.range(of: list, options: .backwards) else { return help }
        return help.replacingCharacters(in: at, with: self.covers(covers, thisCommand: thisCommand).joined(separator: ", "))
    }

    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}
