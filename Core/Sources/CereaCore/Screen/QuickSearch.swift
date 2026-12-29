import Foundation

/// ⌘K and the other choosers that filter as one types: what a query finds and in which order, as
/// in the web interface's palette.
public enum QuickSearch {
    public struct Item: Equatable, Sendable {
        /// In the order the groups are listed.
        public enum Kind: Int, CaseIterable, Sendable {
            case page, command, chat, project, session, schedule

            /// How many of each are shown before anything is typed.
            var shownAtFirst: Int {
                switch self {
                case .page, .chat: 6
                case .command: 3
                case .project, .session: 4
                // Found by name only.
                case .schedule: 0
                }
            }
        }
        /// Unique across kinds.
        public var id: String
        public var kind: Kind
        public var title: String
        /// A quieter second word: a chat's project, a session's computer.
        public var detail: String?

        public init(id: String, kind: Kind, title: String, detail: String? = nil) {
            self.id = id; self.kind = kind; self.title = title; self.detail = detail
        }
    }

    public static let most = 40

    private static func plain(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }

    /// 0: no match. Higher is better: the title starts with the query, a word of it does, the query
    /// is inside it, every word of the query is in title or detail, it is in the detail.
    public static func score(_ title: String, _ detail: String? = nil, _ query: String) -> Int {
        let wanted = plain(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !wanted.isEmpty else { return 1 }
        let name = plain(title), more = plain(detail ?? "")
        if name.hasPrefix(wanted) { return 100 }
        let breaks = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-_/·›:."))
        if name.components(separatedBy: breaks).contains(where: { $0.hasPrefix(wanted) }) { return 80 }
        if name.contains(wanted) { return 60 }
        let words = wanted.split(whereSeparator: \.isWhitespace)
        if words.count > 1, words.allSatisfy({ name.contains($0) || more.contains($0) }) { return 40 }
        return more.contains(wanted) ? 20 : 0
    }

    /// Best first; among equals the order given stays, so recent chats stay first.
    public static func ranked<T>(_ items: [T], _ query: String, title: (T) -> String, detail: (T) -> String?) -> [T] {
        var hits: [(offset: Int, item: T, score: Int)] = []
        for (offset, item) in items.enumerated() {
            let points = score(title(item), detail(item), query)
            if points > 0 { hits.append((offset, item, points)) }
        }
        hits.sort { a, b in a.score != b.score ? a.score > b.score : a.offset < b.offset }
        return hits.map { $0.item }
    }

    /// Before a query, a few of each kind, group after group; with one, the best matches of all.
    public static func results(_ items: [Item], _ query: String) -> [Item] {
        if query.allSatisfy(\.isWhitespace) {
            var out: [Item] = []
            for kind in Item.Kind.allCases { out += items.filter { $0.kind == kind }.prefix(kind.shownAtFirst) }
            return out
        }
        return Array(ranked(items, query, title: \.title, detail: \.detail).prefix(most))
    }

    /// The row the arrows move to: it stops at the ends.
    /// The row Return takes: the one chosen while it is listed, else the first. By its id, so that
    /// rows arriving above it change nothing.
    public static func current(_ chosen: String?, in ids: [String]) -> String? {
        chosen.flatMap { ids.contains($0) ? $0 : nil } ?? ids.first
    }

    /// The row `by` places from the current one, stopping at the ends.
    public static func step(_ chosen: String?, by: Int, in ids: [String]) -> String? {
        guard let now = current(chosen, in: ids), let index = ids.firstIndex(of: now) else { return nil }
        return ids[max(0, min(ids.count - 1, index + by))]
    }
}
