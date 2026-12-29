import Foundation

/// The user's quotas and spending (`GET /usage`, newer than 0.97.0).
public struct UsageReport: Decodable, Hashable, Sendable {
    public struct Entry: Decodable, Hashable, Sendable {
        public var label: String
        /// Absent for a shared budget, and when it could not be read.
        public var used: Double?
        /// Absent: a figure, not a quota.
        public var limit: Double?
        /// An ISO 4217 code for money, else what is counted.
        public var unit: String
        public var period: String?
        /// "user", "group" or "global".
        public var scope: String?
        public var noFigures: Bool?
        public var unknown: Bool?

        public var money: Bool { unit.utf8.count == 3 && unit.utf8.allSatisfy { (65...90).contains($0) } }
        /// How much of the limit is used, 0 to 1.
        public var fraction: Double? {
            guard let used, let limit, limit > 0 else { return nil }
            return min(1, max(0, used / limit))
        }
    }

    public struct Link: Decodable, Hashable, Sendable {
        public var label: String
        public var href: String
    }

    public struct Section: Decodable, Hashable, Sendable {
        public var title: String
        @Lossy public var entries: [Entry]
        public var link: Link?
        /// Why it has no entries, for the user to read.
        public var error: String?
    }

    @Lossy public var sections: [Section]

    /// The one figure a menu has room for, picked as the web's menu picks it: the one a user is
    /// most likely to run out of. A limit beats a bare spend, money beats counts, the user's own
    /// beats a shared one.
    public var summary: Entry? {
        let entries = sections.filter { $0.error == nil }.flatMap(\.entries)
            .filter { $0.noFigures != true && $0.unknown != true && $0.used != nil }
        func rank(_ entry: Entry) -> Int {
            (entry.money ? 0 : 2) + (entry.scope == nil || entry.scope == "user" ? 0 : 1)
        }
        // The first of the best.
        func best(_ some: [Entry]) -> Entry? { some.min { rank($0) < rank($1) } }
        return best(entries.filter { ($0.limit ?? 0) > 0 }) ?? best(entries.filter { $0.limit == nil && $0.money })
    }
}

extension UsageReport.Entry {
    /// From 80% of the limit on.
    public var nearLimit: Bool {
        guard let used, let limit, limit > 0 else { return false }
        return used >= limit * 0.8
    }
}

extension CereaClient {
    public func usage() async throws -> UsageReport {
        try await decode(Call(path: ["usage"], timeout: 60))
    }

    /// The web interface, at `path` below it: what the app leaves to the browser.
    public func webPage(_ path: String = "") -> URL {
        path.isEmpty ? session.server : session.server.appendingPathComponent(path)
    }
}
