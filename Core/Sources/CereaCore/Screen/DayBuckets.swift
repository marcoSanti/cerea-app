import Foundation

/// Which heading a chat goes under in the sidebar. The words are the app's.
public enum DayBucket: Hashable, Sendable {
    case today, yesterday, previousWeek, previousMonth
    case month(year: Int, month: Int)
    case earlier

    public static func of(_ date: Date?, now: Date = Date(), calendar: Calendar = .current) -> DayBucket {
        guard let date else { return .earlier }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days <= 0 { return .today }          // a clock a little ahead is still today
        if days == 1 { return .yesterday }
        if days < 7 { return .previousWeek }
        if days < 30 { return .previousMonth }
        let parts = calendar.dateComponents([.year, .month], from: date)
        return .month(year: parts.year ?? 0, month: parts.month ?? 0)
    }

    /// Items newest first, under one heading each.
    public static func group<T>(_ items: [T], date: (T) -> Date?, now: Date = Date(),
                                calendar: Calendar = .current) -> [(bucket: DayBucket, items: [T])] {
        let sorted = items.enumerated().sorted { a, b in
            let x = date(a.element) ?? .distantPast, y = date(b.element) ?? .distantPast
            return x == y ? a.offset < b.offset : x > y
        }.map(\.element)
        var out: [(bucket: DayBucket, items: [T])] = []
        for item in sorted {
            let bucket = of(date(item), now: now, calendar: calendar)
            if out.last?.bucket == bucket { out[out.count - 1].items.append(item) }
            else { out.append((bucket, [item])) }
        }
        return out
    }
}
