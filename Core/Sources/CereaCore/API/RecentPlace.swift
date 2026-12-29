import Foundation

/// A position that was just read, so that a message need not wait for another. It is given only
/// while the app may still read one, and dropped as soon as it may not.
public struct RecentPlace: Sendable {
    public static let lasts: TimeInterval = 300
    private var last: (at: Date, place: DeviceLocation)?

    public init() {}

    public mutating func keep(_ place: DeviceLocation, at: Date = Date()) { last = (at, place) }
    public mutating func forget() { last = nil }

    public mutating func place(allowed: Bool, now: Date = Date()) -> DeviceLocation? {
        if !allowed { last = nil }
        guard let last, now.timeIntervalSince(last.at) < Self.lasts else { return nil }
        return last.place
    }
}
