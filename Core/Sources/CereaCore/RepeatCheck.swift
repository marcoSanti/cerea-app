/// One check at a time, without losing what happened during it: a request made while one runs asks
/// for one more after it, however many such requests there were.
public struct RepeatCheck: Equatable, Sendable {
    private var running = false
    private var again = false

    public init() {}

    /// True when the caller is to run the check now.
    public mutating func request() -> Bool {
        if running { again = true; return false }
        running = true
        return true
    }

    /// Call after each run; true when the check is to run once more.
    public mutating func finished() -> Bool {
        if again { again = false; return true }
        running = false
        return false
    }
}
