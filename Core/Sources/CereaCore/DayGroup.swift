import Foundation

/// Chats under "Today", "Yesterday" and so on.
public struct DayGroup: Identifiable, Sendable {
    public let title: String
    public let items: [ConvSummary]
    public var id: String { title }

    public static func groups(_ list: [ConvSummary], now: Date = Date(), calendar cal: Calendar = .current) -> [DayGroup] {
        func title(_ d: Date?) -> String {
            guard let d else { return "Earlier" }
            let days = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: now)).day ?? 99
            if days == 0 { return "Today" }
            if days == 1 { return "Yesterday" }
            if days < 7 { return "Previous 7 days" }
            if days < 30 { return "Previous 30 days" }
            return d.formatted(.dateTime.month(.wide).year())
        }
        // One group per title, in order of first appearance: a title is the group's identity.
        var order: [String] = [], byTitle: [String: [ConvSummary]] = [:]
        for c in list {
            let t = title(c.updated)
            if byTitle[t] == nil { order.append(t) }
            byTitle[t, default: []].append(c)
        }
        return order.map { DayGroup(title: $0, items: byTitle[$0] ?? []) }
    }
}
