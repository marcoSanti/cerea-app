import Foundation

/// Time and chance, so that the tests hold them still.
public struct Pacing: Sendable {
    public var now: @Sendable () -> Date
    public var sleep: @Sendable (TimeInterval) async throws -> Void
    /// In 0..<1.
    public var random: @Sendable () -> Double
    /// Seconds that only go forward, for measuring. `now` when not given.
    public var uptime: @Sendable () -> TimeInterval

    public init(now: @escaping @Sendable () -> Date, sleep: @escaping @Sendable (TimeInterval) async throws -> Void,
                random: @escaping @Sendable () -> Double, uptime: (@Sendable () -> TimeInterval)? = nil) {
        self.now = now; self.sleep = sleep; self.random = random
        self.uptime = uptime ?? { now().timeIntervalSinceReferenceDate }
    }

    public static let real = Pacing(now: { Date() },
                                    sleep: { try await Task.sleep(nanoseconds: Pacing.nanoseconds($0)) },
                                    random: { Double.random(in: 0..<1) },
                                    uptime: { ProcessInfo.processInfo.systemUptime })

    /// At most a day: a larger or endless number would trap in the conversion.
    static func nanoseconds(_ seconds: TimeInterval) -> UInt64 {
        UInt64(min(max(0, seconds), 86_400) * 1_000_000_000)
    }

    /// Doubling from half a second to 30, somewhere in the upper half.
    func backoff(_ attempt: Int) -> TimeInterval {
        let full = min(30, 0.5 * pow(2, Double(min(attempt, 10))))
        return full / 2 + random() * full / 2
    }

    /// Before trying again: what the server asked, an hour at most, and never less than the backoff.
    func delay(asked: TimeInterval?, attempt: Int) -> TimeInterval {
        max(min(asked ?? 0, 3600), backoff(attempt))
    }
}
