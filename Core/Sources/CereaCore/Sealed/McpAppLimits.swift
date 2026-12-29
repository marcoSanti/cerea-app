import Foundation

/// How fast a page may speak to the app: a burst, then so many a second.
public struct McpAppBucket: Sendable {
    /// The relay's own, in the web view. The session allows twice as much, for messages that
    /// arrive together after the app was busy.
    public static let burst = 300.0, perSecond = 100.0

    private let capacity: Double
    private let rate: Double
    private var tokens: Double
    private var last: TimeInterval?

    public init(capacity: Double, perSecond: Double) {
        self.capacity = capacity
        rate = perSecond
        tokens = capacity
    }

    /// `now`: seconds that only go forward.
    public mutating func take(at now: TimeInterval) -> Bool {
        if let last { tokens = min(capacity, tokens + max(0, now - last) * rate) }
        last = now
        guard tokens >= 1 else { return false }
        tokens -= 1
        return true
    }
}

/// Where a turn of the wheel over a page inside the chat goes: to the page, or to the chat.
public enum McpAppScroll {
    /// Whether what is under the pointer in the page can be scrolled further.
    public struct Room: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let up = Room(rawValue: 1), down = Room(rawValue: 2)
    }

    /// `dx`, `dy`: the event's scrolling deltas; a positive `dy` goes towards the top. Sideways
    /// turns are the page's; up and down only as far as the page can use them.
    public static func goesToPage(dx: Double, dy: Double, room: Room) -> Bool {
        if abs(dx) > abs(dy) { return true }
        if dy > 0 { return room.contains(.up) }
        if dy < 0 { return room.contains(.down) }
        return false
    }
}
