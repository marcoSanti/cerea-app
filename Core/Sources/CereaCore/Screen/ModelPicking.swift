import Foundation

/// The rules of the model menu, as in the web interface: a catalogue of up to ten is listed whole,
/// a longer one shows the chosen and the recently picked, and the rest is searched.
public enum ModelPicking {
    public static let shortMax = 6, fullMax = 10

    public static func listsEvery(_ ids: [String]) -> Bool { ids.count <= fullMax }

    /// The menu's first rows: the chosen model, then the recent picks still offered, then, in a
    /// short catalogue, all the others in its order.
    public static func shortList(_ ids: [String], current: String?, recent: [String]) -> [String] {
        let offered = Set(ids)
        var out: [String] = []
        var seen: Set<String> = []
        for id in (current.map { [$0] } ?? []) + recent where offered.contains(id) && !seen.contains(id) {
            out.append(id)
            seen.insert(id)
        }
        if listsEvery(ids) { return out + ids.filter { !seen.contains($0) } }
        return Array(out.prefix(shortMax))
    }

    /// Whether every word typed stands in one of what is known about a model.
    public static func matches(_ query: String, in fields: [String]) -> Bool {
        let all = fields.joined(separator: " ")
        return query.split(whereSeparator: \.isWhitespace).allSatisfy {
            all.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    /// The recent picks after choosing `id`, the newest first.
    public static func withRecent(_ recent: [String], _ id: String) -> [String] {
        Array(([id] + recent.filter { $0 != id }).prefix(shortMax))
    }
}
