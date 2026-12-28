import Foundation

/// What an approval asks for: the command once, and the rest of the arguments apart from it.
///
/// The user allows what this shows, so a command is taken only from the shapes the server sends one
/// in: the text itself, for `bash` and for what an "always" would store as it is, and `acp.command`,
/// where servers up to 0.104.0 leave that of goose and Vibe.
/// Every other call is shown as it was sent.
public struct AskedCommand: Equatable, Sendable {
    public var command: String?
    /// The arguments without what `command` already says; nil when nothing is left.
    public var details: String?
    /// The rest is not what galopin usually adds: it is not to be folded away.
    public var unusual = false

    public init(command: String? = nil, details: String? = nil, unusual: Bool = false) {
        self.command = command; self.details = details; self.unusual = unusual
    }

    public static func of(_ arguments: String?, tool: String?, covers: [String] = []) -> AskedCommand {
        guard let arguments, arguments.contains(where: { !$0.isWhitespace }) else { return AskedCommand() }
        // Never read as JSON: a shell runs a text like {"command": "ls", "x": "$(…)"} too.
        if tool?.lowercased() == "bash" || covers.contains(where: { same($0, arguments) }) { return AskedCommand(command: arguments) }
        let asSent = AskedCommand(details: arguments)
        guard var object = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any],
              keys(object) == writtenKeys(arguments),
              var acp = object["acp"] as? [String: Any],
              let command = acp["command"] as? String, command.contains(where: { !$0.isWhitespace }) else { return asSent }
        acp["command"] = nil
        // galopin puts the variables a call sets in front of its command.
        if let set = acp["env"] as? [String], !set.isEmpty,
           command.utf8.starts(with: "export \(set.joined(separator: " ")); ".utf8) { acp["env"] = nil }
        if acp["kind"] as? String == "execute" { acp["kind"] = nil }
        object["acp"] = acp.isEmpty ? nil : acp
        guard !object.isEmpty else { return AskedCommand(command: command) }
        guard let data = try? JSONSerialization.data(withJSONObject: object,
                                                     options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return asSent }
        let usual = Set(object.keys) == ["acp"] && Set(acp.keys).isSubset(of: ["workdir", "paths"])
        return AskedCommand(command: command, details: String(decoding: data, as: UTF8.self), unusual: !usual)
    }

    private static func keys(_ value: Any) -> Int {
        if let object = value as? [String: Any] { return object.values.reduce(object.count) { $0 + keys($1) } }
        if let list = value as? [Any] { return list.reduce(0) { $0 + keys($1) } }
        return 0
    }

    /// How many names the text has: more than were read means that one is there twice, and only one
    /// of the two would be shown.
    private static func writtenKeys(_ json: String) -> Int {
        var count = 0, inside = false, escaped = false, ended = false
        for byte in json.utf8 {
            if inside {
                if escaped { escaped = false } else if byte == UInt8(ascii: "\\") { escaped = true }
                else if byte == UInt8(ascii: "\"") { inside = false; ended = true }
            } else if byte == UInt8(ascii: "\"") {
                inside = true; ended = false
            } else if byte == UInt8(ascii: ":"), ended {
                count += 1; ended = false
            }
        }
        return count
    }

    /// What "always" would let through, with the command on the card named and not written out again.
    public func covers(_ covers: [String], thisCommand: String) -> [String] {
        guard let command else { return covers }
        return covers.map { Self.same($0, command) ? thisCommand : $0 }
    }

    /// The server's own sentence about an "always", which has the same list after a colon.
    public func help(_ help: String, covers: [String], thisCommand: String) -> String {
        guard let list = Self.list(in: help, of: covers) else { return help }
        return help.replacingCharacters(in: list, with: self.covers(covers, thisCommand: thisCommand).joined(separator: ", "))
    }

    /// Where a sentence of the server lists what an "always" lets through.
    public static func list(in help: String, of covers: [String]) -> Range<String.Index>? {
        let list = covers.joined(separator: ", ")
        guard !list.isEmpty, let found = help.range(of: ": " + list + ".", options: .literal) else { return nil }
        return help.index(found.lowerBound, offsetBy: 2)..<help.index(before: found.upperBound)
    }

    /// Byte for byte, but for the space around: two spellings of an accent can be two files.
    private static func same(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespacesAndNewlines).utf8
            .elementsEqual(b.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
    }
}
