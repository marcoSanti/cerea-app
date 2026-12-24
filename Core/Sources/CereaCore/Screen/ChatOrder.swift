import Foundation

/// The chats in the order the sidebar shows them, for "Next Chat" and "Previous Chat".
public enum ChatOrder {
    public struct Chat: Sendable {
        public let id: String
        public let project: String?
        public let updated: Date?
        public init(id: String, project: String?, updated: Date?) { self.id = id; self.project = project; self.updated = updated }
    }

    /// `found` is the search result while one is shown. A closed project's chats are not listed.
    public static func shown(projects: [String], open: Set<String>, chats: [Chat], found: [String]?,
                             now: Date = Date(), calendar: Calendar = .current) -> [String] {
        if let found { return found }
        var out: [String] = []
        for project in projects where open.contains(project) {
            out += chats.filter { $0.project == project }.map(\.id)
        }
        let loose = chats.filter { chat in chat.project.map { !projects.contains($0) } ?? true }
        out += DayBucket.group(loose, date: \.updated, now: now, calendar: calendar).flatMap { $0.items.map(\.id) }
        return out
    }

    /// The one `by` places further, stopping at the ends; from nowhere, the first or the last.
    public static func step(_ order: [String], from: String?, by: Int) -> String? {
        guard !order.isEmpty else { return nil }
        guard let from, let i = order.firstIndex(of: from) else { return by > 0 ? order.first : order.last }
        return order[min(max(i + by, 0), order.count - 1)]
    }
}
